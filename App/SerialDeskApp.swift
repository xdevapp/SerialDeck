// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Alexey Pazyuk

import AppKit
import SwiftUI

@main
struct SerialDeskApp: App {
    init() { Pref.register(in: .standard) }

    var body: some Scene {
        // Every window (or tab) gets its own ContentView and therefore its own Session.
        WindowGroup(id: "main") { ContentView() }
            .defaultSize(width: 1200, height: 720)   // wide enough that the toolbar does not overflow
            .commands { AppCommands() }
        Settings { SettingsView() }
    }
}

struct AppCommands: Commands {
    @FocusedValue(Session.self) private var session
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button("About SerialDesk") {
                let credits = String(localized: "A native serial monitor and plotter for Arduino, ESP32 and other UART devices.")
                NSApp.orderFrontStandardAboutPanel(options: [.credits: NSAttributedString(string: credits, attributes: [
                    .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
                    .foregroundColor: NSColor.labelColor,
                ])])
                NSApp.activate()
            }
        }
        CommandGroup(after: .newItem) {
            Button("New Tab") { newTab() }.keyboardShortcut("t")
        }
        CommandGroup(after: .saveItem) {   // after, not replacing: .saveItem also holds Close
            Divider()
            Button("Save Output…") { session.map(Panels.saveOutput) }.keyboardShortcut("s")
            Button("Export Plot as CSV…") { session.map(Panels.exportPlot) }
                .disabled(session?.plotSeries.isEmpty ?? true)
            if session?.logURL == nil {
                Button("Start Logging…") { session.map(Panels.toggleLogging) }.keyboardShortcut("l", modifiers: [.command, .shift])
            } else {
                Button("Stop Logging") { session?.stopLogging() }.keyboardShortcut("l", modifiers: [.command, .shift])
            }
            Divider()
            Button("Send File…") { session.map(Panels.sendFile) }
        }
        CommandGroup(after: .pasteboard) {
            Divider()
            Button("Find…") { session?.find(NSTextFinder.Action.showFindInterface.rawValue) }.keyboardShortcut("f")
            Button("Find Next") { session?.find(NSTextFinder.Action.nextMatch.rawValue) }.keyboardShortcut("g")
            Button("Find Previous") { session?.find(NSTextFinder.Action.previousMatch.rawValue) }
                .keyboardShortcut("g", modifiers: [.command, .shift])
            Divider()
            Button("Clear Output") { session?.clear() }.keyboardShortcut("k")
        }
        CommandGroup(before: .toolbar) {
            Button("Terminal") { session?.viewMode = .terminal }.keyboardShortcut("1")
            Button("Plotter") { session?.viewMode = .plotter }.keyboardShortcut("2")
            Divider()
            Toggle("Show as HEX", isOn: Binding(get: { session?.hexView ?? false }, set: { session?.hexView = $0 }))
            Toggle("Timestamps", isOn: Binding(get: { session?.timestamps ?? false }, set: { session?.timestamps = $0 }))
            Toggle("Autoscroll", isOn: Binding(get: { session?.autoscroll ?? false }, set: { session?.autoscroll = $0 }))
            Toggle("Pause", isOn: Binding(get: { session?.paused ?? false }, set: { session?.paused = $0 }))
            Divider()
        }
        CommandMenu("Port") {
            if session?.state ?? .disconnected == .disconnected {
                Button("Connect") { session?.connect() }.keyboardShortcut("d")
            } else {
                Button("Disconnect") { session?.disconnect() }.keyboardShortcut("d")
            }
            Divider()
            Toggle(isOn: Binding(get: { session?.dtr ?? false }, set: { session?.setDTR($0) })) { Text(verbatim: "DTR") }
            Toggle(isOn: Binding(get: { session?.rts ?? false }, set: { session?.setRTS($0) })) { Text(verbatim: "RTS") }
            Divider()
            Button("Send Break") { session?.sendBreak() }
            Button("Reset ESP32") { session?.resetESP32() }.keyboardShortcut("r", modifiers: [.command, .shift])
            Button("ESP32 Bootloader") { session?.enterESP32Bootloader() }
            Divider()
            FlashMenuItems(session: session)
        }
    }

    /// Opens a new session as a tab of the current window.
    @MainActor
    private func newTab() {
        let before = NSApp.windows
        let host = NSApp.keyWindow
        openWindow(id: "main")
        // ponytail: assumes SwiftUI has created the window by the next main-loop turn; if it has not,
        // the session simply stays a separate window. Upgrade: an AppKit window controller with newWindowForTab.
        Task { @MainActor in
            guard let host, let new = NSApp.windows.first(where: { !before.contains($0) && $0.canBecomeMain }) else { return }
            host.addTabbedWindow(new, ordered: .above)
            new.makeKeyAndOrderFront(nil)
        }
    }
}
