// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Alexey Pazyuk

// Firmware flashing (esptool, avrdude) and crash-backtrace decoding (addr2line).
// Everything that launches external tools lives in this file.
import AppKit
import SwiftUI
import SerialFlash
import SerialIO
import SerialText

/// What the flashing tool is asked to do.
enum FlashJob {
    case espWrite(segments: [ESPTool.Segment], baud: Int, eraseAll: Bool)
    case espErase(baud: Int)
    case espChipInfo(baud: Int)
    case espBackup(baud: Int, output: URL)
    case avrWrite(hex: URL, board: AVRBoard)
    /// Probe an ambiguous USB-serial adapter: esptool chip info first, then avrdude signature reads.
    case detect(baud: Int)
}

extension FlashJob {
    var isDetect: Bool { if case .detect = self { true } else { false } }
}

/// The flash sheet's inputs, remembered per port path.
struct FlashSettings: Codable, Equatable {
    struct Segment: Codable, Equatable, Identifiable {
        var id = UUID()
        var path: String
        var offset: String   // as typed, e.g. "0x10000"; validated when flashing
    }

    /// Auto mode: `avr` and `board` follow the USB ID or the last probe instead of the user's choice.
    /// Optional so settings saved before Auto existed still decode (as a manual choice).
    var auto: Bool? = true
    var avr = false
    var segments: [Segment] = []
    var baud = ESPTool.defaultBaud
    var eraseAll = false
    var hexPath = ""
    var board = AVRBoard.all[0].name
}

/// Whether a tool was found and actually starts.
enum ToolInfo: Equatable {
    case checking, missing
    case found(path: String, version: String?)
    case broken(path: String, error: String)

    /// Runs the tool once (`arguments` should make it print its version) to prove it launches.
    static func detect(_ tool: Tool?, arguments: [String]) async -> ToolInfo {
        guard let tool else { return .missing }
        let output = OutputBox()
        do {
            _ = try await FlashRunner.run(tool, arguments: arguments) { output.append($0) }
        } catch {
            return .broken(path: tool.executable.path, error: error.localizedDescription)
        }
        let version = output.text.firstMatch(of: /v(?:ersion)?\s*(\d+\.\d+(?:\.\d+)?)/).map { String($0.1) }
        return .found(path: tool.executable.path, version: version)
    }
}

/// Collects tool output delivered on a background queue.
final class OutputBox: @unchecked Sendable {
    private let lock = NSLock()
    private var storage = ""
    func append(_ chunk: String) { lock.withLock { storage += chunk } }
    var text: String { lock.withLock { storage } }
}

/// Observable state of the flash sheet and the crash decoder, one per Session.
@MainActor @Observable
final class FlashState {
    enum Status: Equatable { case idle, running, succeeded, failed(String) }

    var isPresented = false
    var status = Status.idle
    /// 0…1 within the current phase (restarts per segment); nil while the tool reports none.
    var progress: Double?
    /// The tool's latest output line.
    var phase = ""
    var chipInfo: String?
    /// What to do about a failure, shown under it (e.g. how to enter download mode by hand).
    var hint: String?
    /// Auto mode: how the tool was chosen, and the choice for the sheet to apply.
    enum Detection: Equatable { case none, usbID, probed(String) }
    var detection = Detection.none
    var detected: FlashTarget?
    /// Firmware ELF used to decode crashes, by port path.
    var elfs: [String: String] = [:]

    @ObservationIgnored var task: Task<Void, Never>?
    @ObservationIgnored var parser = ProgressParser()
    @ObservationIgnored var pending = ""   // unterminated last line of tool output
    @ObservationIgnored var warnedNoAddr2line = false
    @ObservationIgnored var connectFailed = false   // esptool said it could not reach the bootloader
}

extension Session {
    private static let toolStyle: TextStyle = {
        var style = TextStyle()
        style.dim = true
        return style
    }()

    private static let decodedStyle: TextStyle = {
        var style = TextStyle()
        style.foreground = .standard(5)
        return style
    }()

    // MARK: Settings per port

    func flashSettings() -> FlashSettings {
        guard let path = selectedPath, let data = defaults.data(forKey: Pref.flashSettings) else { return FlashSettings() }
        return (try? JSONDecoder().decode([String: FlashSettings].self, from: data))?[path] ?? FlashSettings()
    }

    func saveFlashSettings(_ settings: FlashSettings) {
        guard let path = selectedPath else { return }
        var all = defaults.data(forKey: Pref.flashSettings)
            .flatMap { try? JSONDecoder().decode([String: FlashSettings].self, from: $0) } ?? [:]
        all[path] = settings
        defaults.set(try? JSONEncoder().encode(all), forKey: Pref.flashSettings)
    }

    var crashELF: URL? { selectedPath.flatMap { flash.elfs[$0] }.map { URL(fileURLWithPath: $0) } }

    /// Sets (or with nil clears) the firmware ELF used to decode crashes on the selected port.
    func setCrashELF(_ url: URL?) {
        guard let path = selectedPath else { return }
        flash.elfs[path] = url?.path
        flash.warnedNoAddr2line = false
        defaults.set(flash.elfs, forKey: Pref.crashELF)
    }

    // MARK: Flashing

    /// Disconnects, runs the tool for `job` on the selected port with its output shown in the
    /// terminal, then reconnects if the session was connected. Progress and the result are in `flash`.
    func startFlash(_ job: FlashJob) {
        guard flash.status != .running else { return }
        guard let port = selectedPath else {
            flash.status = .failed(String(localized: "No port selected"))
            return
        }
        flash.status = .running
        flash.progress = nil
        flash.phase = ""
        flash.parser = ProgressParser()
        flash.pending = ""
        flash.hint = nil
        flash.connectFailed = false
        flash.task = Task {
            // After disconnect() nothing in the session touches the port (no reconnect probing),
            // so the tool has it to itself until reconnectAfterTool().
            let wasConnected = state != .disconnected
            disconnect()
            let result = await perform(job, port: port)
            flushToolOutput()
            flash.status = result
            flash.task = nil
            if case .failed = result, flash.connectFailed, !job.isDetect {
                flash.hint = String(localized: "The chip did not enter download mode. Hold BOOT, press and release RESET (EN), release BOOT, then try again.")
            }
            if wasConnected { reconnectAfterTool() }
        }
    }

    func cancelFlash() { flash.task?.cancel() }

    /// What the USB ID alone says about the selected port (no probing).
    var flashTargetByUSBID: FlashTarget? {
        FlashTarget.byUSBID(vendorID: selectedPort?.vendorID, productID: selectedPort?.productID)
    }

    /// Finds out what is behind an ambiguous adapter by asking it: esptool chip info, then avrdude
    /// signature reads at the bootloader speeds of an ATmega328P. Either probe resets the board.
    private func detect(port: String, baud: Int) async -> FlashState.Status {
        flash.detected = nil
        flash.detection = .none
        if let esptool = tools.esptool(override: defaults.string(forKey: Pref.esptoolPath)),
           let legacy = try? await usesLegacyNames(esptool),
           let info = try? await chipInfo(esptool, port: port, baud: baud, legacy: legacy), info.status == 0 {
            flash.detected = .esp
            flash.detection = .probed(flash.chipInfo ?? "ESP")
            return .succeeded
        }
        if let avrdude = tools.avrdude(override: defaults.string(forKey: Pref.avrdudePath)) {
            for board in AVRBoard.probeCandidates where !Task.isCancelled {
                if (try? await run(avrdude, AVRDude.signatureArguments(board: board, port: port))) == 0 {
                    flash.detected = .avr(board)
                    flash.detection = .probed(board.name)
                    return .succeeded
                }
            }
        }
        if Task.isCancelled { return .failed(String(localized: "Cancelled")) }
        return .failed(String(localized: "Could not detect the device. Choose ESP or AVR manually."))
    }

    private func perform(_ job: FlashJob, port: String) async -> FlashState.Status {
        if case .detect(let baud) = job { return await detect(port: port, baud: baud) }
        let avr = if case .avrWrite = job { true } else { false }
        let name = avr ? "avrdude" : "esptool"
        let found = avr ? tools.avrdude(override: defaults.string(forKey: Pref.avrdudePath))
                        : tools.esptool(override: defaults.string(forKey: Pref.esptoolPath))
        guard let tool = found else {
            return .failed(String(localized: "\(name) not found. Install it with “brew install \(name)” or set its path in Settings."))
        }
        do {
            let status: Int32
            switch job {
            case let .avrWrite(hex, board):
                let target = board.needs1200bpsTouch ? await touch1200(port) : port
                status = try await run(tool, AVRDude.flashArguments(board: board, port: target, hex: hex))
            case let .espWrite(segments, baud, eraseAll):
                let legacy = try await usesLegacyNames(tool)
                status = try await run(tool, ESPTool.flashArguments(segments: segments, port: port, baud: baud,
                                                                    eraseAll: eraseAll, legacyCommandNames: legacy))
            case let .espErase(baud):
                let legacy = try await usesLegacyNames(tool)
                status = try await run(tool, ESPTool.eraseArguments(port: port, baud: baud, legacyCommandNames: legacy))
            case let .espChipInfo(baud):
                let legacy = try await usesLegacyNames(tool)
                status = try await chipInfo(tool, port: port, baud: baud, legacy: legacy).status
            case let .espBackup(baud, output):
                let legacy = try await usesLegacyNames(tool)
                let info = try await chipInfo(tool, port: port, baud: baud, legacy: legacy)
                guard info.status == 0, !Task.isCancelled else { status = info.status; break }
                guard let size = info.flashSize.flatMap(Self.flashBytes) else {
                    return .failed(String(localized: "Could not detect the flash size"))
                }
                status = try await run(tool, ESPTool.readFlashArguments(offset: 0, size: size, output: output, port: port,
                                                                        baud: baud, legacyCommandNames: legacy))
            case .detect:
                return .idle   // handled above
            }
            if Task.isCancelled { return .failed(String(localized: "Cancelled")) }
            return status == 0 ? .succeeded : .failed(String(localized: "\(name) failed with exit status \(Int(status))"))
        } catch {
            // The tool exists but does not start, e.g. an x86_64-only avrdude: "Bad CPU type in executable".
            return .failed(String(localized: "\(tool.executable.path) cannot be run: \(error.localizedDescription). Install it with “brew install \(name)” or set its path in Settings."))
        }
    }

    /// esptool before v5 spells commands with underscores.
    private func usesLegacyNames(_ tool: Tool) async throws -> Bool {
        let output = OutputBox()
        _ = try await FlashRunner.run(tool, arguments: ["version"]) { output.append($0) }
        return (ESPTool.parseVersion(output.text)?.major ?? 5) < 5
    }

    private func chipInfo(_ tool: Tool, port: String, baud: Int, legacy: Bool) async throws -> (status: Int32, flashSize: String?) {
        let output = OutputBox()
        let status = try await run(tool, ESPTool.chipInfoArguments(port: port, baud: baud, legacyCommandNames: legacy), collect: output)
        let info = ESPTool.chipInfo(in: output.text)
        if let info { flash.chipInfo = info.summary }
        return (status, info?.flashSize)
    }

    /// "16MB" → bytes.
    static func flashBytes(_ size: String) -> UInt32? {
        guard let match = size.wholeMatch(of: /(\d+)([KM])B/.ignoresCase()), let count = UInt32(match.1) else { return nil }
        let (bytes, overflow) = count.multipliedReportingOverflow(by: match.2.uppercased() == "M" ? 1 << 20 : 1 << 10)
        return overflow ? nil : bytes
    }

    /// Runs the tool, echoing the command and its output into the terminal and feeding the progress bar.
    private func run(_ tool: Tool, _ arguments: [String], collect: OutputBox? = nil) async throws -> Int32 {
        // Built-in USB-Serial/JTAG: finish with a watchdog reset so the firmware starts even when download
        // mode was entered with the BOOT button (a no-op for avrdude and legacy esptool argument lists).
        let arguments = isUSBJTAG ? ESPTool.withWatchdogReset(arguments) : arguments
        insertNote("$ " + ([tool.executable.path] + tool.leadingArguments + arguments).joined(separator: " "), style: Self.toolStyle)
        let status = try await FlashRunner.run(tool, arguments: arguments) { [weak self] chunk in
            collect?.append(chunk)
            // The main queue (unlike separate Tasks) keeps the chunks in order.
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.toolOutput(chunk) } }
        }
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }   // let queued chunks land first
        return status
    }

    /// Shows completed output lines in the terminal. Progress rewrites (`…\r…\r…`) are collapsed to
    /// their final state, so a progress bar ends up as one line instead of hundreds.
    private func toolOutput(_ chunk: String) {
        if let progress = flash.parser.feed(chunk) { flash.progress = progress }
        var lines = (flash.pending + chunk).split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        flash.pending = lines.removeLast()
        for line in lines.map(Self.finalState) where !line.isEmpty {
            if ESPTool.isConnectFailure(line) { flash.connectFailed = true }
            insertNote(line, style: Self.toolStyle)
            flash.phase = line
        }
        let current = Self.finalState(flash.pending)
        if !current.isEmpty { flash.phase = current }
    }

    private func flushToolOutput() {
        let rest = Self.finalState(flash.pending)
        flash.pending = ""
        if ESPTool.isConnectFailure(rest) { flash.connectFailed = true }
        if !rest.isEmpty { insertNote(rest, style: Self.toolStyle) }
    }

    private static func finalState(_ line: String) -> String {
        (line.split(separator: "\r").last.map(String.init) ?? "").trimmingCharacters(in: .whitespaces)
    }

    /// Leonardo/Micro: opening the port at 1200 baud and closing it reboots the board into its
    /// bootloader, which re-enumerates, usually under another name. Returns the port to flash.
    // ponytail: polls the port list for up to 5 s and takes the first new /dev/cu.* node (or the
    // original one once it has gone and come back); with several boards plugged in at that moment
    // it could pick the wrong one. Match by USB location if that ever happens.
    private func touch1200(_ port: String) async -> String {
        let before = Set(PortDiscovery.ports().map(\.path))
        let touch = SerialPort(path: port, settings: PortSettings(baudRate: 1200))
        try? touch.open()
        touch.close()
        insertNote(String(localized: "Resetting the board into its bootloader (1200 baud touch)…"), style: Self.toolStyle)
        var wentAway = false
        for _ in 0..<25 {
            try? await Task.sleep(for: .milliseconds(200))
            let now = PortDiscovery.ports().map(\.path)
            if let new = now.first(where: { !before.contains($0) }) { return new }
            if !now.contains(port) { wentAway = true } else if wentAway { return port }
        }
        return port
    }

    // MARK: Crash decoding

    /// If `line` is an ESP32 crash backtrace and an ELF is set for this port, resolves the addresses
    /// with addr2line in the background and adds the frames to the terminal.
    // ponytail: the frames are appended when addr2line returns (tens of ms), so on a busy stream a
    // few later device lines can come before them. Keep a line anchor if exact placement matters.
    func decodeBacktrace(_ line: String) {
        guard let port = selectedPath, let elf = flash.elfs[port],
              let addresses = BacktraceParser.addresses(in: line) else { return }
        // The line format tells the architecture; the other toolchain is the fallback.
        let order: [ToolLocator.Architecture] = line.contains("Backtrace:") ? [.xtensa, .riscv32] : [.riscv32, .xtensa]
        let candidates = order.compactMap { tools.addr2line(architecture: $0) }
        guard !candidates.isEmpty else {
            if !flash.warnedNoAddr2line {
                flash.warnedNoAddr2line = true
                errorText = String(localized: "Cannot decode the crash: addr2line was not found. It comes with the ESP32 toolchain of PlatformIO or the Arduino IDE.")
            }
            return
        }
        let arguments = BacktraceParser.addr2lineArguments(elf: URL(fileURLWithPath: elf), addresses: addresses)
        Task { [weak self] in
            for tool in candidates {
                let output = OutputBox()
                guard (try? await FlashRunner.run(tool, arguments: arguments) { output.append($0) }) == 0 else { continue }
                let frames = BacktraceParser.cleanOutput(output.text)
                guard !frames.isEmpty else { continue }
                self?.insertNote(frames.split(separator: "\n").map { "  " + $0 }.joined(separator: "\n"), style: Self.decodedStyle)
                return
            }
        }
    }
}

// MARK: - Menu items (Port menu and toolbar Device menu)

struct FlashMenuItems: View {
    let session: Session?

    var body: some View {
        Button("Flash Firmware…") { session?.flash.isPresented = true }
            .disabled(session?.selectedPath == nil)
        Button("Decode Crashes with ELF…") {
            let panel = NSOpenPanel()
            panel.message = String(localized: "Choose the firmware .elf file that is running on the device")
            if panel.runModal() == .OK, let url = panel.url { session?.setCrashELF(url) }
        }
        .disabled(session?.selectedPath == nil)
        if let elf = session?.crashELF {
            Button("Stop Decoding Crashes (\(elf.lastPathComponent))") { session?.setCrashELF(nil) }
        }
    }
}

// MARK: - Flash sheet

struct FlashSheet: View {
    let session: Session
    @State private var settings = FlashSettings()
    @State private var loaded = false
    @State private var esptool = ToolInfo.checking
    @State private var avrdude = ToolInfo.checking
    @State private var confirmErase = false
    @Environment(\.dismiss) private var dismiss

    private var running: Bool { session.flash.status == .running }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Flash Firmware").font(.headline)
            Text(verbatim: [session.selectedPort.map(USBChips.displayName), session.selectedPath].compactMap { $0 }.joined(separator: " — "))
                .foregroundStyle(.secondary)
            Group {
                Picker("Tool", selection: Binding(get: { mode }, set: { choose($0) })) {
                    Text("Auto").tag(Mode.auto)
                    Text(verbatim: "ESP (esptool)").tag(Mode.esp)
                    Text(verbatim: "AVR (avrdude)").tag(Mode.avr)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                if mode == .auto { detection }
                ToolInfoRow(info: settings.avr ? avrdude : esptool, name: settings.avr ? "avrdude" : "esptool", settingsLink: true)
                if settings.avr { avrForm } else { espForm }
            }
            .disabled(running)
            Divider()
            status
            HStack {
                Spacer()
                Button("Close") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(running)
                Button("Flash", action: flash)
                    .keyboardShortcut(.defaultAction)
                    .disabled(running || !toolFound || (settings.avr ? settings.hexPath.isEmpty : settings.segments.isEmpty))
            }
        }
        .padding(16)
        .frame(width: 580)
        .interactiveDismissDisabled(running)
        .task {
            settings = session.flashSettings()
            loaded = true
            if mode == .auto { choose(.auto) }
            esptool = await ToolInfo.detect(session.tools.esptool(override: session.defaults.string(forKey: Pref.esptoolPath)), arguments: ["version"])
            avrdude = await ToolInfo.detect(session.tools.avrdude(override: session.defaults.string(forKey: Pref.avrdudePath)), arguments: ["-?"])
        }
        .onChange(of: settings) { if loaded { session.saveFlashSettings(settings) } }
        .onChange(of: session.flash.detected) { if mode == .auto, let target = session.flash.detected { apply(target) } }
        .alert("Erase the entire flash?", isPresented: $confirmErase) {
            Button("Erase", role: .destructive) { session.startFlash(.espErase(baud: settings.baud)) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes the firmware and all data stored on the chip.")
        }
    }

    private enum Mode { case auto, esp, avr }

    private var mode: Mode { settings.auto == true ? .auto : settings.avr ? .avr : .esp }

    /// Manual ESP/AVR overrides; Auto takes what the USB ID says, or waits for Detect when it says nothing.
    private func choose(_ mode: Mode) {
        settings.auto = mode == .auto
        switch mode {
        case .esp: settings.avr = false
        case .avr: settings.avr = true
        case .auto:
            let target = session.flashTargetByUSBID
            session.flash.detection = target == nil ? .none : .usbID
            if let target { apply(target) }
        }
    }

    private func apply(_ target: FlashTarget) {
        switch target {
        case .esp:
            settings.avr = false
        case .avr(let board):
            settings.avr = true
            settings.board = board.name
        }
    }

    /// Auto mode: why this tool was chosen, or the Detect button when the USB ID cannot tell.
    @ViewBuilder private var detection: some View {
        switch session.flash.detection {
        case .usbID:
            Text("Detected by USB ID").foregroundStyle(.secondary)
        case .probed(let what):
            Text("Detected by probing: \(what)").foregroundStyle(.secondary)
        case .none:
            HStack(alignment: .firstTextBaseline) {
                Text("The USB ID does not tell what is connected. Detect asks the device with esptool, then avrdude; this resets the board.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("Detect") { session.startFlash(.detect(baud: settings.baud)) }
            }
        }
    }

    private var toolFound: Bool {
        if case .found = settings.avr ? avrdude : esptool { true } else { false }
    }

    private var espForm: some View {
        VStack(alignment: .leading, spacing: 8) {
            if settings.segments.isEmpty {
                Text("Add the firmware .bin files to write. Check each offset: a wrong one leaves the board unable to boot.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach($settings.segments) { $segment in
                HStack {
                    TextField("Offset", text: $segment.offset)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(.body, design: .monospaced))
                        .frame(width: 100)
                        .help("Flash offset, e.g. 0x10000")
                        .accessibilityLabel("Offset")
                    Text(verbatim: (segment.path as NSString).lastPathComponent)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(segment.path)
                    Spacer()
                    Button { settings.segments.removeAll { $0.id == segment.id } } label: { Label("Remove", systemImage: "minus.circle") }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .help("Remove")
                        .accessibilityLabel("Remove")
                }
            }
            HStack {
                Button("Add File…", action: addFiles)
                Spacer()
                Picker("Baud rate", selection: $settings.baud) {
                    ForEach([115_200, 230_400, 460_800, 921_600], id: \.self) { Text(verbatim: String($0)).tag($0) }
                }
                .fixedSize()
                .accessibilityLabel("Baud rate")
            }
            Toggle("Erase all flash before writing", isOn: $settings.eraseAll)
            HStack {
                Button("Chip Info") { session.startFlash(.espChipInfo(baud: settings.baud)) }
                Button("Erase Flash…") { confirmErase = true }
                Button("Back Up Flash…", action: backUp)
            }
            .disabled(!toolFound)
        }
    }

    private var avrForm: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                if settings.hexPath.isEmpty {
                    Text("No .hex file selected").foregroundStyle(.secondary)
                } else {
                    Text(verbatim: (settings.hexPath as NSString).lastPathComponent)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(settings.hexPath)
                }
                Spacer()
                Button("Choose…") {
                    let panel = NSOpenPanel()
                    if panel.runModal() == .OK, let url = panel.url { settings.hexPath = url.path }
                }
            }
            Picker("Board", selection: $settings.board) {
                ForEach(AVRBoard.all) { Text(verbatim: $0.name).tag($0.name) }
            }
            .fixedSize()
            .accessibilityLabel("Board")
        }
    }

    @ViewBuilder private var status: some View {
        switch session.flash.status {
        case .idle:
            EmptyView()
        case .running:
            ProgressView(value: session.flash.progress)
            HStack {
                Text(verbatim: session.flash.phase)
                    .font(.system(.caption, design: .monospaced))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                Button("Cancel") { session.cancelFlash() }
            }
        case .succeeded:
            Label("Finished successfully", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
        case .failed(let message):
            Label { Text(verbatim: message).textSelection(.enabled) } icon: {
                Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
            }
            .fixedSize(horizontal: false, vertical: true)
            if let hint = session.flash.hint {
                Label { Text(verbatim: hint) } icon: { Image(systemName: "lightbulb") }
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        if let info = session.flash.chipInfo {
            Text(verbatim: info).font(.caption).textSelection(.enabled)
        }
    }

    private func addFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            // A second-stage bootloader lives at 0x1000, 0x2000 or 0x0 depending on the chip, which is not
            // known here; a wrong guess bricks the boot, so leave it empty and make the user type it.
            let name = url.lastPathComponent
            let offset = name.lowercased().hasPrefix("bootloader") ? "" : "0x" + String(ESPTool.suggestedOffset(forFileNamed: name), radix: 16)
            settings.segments.append(.init(path: url.path, offset: offset))
        }
    }

    private func backUp() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "flash-backup.bin"
        if panel.runModal() == .OK, let url = panel.url { session.startFlash(.espBackup(baud: settings.baud, output: url)) }
    }

    private func flash() {
        if settings.avr {
            guard let board = AVRBoard.all.first(where: { $0.name == settings.board }) else { return }
            session.startFlash(.avrWrite(hex: URL(fileURLWithPath: settings.hexPath), board: board))
            return
        }
        var segments: [ESPTool.Segment] = []
        for segment in settings.segments {
            guard let offset = ESPTool.parseOffset(segment.offset) else {
                session.flash.status = .failed(String(localized: "Invalid offset: \(segment.offset)"))
                return
            }
            segments.append(.init(offset: offset, file: URL(fileURLWithPath: segment.path)))
        }
        session.startFlash(.espWrite(segments: segments, baud: settings.baud, eraseAll: settings.eraseAll))
    }
}

/// "Found at … · v5.6" / "not found, install with…" line, used by the flash sheet and Settings.
struct ToolInfoRow: View {
    let info: ToolInfo
    let name: String
    var settingsLink = false

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            switch info {
            case .checking:
                ProgressView().controlSize(.small)
            case let .found(path, version):
                Label {
                    Text(verbatim: path + (version.map { " · v\($0)" } ?? "")).textSelection(.enabled)
                } icon: {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                }
            case .missing:
                problem(Text("\(name) not found. Install it with “brew install \(name)” or set its path in Settings."))
            case let .broken(path, error):
                problem(Text("\(path) cannot be run: \(error). Install it with “brew install \(name)” or set its path in Settings."))
            }
        }
        .font(.callout)
    }

    @ViewBuilder private func problem(_ text: Text) -> some View {
        Label { text.textSelection(.enabled) } icon: {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
        }
        .fixedSize(horizontal: false, vertical: true)
        if settingsLink {
            Spacer()
            SettingsLink { Text("Open Settings…") }
        }
    }
}

// MARK: - Settings › Tools

struct ToolSettings: View {
    @AppStorage(Pref.esptoolPath) private var esptoolPath = ""
    @AppStorage(Pref.avrdudePath) private var avrdudePath = ""
    @State private var esptool = ToolInfo.checking
    @State private var avrdude = ToolInfo.checking
    @State private var addr2line: [String] = []

    var body: some View {
        Form {
            Section {
                pathField($esptoolPath)
                ToolInfoRow(info: esptool, name: "esptool")
            } header: {
                Text(verbatim: "esptool")
            }
            Section {
                pathField($avrdudePath)
                ToolInfoRow(info: avrdude, name: "avrdude")
            } header: {
                Text(verbatim: "avrdude")
            }
            Section {
                if addr2line.isEmpty {
                    Text("Not found").foregroundStyle(.secondary)
                } else {
                    ForEach(addr2line, id: \.self) { Text(verbatim: $0).font(.callout).textSelection(.enabled) }
                }
            } header: {
                Text(verbatim: "addr2line")
            } footer: {
                Text("Decodes ESP32 crash backtraces. It is found automatically in the PlatformIO and Arduino IDE toolchains.")
            }
        }
        .formStyle(.grouped)
        .task(id: esptoolPath + "\n" + avrdudePath) {
            let locator = ToolLocator()
            addr2line = [.xtensa, .riscv32].compactMap { locator.addr2line(architecture: $0)?.executable.path }
            esptool = await ToolInfo.detect(locator.esptool(override: esptoolPath), arguments: ["version"])
            avrdude = await ToolInfo.detect(locator.avrdude(override: avrdudePath), arguments: ["-?"])
        }
    }

    private func pathField(_ path: Binding<String>) -> some View {
        HStack {
            TextField("Custom path (optional)", text: path)
            Button("Choose…") {
                let panel = NSOpenPanel()
                panel.showsHiddenFiles = true
                if panel.runModal() == .OK, let url = panel.url { path.wrappedValue = url.path }
            }
        }
    }
}
