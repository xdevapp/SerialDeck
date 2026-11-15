// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Alexey Pazyuk

import AppKit
import SwiftUI
import Testing
import SerialFlash
@testable import SerialDeck

/// Walks the accessibility tree AppKit reports for a SwiftUI view hosted in an offscreen window
/// (never shown). Returns role and name (label, else title) of every element.
@MainActor
func accessibilityElements<V: View>(of view: V, size: NSSize) async throws -> [(role: String, name: String)] {
    // SwiftUI only builds its accessibility tree once an assistive client has asked; querying our
    // own process through the AX client API is such a request.
    var ignored: CFTypeRef?
    _ = AXUIElementCopyAttributeValue(AXUIElementCreateApplication(getpid()), "AXRole" as CFString, &ignored)
    let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = NSHostingView(rootView: view)
    window.contentView?.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(300))   // let .task modifiers and the AX activation settle
    window.contentView?.layoutSubtreeIfNeeded()
    var found: [(String, String)] = []
    func string(_ object: NSObject, _ selector: Selector) -> String {
        object.perform(selector)?.takeUnretainedValue() as? String ?? ""
    }
    func walk(_ element: Any, depth: Int) {
        guard depth < 40, let object = element as? NSObject else { return }
        let label = string(object, #selector(NSAccessibilityProtocol.accessibilityLabel))
        let title = string(object, #selector(NSAccessibilityProtocol.accessibilityTitle))
        found.append((string(object, #selector(NSAccessibilityProtocol.accessibilityRole)), label.isEmpty ? title : label))
        let children = object.perform(#selector(NSAccessibilityProtocol.accessibilityChildren))?.takeUnretainedValue() as? [Any] ?? []
        for child in children { walk(child, depth: depth + 1) }
    }
    walk(window.contentView!, depth: 0)
    window.contentView = nil   // release the hosted view (and whatever session it holds) right away
    window.close()
    return found
}

private let controlRoles: Set<String> = ["AXButton", "AXCheckBox", "AXPopUpButton", "AXRadioButton", "AXRadioGroup", "AXTextField", "AXMenuButton"]

/// Every control must have a name, and the icon-only ones must be found under their localized names.
// The AX query that switches SwiftUI accessibility on never returns on GitHub's runners (no accessibility
// permission there), so these run locally only; the workflow sets TEST_RUNNER_CI=1.
@MainActor @Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["CI"] == nil))
struct AccessibilityTests {
    private func check(_ elements: [(role: String, name: String)], expected: [String.LocalizationValue]) {
        let controls = elements.filter { controlRoles.contains($0.role) }
        #expect(controls.count >= expected.count)
        for control in controls { #expect(!control.name.isEmpty, "unnamed \(control.role)") }
        let names = Set(controls.map(\.name))
        for name in expected { #expect(names.contains(String(localized: name)), "missing \(String(localized: name))") }
    }

    @Test func mainWindowControlsAreNamed() async throws {
        let elements = try await accessibilityElements(of: ContentView(), size: NSSize(width: 1000, height: 600))
        check(elements, expected: ["Filter lines", "Display", "Timestamps", "Autoscroll", "Pause", "Clear", "Start Logging…",
                                   "Text to send", "Line ending", "Send mode", "Send", "Repeat interval in milliseconds",
                                   "Repeat", "Send File…"])
        #expect(elements.contains { $0.role == "AXTextArea" && $0.name == String(localized: "Terminal output") })
    }

    @Test func flashSheetControlsAreNamed() async throws {
        let session = Session(defaults: UserDefaults(suiteName: "SerialDeckTests-\(UUID().uuidString)")!)
        session.selectedPath = "/dev/cu.serialdeck-test"
        session.tools = ToolLocator(home: URL(fileURLWithPath: "/nonexistent"), searchPath: [])   // run no real tools
        var settings = FlashSettings()
        settings.segments = [.init(path: "/tmp/app.bin", offset: "0x10000")]
        session.saveFlashSettings(settings)
        let esp = try await accessibilityElements(of: FlashSheet(session: session), size: NSSize(width: 600, height: 500))
        check(esp, expected: ["Tool", "Auto", "Detect", "Offset", "Remove", "Add File…", "Baud rate", "Erase all flash before writing",
                              "Chip Info", "Erase Flash…", "Back Up Flash…", "Close", "Flash"])

        settings.auto = false
        settings.avr = true
        session.saveFlashSettings(settings)
        let avr = try await accessibilityElements(of: FlashSheet(session: session), size: NSSize(width: 600, height: 500))
        check(avr, expected: ["Choose…", "Board", "Close", "Flash"])
    }

    @Test func plotterExportButtonIsNamed() async throws {
        let pty = try PTY()
        let session = Session(defaults: UserDefaults(suiteName: "SerialDeckTests-\(UUID().uuidString)")!)
        session.selectedPath = pty.path
        session.connect()
        // Not left waiting to reconnect: a leftover session would grab another test's pty at the same path.
        defer { session.disconnect() }
        pty.send("1,2\n")
        #expect(await waitUntil { !session.plotSeries.isEmpty })
        let elements = try await accessibilityElements(of: PlotterView(session: session), size: NSSize(width: 600, height: 400))
        #expect(elements.contains { $0.role == "AXButton" && $0.name == String(localized: "Export Plot as CSV…") })
    }
}
