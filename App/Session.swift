// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Alexey Pazyuk

import Foundation
import Observation
import SerialIO
import SerialText
import SerialFlash

/// UserDefaults keys shared by `Session` and the `@AppStorage` properties in the views.
enum Pref {
    static let fontSize = "fontSize"
    static let scrollback = "scrollbackLimit"
    static let lineEnding = "defaultLineEnding"
    static let timestamps = "timestampsDefault"
    static let autoReconnect = "autoReconnect"
    static let localEcho = "localEcho"
    static let plotWindow = "plotWindow"
    static let macros = "macros"
    static let portSettings = "portSettings"
    static let lastPort = "lastPort"
    static let history = "sendHistory"
    static let esptoolPath = "esptoolPath"
    static let avrdudePath = "avrdudePath"
    static let flashSettings = "flashSettings"
    static let crashELF = "crashELF"

    static func register(in defaults: UserDefaults) {
        defaults.register(defaults: [
            fontSize: 12.0, scrollback: 10_000, lineEnding: LineEnding.lf.rawValue, timestamps: false,
            autoReconnect: true, localEcho: false, plotWindow: 500, macros: "[]",
        ])
    }
}

struct Macro: Codable, Identifiable, Hashable {
    var id = UUID()
    var name = ""
    var text = ""

    static func decode(_ json: String) -> [Macro] {
        (try? JSONDecoder().decode([Macro].self, from: Data(json.utf8))) ?? []
    }

    static func encode(_ macros: [Macro]) -> String {
        String(decoding: (try? JSONEncoder().encode(macros)) ?? Data("[]".utf8), as: UTF8.self)
    }
}

/// Friendly names for common USB-serial chips and boards, for ports whose USB product string is
/// missing or says nothing ("USB Serial", "USB2.0-Ser!").
enum USBChips {
    static let names: [String: String] = [
        "1A86:7523": "CH340/CH341", "1A86:5523": "CH340/CH341", "1A86:55D4": "CH9102",
        "10C4:EA60": "CP210x", "10C4:EA70": "CP2105",
        "0403:6001": "FTDI FT232", "0403:6010": "FTDI FT2232", "0403:6014": "FTDI FT232H", "0403:6015": "FTDI FT231X",
        "067B:2303": "PL2303", "303A:1001": "Espressif USB JTAG/serial",
        "2341:0043": "Arduino Uno", "2341:0001": "Arduino Uno", "2341:0042": "Arduino Mega", "2341:0010": "Arduino Mega",
        "2341:8036": "Arduino Leonardo", "2341:8037": "Arduino Micro", "2341:0058": "Arduino Nano Every",
    ]

    /// The port's own product name when it is meaningful, otherwise the chip name by VID:PID.
    static func displayName(_ port: PortInfo) -> String {
        guard let vid = port.vendorID, let pid = port.productID,
              let chip = names[String(format: "%04X:%04X", vid, pid)] else { return port.name }
        let name = port.name.lowercased()
        let last = (port.path as NSString).lastPathComponent.lowercased()
        // ponytail: "generic" = derived from the device node, or starting with a stock "USB serial"
        // phrase. Extend the prefix list if another vendor's placeholder string shows up.
        let generic = name.isEmpty || last.hasSuffix(name)
            || ["usb serial", "usb-serial", "usb2.0-ser", "usb single serial", "usb uart"].contains { name.hasPrefix($0) }
        return generic ? chip : port.name
    }
}

/// One serial session (one window/tab): port selection, connection, receive pipeline, sending.
@MainActor @Observable
final class Session {
    enum State { case disconnected, connected, waiting }
    enum SendMode: String, CaseIterable { case text, hex }
    enum ViewMode { case terminal, plotter }

    struct PlotPoint: Identifiable {
        let x: Int
        let y: Double
        var id: Int { x }
    }

    struct PlotSeries: Identifiable {
        let name: String
        var points: [PlotPoint] = []
        var id: String { name }
    }

    // MARK: Connection

    private(set) var ports: [PortInfo] = []
    var selectedPath: String? {
        didSet {
            guard selectedPath != oldValue else { return }
            disconnect()
            settings = storedSettings()[selectedPath ?? ""] ?? PortSettings()
        }
    }
    /// Remembered per port path; applied on the fly when connected.
    var settings = PortSettings() {
        didSet {
            guard settings != oldValue else { return }
            if let path = selectedPath {
                var all = storedSettings()
                all[path] = settings
                defaults.set(try? JSONEncoder().encode(all), forKey: Pref.portSettings)
            }
            if let port {
                do { try port.apply(settings) } catch { report(error) }
            }
        }
    }
    private(set) var state = State.disconnected
    /// Last error or notice, shown in a banner until dismissed or the next successful connect.
    var errorText: String?
    private(set) var dtr = true
    private(set) var rts = true
    private(set) var rxCount = 0
    private(set) var txCount = 0

    // MARK: Display

    var viewMode = ViewMode.terminal
    var hexView = false { didSet { if hexView != oldValue { reloadDisplay() } } }
    var filter = "" { didSet { if filter != oldValue { reloadDisplay() } } }
    /// Freezes the terminal view and the plot. Received data is still stored (and logged); the
    /// terminal catches up on resume, the plot skips the paused interval.
    var paused = false { didSet { if !paused, oldValue { reloadDisplay() } } }
    var autoscroll = true
    var timestamps: Bool {
        didSet {
            // A fresh prefixer assumes "at line start"; if we are mid-line, feed it a character to say so.
            resetPrefixer()
        }
    }
    private(set) var plotSeries: [PlotSeries] = []
    private(set) var logURL: URL?

    // MARK: Send

    var sendMode = SendMode.text
    var lineEnding: LineEnding
    var history = SendHistory()
    /// Repeat-send period in milliseconds as typed by the user; see `repeatDelay` for the value used.
    var repeatInterval = 1000
    private(set) var isRepeating = false

    // MARK: Hooks for the terminal view (set by its coordinator)

    /// (reset, utf16 length to cut from the end, runs to append)
    @ObservationIgnored var terminalSink: ((Bool, Int, [StyledRun]) -> Void)? { didSet { reloadDisplay() } }
    /// Argument is an `NSTextFinder.Action` raw value.
    @ObservationIgnored var terminalFind: ((Int) -> Void)?

    // MARK: Tuning

    /// How often a lost device is probed while waiting to reconnect.
    @ObservationIgnored var reconnectInterval = Duration.milliseconds(500)
    static let flushInterval = Duration.milliseconds(33)
    // ponytail: lines longer than this are hard-wrapped (a newline is inserted, also into a timestamped
    // log) so one endless line cannot grow without bound or stall text layout. Upgrade: soft-wrap in the view.
    static let maxLineLength = 4096
    static let maxPlotSeries = 16

    // MARK: Private state

    @ObservationIgnored let defaults: UserDefaults

    // Firmware flashing and crash decoding (Flashing.swift).
    @ObservationIgnored let flash = FlashState()
    /// Where esptool/avrdude/addr2line are looked up; tests point this at a directory of fake tools.
    @ObservationIgnored var tools = ToolLocator()
    @ObservationIgnored private var port: SerialPort?
    @ObservationIgnored private var portsTask: Task<Void, Never>?
    @ObservationIgnored private var reconnectTask: Task<Void, Never>?
    @ObservationIgnored private var repeatTask: Task<Void, Never>?
    @ObservationIgnored private let writeQueue = DispatchQueue(label: "Session.write")

    @ObservationIgnored private var decoder = UTF8StreamDecoder()
    @ObservationIgnored private var prefixer = LinePrefixer()
    @ObservationIgnored private var ansi = ANSIParser()
    @ObservationIgnored private var assembler = LineAssembler()
    @ObservationIgnored private var column = 0

    // Model behind the terminal view: completed lines + the unfinished one, and the raw bytes for HEX.
    @ObservationIgnored private var lines: [[StyledRun]] = []
    @ObservationIgnored private var partial: [StyledRun] = []
    @ObservationIgnored private var raw = Data()
    @ObservationIgnored private var rawOffset = 0   // stream offset of raw[0]; always a multiple of 16

    // Not yet handed to the view.
    @ObservationIgnored private var pendingRuns: [StyledRun] = []
    @ObservationIgnored private var pendingBytes = Data()
    @ObservationIgnored private var hexTail = Data()      // bytes of the incomplete last HEX row on screen
    @ObservationIgnored private var hexTailLength = 0     // its length in the view (UTF-16)
    @ObservationIgnored private var needsReload = true
    @ObservationIgnored private var flushScheduled = false
    @ObservationIgnored private var lastFlush = ContinuousClock.now

    @ObservationIgnored private var rxTotal = 0
    @ObservationIgnored private var plotData: [PlotSeries] = []
    @ObservationIgnored private var plotIndex = 0
    @ObservationIgnored private var plotDirty = false
    @ObservationIgnored private var channelNames: [String] = []
    @ObservationIgnored private var logHandle: FileHandle?

    private static let stampFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()

    init(defaults: UserDefaults = .standard) {
        Pref.register(in: defaults)
        self.defaults = defaults
        timestamps = defaults.bool(forKey: Pref.timestamps)
        lineEnding = LineEnding(rawValue: defaults.string(forKey: Pref.lineEnding) ?? "") ?? .lf
        if let data = defaults.data(forKey: Pref.history),
           let saved = try? JSONDecoder().decode(SendHistory.self, from: data) {
            history = saved
        }
        flash.elfs = defaults.dictionary(forKey: Pref.crashELF) as? [String: String] ?? [:]
        portsTask = Task { [weak self] in
            for await list in PortDiscovery.updates() {
                guard let self else { return }
                self.portsChanged(list)
            }
        }
    }

    deinit {
        portsTask?.cancel()
        reconnectTask?.cancel()
        repeatTask?.cancel()
        port?.close()
    }

    // MARK: - Preferences read live

    var autoReconnect: Bool { defaults.bool(forKey: Pref.autoReconnect) }
    private var localEcho: Bool { defaults.bool(forKey: Pref.localEcho) }
    private var scrollbackLimit: Int { max(100, defaults.integer(forKey: Pref.scrollback)) }
    private var plotWindow: Int { max(10, defaults.integer(forKey: Pref.plotWindow)) }

    // MARK: - Ports and connection

    /// Falls back to the last known info while the device is momentarily gone, so a reconnect that wins
    /// the race against the port-list poll still knows the VID:PID (needed for `isUSBJTAG`).
    var selectedPort: PortInfo? { ports.first { $0.path == selectedPath } ?? selectedPath.flatMap { knownPorts[$0] } }
    private var knownPorts: [String: PortInfo] = [:]
    /// Espressif's built-in USB-Serial/JTAG port (ESP32-C3/S3/C6/H2).
    var isUSBJTAG: Bool { selectedPort?.vendorID == 0x303A && selectedPort?.productID == 0x1001 }

    var statusText: String {
        let name = selectedPort.map(USBChips.displayName) ?? selectedPath ?? ""
        switch state {
        case .disconnected:
            return String(localized: "Disconnected")
        case .waiting:
            return String(localized: "Waiting for \(name)…")
        case .connected:
            let parity = ["none": "N", "even": "E", "odd": "O"][settings.parity.rawValue] ?? "N"
            let format = "\(settings.baudRate) \(settings.dataBits)\(parity)\(settings.stopBits)"
            return String(localized: "Connected to \(name) · \(format)")
        }
    }

    /// Called with every new port list from discovery (internal so tests can inject ports).
    func portsChanged(_ list: [PortInfo]) {
        ports = list
        for port in list { knownPorts[port.path] = port }
        if selectedPath == nil {
            let last = defaults.string(forKey: Pref.lastPort)
            selectedPath = (list.first { $0.path == last } ?? list.first { $0.vendorID != nil } ?? list.first)?.path
        }
    }

    private func storedSettings() -> [String: PortSettings] {
        guard let data = defaults.data(forKey: Pref.portSettings) else { return [:] }
        return (try? JSONDecoder().decode([String: PortSettings].self, from: data)) ?? [:]
    }

    func connect() {
        disconnect()
        errorText = nil
        open(reconnecting: false)
    }

    func disconnect() {
        stopRepeat()
        reconnectTask?.cancel()
        reconnectTask = nil
        let old = port
        port = nil   // cleared first, so portClosed() knows this was deliberate
        old?.close()
        state = .disconnected
    }

    func toggleConnection() {
        if state == .disconnected { connect() } else { disconnect() }
    }

    private func open(reconnecting: Bool) {
        guard let path = selectedPath else {
            errorText = String(localized: "No port selected")
            return
        }
        // ponytail: open() runs on the main thread (normally milliseconds with O_NONBLOCK);
        // move to a background task if some driver turns out to block here.
        let port = SerialPort(path: path, settings: settings)
        do {
            try port.open()
        } catch {
            if !reconnecting { report(error) }   // while waiting, a failed probe just means "not back yet"
            return
        }
        self.port = port
        state = .connected
        errorText = nil
        dtr = true   // the driver asserts both lines on open
        rts = true
        if isUSBJTAG {
            // The chip's built-in USB-Serial/JTAG port treats DTR/RTS as boot/reset strobes; left asserted,
            // a later close or reopen can drop the chip into download mode (seen on an ESP32-S3: silent
            // after reconnect). Release RTS first so the lines never pass through the reset state (DTR 0, RTS 1).
            try? port.setRTS(false)
            try? port.setDTR(false)
            dtr = false
            rts = false
        }
        defaults.set(path, forKey: Pref.lastPort)
        Task { [weak self] in
            for await chunk in port.bytes {
                guard let self else { break }
                self.receive(chunk)
                await Task.yield()   // let UI events in between chunks of a fast stream
            }
            self?.portClosed(port)
        }
    }

    /// The byte stream ended. If we still hold this port, nobody asked for that: the device is gone.
    private func portClosed(_ closed: SerialPort) {
        guard port === closed else { return }
        port = nil
        stopRepeat()
        flush()
        guard autoReconnect else {
            state = .disconnected
            errorText = String(localized: "Device disconnected")
            return
        }
        errorText = String(localized: "Device disconnected. Waiting for it to come back…")
        waitForDevice()
    }

    /// Probes the selected port until it can be opened again (or the user disconnects).
    private func waitForDevice() {
        state = .waiting
        let interval = reconnectInterval
        reconnectTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                guard let self, !Task.isCancelled, self.state == .waiting else { return }
                if let path = self.selectedPath, FileManager.default.fileExists(atPath: path) {
                    self.open(reconnecting: true)
                }
            }
        }
    }

    /// Reconnects after an external tool had the port; if the device is still rebooting or
    /// re-enumerating, keeps probing until it is back.
    func reconnectAfterTool() {
        open(reconnecting: true)
        if state != .connected { waitForDevice() }
    }

    // MARK: - Control lines

    func setDTR(_ on: Bool) {
        withPort { try $0.setDTR(on); dtr = on }
    }

    func setRTS(_ on: Bool) {
        withPort { try $0.setRTS(on); rts = on }
    }

    func sendBreak() {
        withPort { port in
            // tcsendbreak blocks for ~0.4 s, so it goes through the write queue.
            writeQueue.async { [weak self] in
                do { try port.sendBreak() } catch { Task { @MainActor in self?.report(error) } }
            }
        }
    }

    func resetESP32() {
        withPort { port in
            Task {
                do { try await port.resetESP32(); dtr = false; rts = false } catch { report(error) }
            }
        }
    }

    func enterESP32Bootloader() {
        let usbJTAG = isUSBJTAG
        withPort { port in
            Task {
                do { try await port.enterESP32Bootloader(usbJTAG: usbJTAG); dtr = false; rts = false } catch { report(error) }
            }
        }
    }

    private func withPort(_ body: (SerialPort) throws -> Void) {
        guard let port else {
            errorText = String(localized: "Not connected")
            return
        }
        do { try body(port) } catch { report(error) }
    }

    // MARK: - Sending

    /// Sends the input line in the current send mode. Returns false (with `errorText` set) if nothing was sent.
    @discardableResult
    func send(_ text: String) -> Bool {
        guard let data = payload(text), write(data) else { return false }
        history.add(text)
        defaults.set(try? JSONEncoder().encode(history), forKey: Pref.history)
        return true
    }

    /// Bytes for the input line in the current send mode; nil (with `errorText` set) for invalid HEX.
    private func payload(_ text: String) -> Data? {
        guard sendMode == .hex else { return EscapeDecoder.decode(text) + lineEnding.data }
        do {
            return try HexFormatter.parse(text)
        } catch {
            var token = text
            if case let HexError.invalid(bad) = error { token = bad }
            errorText = String(localized: "Invalid HEX input: \(token)")
            return nil
        }
    }

    /// The period actually used for repeat send: never below 10 ms.
    var repeatDelay: Duration { .milliseconds(max(10, repeatInterval)) }

    /// Sends the line now and then again every `repeatDelay` until `stopRepeat()`, a disconnect or a
    /// send error. The payload is fixed at start; only the first send goes into the history.
    func startRepeat(_ text: String) {
        stopRepeat()
        guard let data = payload(text), !data.isEmpty, send(text) else { return }
        isRepeating = true
        repeatTask = Task { [weak self] in
            while let delay = self?.repeatDelay {
                try? await Task.sleep(for: delay)
                guard let self, !Task.isCancelled, self.isRepeating else { return }
                if !self.write(data) { return self.stopRepeat() }
            }
        }
    }

    func stopRepeat() {
        repeatTask?.cancel()
        repeatTask = nil
        isRepeating = false
    }

    /// Macros are always text (escapes + current line ending), whatever the send mode.
    func sendMacro(_ text: String) {
        _ = write(EscapeDecoder.decode(text) + lineEnding.data)
    }

    func sendFile(_ url: URL) {
        // ponytail: the whole file is read into memory and queued as one write, no progress or cancel
        // (disconnect aborts it). Upgrade: chunked writes with a progress indicator.
        do { _ = write(try Data(contentsOf: url)) } catch { report(error) }
    }

    private func write(_ data: Data) -> Bool {
        guard let port else {
            errorText = String(localized: "Not connected")
            return false
        }
        guard !data.isEmpty else { return true }
        if localEcho { show(hardWrap(String(decoding: data, as: UTF8.self)), stamp: stamp(), bytes: nil) }
        // SerialPort.write blocks until done; a serial queue keeps it off the main thread and in order.
        writeQueue.async { [weak self] in
            do {
                try port.write(data)
                Task { @MainActor in self?.txCount += data.count }
            } catch {
                Task { @MainActor in
                    self?.report(error)
                    self?.stopRepeat()
                }
            }
        }
        return true
    }

    // MARK: - Receive pipeline

    // ponytail: decoding and ANSI parsing run on the main actor, one hop per chunk (≤16 KB). Fine for
    // a few MB/s; move the pipeline into a background actor if profiling ever shows main-thread stalls.
    private func receive(_ chunk: Data) {
        rxTotal += chunk.count
        raw.append(chunk)
        let cap = scrollbackLimit * 16
        if raw.count > cap * 2 {
            let drop = (raw.count - cap) / 16 * 16
            raw = Data(raw.dropFirst(drop))
            rawOffset += drop
        }

        let text = hardWrap(decoder.decode(chunk))
        let lines = assembler.feed(text)
        if !paused {
            for line in lines {
                if let values = PlotParser.parse(line) { addPlotSample(values) }
            }
        }
        if !flash.elfs.isEmpty { lines.forEach(decodeBacktrace) }
        // One timestamp per chunk, shared by the log file and the screen so the two always agree.
        let stamp = stamp()
        if let logHandle {
            do {
                try logHandle.write(contentsOf: stamp.map { stamp in Data(prefixer.apply(text) { stamp }.utf8) } ?? chunk)
            } catch {
                stopLogging()
                errorText = String(localized: "Logging stopped: \(error.localizedDescription)")
            }
        }
        show(text, stamp: stamp, bytes: chunk)
    }

    private func hardWrap(_ text: String) -> String {
        let utf8 = text.utf8
        if column + utf8.count <= Self.maxLineLength {
            if let newline = utf8.lastIndex(of: 0x0A) {
                column = utf8.distance(from: newline, to: utf8.endIndex) - 1
            } else {
                column += utf8.count
            }
            return text
        }
        var out = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            if scalar == "\n" {
                column = 0
            } else if column >= Self.maxLineLength {
                out.append("\n")
                column = 0
            }
            if scalar != "\n" { column += 1 }
            out.append(scalar)
        }
        return String(out)
    }

    private func stamp() -> String? {
        timestamps ? Self.stampFormatter.string(from: Date()) + " " : nil
    }

    /// The log file gets its timestamps from `prefixer` (the screen adds its own in `show`).
    /// A fresh prefixer assumes "at line start"; if we are mid-line, feed it a character to say so.
    private func resetPrefixer() {
        prefixer = LinePrefixer()
        if !partial.isEmpty { _ = prefixer.apply("x") { "" } }
    }

    /// Timestamps are drawn in the secondary text colour whatever ANSI style the device has active.
    private static let stampStyle: TextStyle = {
        var style = TextStyle()
        style.dim = true
        return style
    }()

    /// Parses text into the line model and queues it for the view. `stamp` is put in front of every
    /// line that starts here, as its own neutral run. `bytes` is what the HEX view shows.
    private func show(_ text: String, stamp: String?, bytes: Data?) {
        var completed: [[StyledRun]] = []
        var runs: [StyledRun] = []   // what the view gets: same text as the model, newlines included
        func emit(_ text: String, _ style: TextStyle) {
            if runs.last?.style == style { runs[runs.count - 1].text += text } else { runs.append(StyledRun(text: text, style: style)) }
        }
        func addToLine(_ text: String, _ style: TextStyle) {
            if partial.isEmpty, let stamp {
                partial.append(StyledRun(text: stamp, style: Self.stampStyle))
                emit(stamp, Self.stampStyle)
            }
            guard !text.isEmpty else { return }
            partial.append(StyledRun(text: text, style: style))
            emit(text, style)
        }
        for run in ansi.parse(text) {
            for (i, part) in run.text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
                if i > 0 {
                    addToLine("", run.style)   // an empty line still gets its timestamp
                    completed.append(partial)
                    partial = []
                    emit("\n", run.style)
                }
                if !part.isEmpty { addToLine(String(part), run.style) }
            }
        }
        lines.append(contentsOf: completed)
        let limit = scrollbackLimit
        if lines.count > limit { lines.removeFirst(lines.count - limit) }

        if terminalSink == nil || paused { needsReload = true }
        if !needsReload {
            if hexView {
                if let bytes { pendingBytes.append(bytes) }
            } else if filter.isEmpty {
                pendingRuns.append(contentsOf: runs)
            } else {
                for line in completed where matches(line) { pendingRuns.append(contentsOf: terminated(line)) }
            }
        }
        scheduleFlush()
    }

    private func scheduleFlush() {
        if ContinuousClock.now - lastFlush >= Self.flushInterval {
            flush()
        } else if !flushScheduled {
            flushScheduled = true
            Task { [weak self] in
                try? await Task.sleep(for: Self.flushInterval)
                self?.flush()
            }
        }
    }

    /// Adds app-generated lines (flashing tool output, decoded crash frames) to the terminal in their
    /// own style, above the device's unfinished line. They are not logged, plotted or sent anywhere.
    // ponytail: the view is re-rendered from the model (coalesced to the flush rate) instead of being
    // patched in place; fine for the occasional note, patch incrementally if notes ever become a stream.
    func insertNote(_ text: String, style: TextStyle) {
        var plain = ANSIParser()   // strips the tool's own escapes without touching the device's ANSI state
        for line in plain.parse(text).map(\.text).joined().split(separator: "\n", omittingEmptySubsequences: false) {
            lines.append([StyledRun(text: String(line), style: style)])
        }
        let limit = scrollbackLimit
        if lines.count > limit { lines.removeFirst(lines.count - limit) }
        needsReload = true
        scheduleFlush()
    }

    private func matches(_ line: [StyledRun]) -> Bool {
        line.map(\.text).joined().localizedCaseInsensitiveContains(filter)
    }

    private func terminated(_ line: [StyledRun]) -> [StyledRun] {
        line + [StyledRun(text: "\n")]
    }

    /// What the terminal view should contain right now (text with filter applied, or the HEX dump).
    private func renderedRuns() -> [StyledRun] {
        if hexView { return [StyledRun(text: HexFormatter.dump(raw, offset: rawOffset))] }
        if filter.isEmpty { return lines.flatMap(terminated) + partial }
        return lines.filter(matches).flatMap(terminated)
    }

    /// Plain text of the terminal model, as shown (used by Save Output and tests).
    var displayText: String { renderedRuns().map(\.text).joined() }

    func reloadDisplay() {
        needsReload = true
        flush()
    }

    /// Publishes coalesced state to the UI: counters, plot, and the terminal view (at most ~30 Hz).
    private func flush() {
        flushScheduled = false
        lastFlush = .now
        if rxCount != rxTotal { rxCount = rxTotal }
        if plotDirty {
            plotDirty = false
            plotSeries = plotData
        }
        guard let terminalSink, !paused else { return }
        if needsReload {
            needsReload = false
            pendingRuns = []
            pendingBytes = Data()
            setHexTail(hexView ? raw : Data())
            terminalSink(true, 0, renderedRuns())
        } else if !pendingBytes.isEmpty {
            // Redraw the incomplete last row together with the new bytes so rows stay 16 wide.
            // ponytail: HexFormatter.dump formats byte by byte (String(format:)), so the HEX view is only
            // measured-good at ordinary UART rates; give dump a lookup table if MB/s streams lag here.
            let bytes = hexTail + pendingBytes
            pendingBytes = Data()
            let run = StyledRun(text: HexFormatter.dump(bytes, offset: rawOffset + raw.count - bytes.count))
            let cut = hexTailLength
            setHexTail(bytes)
            terminalSink(false, cut, [run])
        } else if !pendingRuns.isEmpty {
            let runs = pendingRuns
            pendingRuns = []
            terminalSink(false, 0, runs)
        }
    }

    private func setHexTail(_ bytes: Data) {
        hexTail = Data(bytes.suffix(bytes.count % 16))
        hexTailLength = hexTail.isEmpty ? 0 : HexFormatter.dump(hexTail).utf16.count
    }

    /// Clears the terminal (text and HEX) and the plot. Byte counters keep running.
    func clear() {
        lines = []
        partial = []
        raw = Data()
        rawOffset = 0
        column = 0
        resetPrefixer()
        plotData = []
        plotIndex = 0
        plotDirty = true
        reloadDisplay()
    }

    // MARK: - Plot

    private func addPlotSample(_ values: [PlotValue]) {
        plotIndex += 1
        let window = plotWindow
        for (i, value) in values.enumerated() {
            while channelNames.count <= i {
                channelNames.append(String(localized: "Channel \(channelNames.count + 1)"))
            }
            let name = value.label ?? channelNames[i]
            var index = plotData.firstIndex { $0.name == name }
            if index == nil {
                // ponytail: at most 16 series; further labels are ignored so garbage input cannot
                // create series without bound. Raise maxPlotSeries if someone really plots more.
                guard plotData.count < Self.maxPlotSeries else { continue }
                plotData.append(PlotSeries(name: name))
                index = plotData.count - 1
            }
            plotData[index!].points.append(PlotPoint(x: plotIndex, y: value.value))
            let extra = plotData[index!].points.count - window
            if extra > 0 { plotData[index!].points.removeFirst(extra) }
        }
        plotDirty = true
    }

    /// Y range that just fits the data, with 5 % padding (like Arduino Serial Plotter) instead of
    /// always including zero. A flat signal gets a band around its value so the line is visible.
    static func plotDomain(_ series: [PlotSeries]) -> ClosedRange<Double> {
        let values = series.flatMap { $0.points.map(\.y) }
        guard let low = values.min(), let high = values.max() else { return 0...1 }
        let padding = high > low ? (high - low) * 0.05 : max(abs(high) * 0.05, 1)
        return (low - padding)...(high + padding)
    }

    /// The plot window as CSV: a header with the series names, then one row per sample index;
    /// a series without a value at that index leaves its cell empty.
    var plotCSV: String {
        func quoted(_ field: String) -> String {
            field.contains { ",\"\r\n".contains($0) } ? "\"" + field.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : field
        }
        let columns = plotData.map { Dictionary($0.points.map { ($0.x, $0.y) }, uniquingKeysWith: { $1 }) }
        var csv = (["sample"] + plotData.map { quoted($0.name) }).joined(separator: ",") + "\n"
        for x in Set(columns.flatMap(\.keys)).sorted() {
            csv += (["\(x)"] + columns.map { $0[x].map { "\($0)" } ?? "" }).joined(separator: ",") + "\n"
        }
        return csv
    }

    // MARK: - Files

    func exportPlot(to url: URL) {
        do { try Data(plotCSV.utf8).write(to: url) } catch { report(error) }
    }

    func saveOutput(to url: URL) {
        do { try Data(displayText.utf8).write(to: url) } catch { report(error) }
    }

    /// Starts writing received data to `url` (truncating it): raw bytes, or timestamped text when timestamps are on.
    func startLogging(to url: URL) {
        stopLogging()
        do {
            try Data().write(to: url)
            logHandle = try FileHandle(forWritingTo: url)
            logURL = url
            resetPrefixer()
        } catch {
            report(error)
        }
    }

    func stopLogging() {
        try? logHandle?.close()
        logHandle = nil
        logURL = nil
    }

    // MARK: - Find and errors

    func find(_ action: Int) { terminalFind?(action) }

    private func report(_ error: Error) {
        errorText = Self.describe(error)
    }

    static func describe(_ error: Error) -> String {
        guard let error = error as? SerialError else { return error.localizedDescription }
        switch error {
        case let .openFailed(path, code):
            let reason: String
            switch code {
            case EBUSY: reason = String(localized: "the port is in use by another application")
            case EACCES, EPERM: reason = String(localized: "permission denied")
            case ENOENT, ENXIO: reason = String(localized: "no such device")
            default: reason = String(cString: strerror(code))
            }
            return String(localized: "Cannot open \(path): \(reason)")
        case let .configurationFailed(code):
            return String(localized: "Cannot configure the port: \(String(cString: strerror(code)))")
        case let .writeFailed(code):
            return String(localized: "Write failed: \(String(cString: strerror(code)))")
        case .notOpen:
            return String(localized: "Not connected")
        }
    }
}
