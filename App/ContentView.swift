// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Alexey Pazyuk

import AppKit
import SwiftUI
import SerialIO

struct ContentView: View {
    @State private var session = Session()
    @AppStorage(Pref.fontSize) private var fontSize = 12.0
    @AppStorage(Pref.scrollback) private var scrollback = 10_000

    var body: some View {
        VStack(spacing: 0) {
            DisplayBar(session: session)
            Divider()
            if let error = session.errorText {
                HStack {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
                    Text(verbatim: error).textSelection(.enabled)
                    Spacer()
                    Button { session.errorText = nil } label: { Label("Dismiss", systemImage: "xmark") }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .help("Dismiss")
                        .accessibilityLabel("Dismiss")
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(.yellow.opacity(0.15))
                Divider()
            }
            ZStack {
                // Always alive (hidden under the plotter) so its scroll position and find bar survive switching.
                TerminalView(session: session, fontSize: fontSize, scrollback: scrollback, autoscroll: session.autoscroll)
                if session.viewMode == .plotter {
                    PlotterView(session: session).background(.background)
                }
            }
            Divider()
            SendBar(session: session)
            Divider()
            StatusBar(session: session)
        }
        .frame(minWidth: 780, minHeight: 440)
        .toolbar {
            ToolbarItem { PortPicker(session: session) }
            ToolbarItem { BaudPicker(session: session) }
            ToolbarItem { ConnectButton(session: session) }
            ToolbarItem { LineControls(session: session) }
            ToolbarItem {
                Picker("View", selection: Bindable(session).viewMode) {
                    Label("Terminal", systemImage: "terminal").tag(Session.ViewMode.terminal)
                    Label("Plotter", systemImage: "chart.xyaxis.line").tag(Session.ViewMode.plotter)
                }
                .pickerStyle(.segmented)
                .help("Switch between terminal and plotter")
            }
        }
        .navigationTitle(session.selectedPort.map(USBChips.displayName) ?? "SerialDesk")
        .focusedSceneValue(session)
        .sheet(isPresented: Bindable(session.flash).isPresented) { FlashSheet(session: session) }
    }
}

// MARK: - Toolbar

private struct PortPicker: View {
    @Bindable var session: Session

    var body: some View {
        Picker("Port", selection: $session.selectedPath) {
            if session.ports.isEmpty && session.selectedPath == nil {
                Text("No Ports").tag(String?.none)
            }
            ForEach(session.ports) { port in
                Text(verbatim: label(port)).tag(String?.some(port.path))
            }
            if let path = session.selectedPath, session.selectedPort == nil {
                Text("\((path as NSString).lastPathComponent) (not available)").tag(String?.some(path))
            }
        }
        .frame(minWidth: 150)
        .help([session.selectedPath, session.selectedPort?.serialNumber].compactMap { $0 }.joined(separator: " · "))
    }

    /// Name plus VID:PID when known; the device node is added when two ports would look the same.
    private func label(_ port: PortInfo) -> String {
        func base(_ p: PortInfo) -> String {
            guard let vid = p.vendorID, let pid = p.productID else { return p.name }
            return USBChips.displayName(p) + String(format: " (%04X:%04X)", vid, pid)
        }
        let text = base(port)
        guard session.ports.filter({ base($0) == text }).count > 1 else { return text }
        return text + " — " + (port.path as NSString).lastPathComponent
    }
}

private struct BaudPicker: View {
    @Bindable var session: Session
    @State private var askCustom = false
    @State private var custom = ""

    var body: some View {
        let current = session.settings.baudRate
        Picker("Baud Rate", selection: Binding(
            get: { current },
            set: { if $0 < 0 { custom = String(current); askCustom = true } else { session.settings.baudRate = $0 } }
        )) {
            ForEach(PortSettings.standardBaudRates, id: \.self) { Text(verbatim: String($0)).tag($0) }
            if !PortSettings.standardBaudRates.contains(current) { Text(verbatim: String(current)).tag(current) }
            Divider()
            Text("Custom…").tag(-1)
        }
        .help("Baud rate")
        .alert("Custom Baud Rate", isPresented: $askCustom) {
            TextField("Baud rate", text: $custom)
            Button("OK") {
                if let rate = Int(custom.trimmingCharacters(in: .whitespaces)), rate > 0 {
                    session.settings.baudRate = rate
                } else {
                    session.errorText = String(localized: "Invalid baud rate: \(custom)")
                }
            }
            Button("Cancel", role: .cancel) {}
        }
    }
}

private struct ConnectButton: View {
    let session: Session

    var body: some View {
        Button { session.toggleConnection() } label: {
            HStack(spacing: 5) {
                StateDot(state: session.state)
                if session.state == .disconnected { Text("Connect") } else { Text("Disconnect") }
            }
        }
        .disabled(session.selectedPath == nil)
        .help(session.statusText)
    }
}

struct StateDot: View {
    let state: Session.State

    var body: some View {
        Circle()
            .fill(state == .connected ? Color.green : state == .waiting ? Color.orange : Color.secondary)
            .frame(width: 8, height: 8)
            .accessibilityHidden(true)
    }
}

/// Port parameters popover, DTR/RTS and the device actions menu.
private struct LineControls: View {
    @Bindable var session: Session
    @State private var showSettings = false

    var body: some View {
        HStack(spacing: 6) {
            Button { showSettings = true } label: { Label("Port Settings", systemImage: "slider.horizontal.3") }
                .help("Data bits, parity, stop bits, flow control")
                .accessibilityLabel("Port Settings")
                .popover(isPresented: $showSettings, arrowEdge: .bottom) {
                    Form {
                        Picker("Data bits", selection: $session.settings.dataBits) {
                            ForEach(5...8, id: \.self) { Text(verbatim: String($0)).tag($0) }
                        }
                        Picker("Parity", selection: $session.settings.parity) {
                            Text("None").tag(Parity.none)
                            Text("Even").tag(Parity.even)
                            Text("Odd").tag(Parity.odd)
                        }
                        Picker("Stop bits", selection: $session.settings.stopBits) {
                            ForEach(1...2, id: \.self) { Text(verbatim: String($0)).tag($0) }
                        }
                        Picker("Flow control", selection: $session.settings.flowControl) {
                            Text("None").tag(FlowControl.none)
                            Text(verbatim: "RTS/CTS").tag(FlowControl.rtscts)
                            Text(verbatim: "XON/XOFF").tag(FlowControl.xonxoff)
                        }
                    }
                    .padding()
                    .frame(width: 260)
                }
            Group {
                Toggle(isOn: Binding(get: { session.dtr }, set: { session.setDTR($0) })) { Text(verbatim: "DTR") }
                    .help("Toggle the DTR line")
                    .accessibilityLabel(Text(verbatim: "DTR"))
                Toggle(isOn: Binding(get: { session.rts }, set: { session.setRTS($0) })) { Text(verbatim: "RTS") }
                    .help("Toggle the RTS line")
                    .accessibilityLabel(Text(verbatim: "RTS"))
            }
            .toggleStyle(.button)
            .disabled(session.state != .connected)
            Menu {
                Group {
                    Button("Reset ESP32") { session.resetESP32() }
                    Button("ESP32 Bootloader") { session.enterESP32Bootloader() }
                    Divider()
                    Button("Send Break") { session.sendBreak() }
                }
                .disabled(session.state != .connected)
                Divider()
                FlashMenuItems(session: session)
            } label: {
                Label("Device", systemImage: "cpu")
            }
            .help("Reset, bootloader, break and firmware tools")
            .accessibilityLabel("Device")
        }
    }
}

// MARK: - Display bar

private struct DisplayBar: View {
    @Bindable var session: Session

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "line.3.horizontal.decrease.circle").foregroundStyle(.secondary)
            TextField("Filter lines", text: $session.filter)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 240)
                .disabled(session.hexView || session.viewMode == .plotter)
                .help("Show only lines containing this text")
                .accessibilityLabel("Filter lines")
            Spacer()
            Picker("Display", selection: $session.hexView) {
                Text("Text").tag(false)
                Text(verbatim: "HEX").tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .disabled(session.viewMode == .plotter)
            .help("Show received data as text or as a HEX dump")
            Group {
                Toggle(isOn: $session.timestamps) { Label("Timestamps", systemImage: "clock") }
                    .help("Prefix each line with a timestamp")
                    .accessibilityLabel("Timestamps")
                Toggle(isOn: $session.autoscroll) { Label("Autoscroll", systemImage: "arrow.down.to.line") }
                    .help("Follow new output; scrolling up turns this off")
                    .accessibilityLabel("Autoscroll")
                Toggle(isOn: $session.paused) { Label("Pause", systemImage: "pause.fill") }
                    .help("Freeze the display; data is still received")
                    .accessibilityLabel("Pause")
                Button { session.clear() } label: { Label("Clear", systemImage: "trash") }
                    .help("Clear the output and the plot")
                    .accessibilityLabel("Clear")
                if session.logURL == nil {
                    Button { Panels.toggleLogging(session) } label: { Label("Start Logging…", systemImage: "record.circle") }
                        .help("Record received data to a file")
                        .accessibilityLabel("Start Logging…")
                } else {
                    Button { session.stopLogging() } label: {
                        Label("Stop Logging", systemImage: "stop.circle.fill").foregroundStyle(.red)
                    }
                    .help("Stop recording to the log file")
                    .accessibilityLabel("Stop Logging")
                }
            }
            .toggleStyle(.button)
            .labelStyle(.iconOnly)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
    }
}

// MARK: - Status bar

private struct StatusBar: View {
    let session: Session

    var body: some View {
        HStack(spacing: 12) {
            StateDot(state: session.state)
            Text(verbatim: session.statusText)
            Spacer()
            if let url = session.logURL {
                Label {
                    Text("Logging to \(url.lastPathComponent)")
                } icon: {
                    Image(systemName: "record.circle").foregroundStyle(.red)
                }
                .help(url.path)
            }
            Text("RX: \(session.rxCount)")
            Text("TX: \(session.txCount)")
        }
        .font(.caption)
        .monospacedDigit()
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
    }
}

// MARK: - File panels (shared by buttons and menu commands)

@MainActor
enum Panels {
    static func saveOutput(_ session: Session) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = session.hexView ? "serial-output-hex.txt" : "serial-output.txt"
        if panel.runModal() == .OK, let url = panel.url { session.saveOutput(to: url) }
    }

    static func toggleLogging(_ session: Session) {
        guard session.logURL == nil else { return session.stopLogging() }
        let panel = NSSavePanel()
        let stamp = DateFormatter()
        stamp.dateFormat = "yyyyMMdd-HHmmss"
        panel.nameFieldStringValue = "serial-\(stamp.string(from: Date())).log"
        if panel.runModal() == .OK, let url = panel.url { session.startLogging(to: url) }
    }

    static func exportPlot(_ session: Session) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "serial-plot.csv"
        if panel.runModal() == .OK, let url = panel.url { session.exportPlot(to: url) }
    }

    static func sendFile(_ session: Session) {
        let panel = NSOpenPanel()
        panel.prompt = String(localized: "Send")
        if panel.runModal() == .OK, let url = panel.url { session.sendFile(url) }
    }
}
