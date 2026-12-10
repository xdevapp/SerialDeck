// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Alexey Pazyuk

import AppKit
import SwiftUI
import Testing
import SerialText
@testable import SerialDesk

/// The real TerminalView (NSTextView) hosted in an offscreen window and fed by a real Session.
@MainActor @Suite(.serialized)
struct TerminalViewTests {
    let defaults = UserDefaults(suiteName: "SerialDeskTests-\(UUID().uuidString)")!
    let session: Session
    let window: NSWindow
    let textView: NSTextView

    init() throws {
        session = Session(defaults: defaults)
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 500), styleMask: [.titled],
                          backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: TerminalView(session: session, fontSize: 12, scrollback: 1000, autoscroll: true))
        window.contentView?.layoutSubtreeIfNeeded()
        func find(_ view: NSView) -> NSTextView? {
            view as? NSTextView ?? view.subviews.lazy.compactMap(find).first
        }
        textView = try #require(window.contentView.flatMap(find))
    }

    @Test func showsStyledTextAndIsReadOnlyWithFindBar() async throws {
        let pty = try PTY()
        session.selectedPath = pty.path
        session.connect()
        pty.send("plain \u{1B}[1;31mred bold\u{1B}[0m\n")
        #expect(await waitUntil { textView.string == "plain red bold\n" })
        #expect(!textView.isEditable && textView.isSelectable && textView.usesFindBar)
        let storage = try #require(textView.textStorage)
        let plain = storage.attributes(at: 0, effectiveRange: nil)
        let red = storage.attributes(at: 8, effectiveRange: nil)
        #expect(plain[.foregroundColor] as? NSColor == NSColor.textColor)
        #expect(red[.foregroundColor] as? NSColor != NSColor.textColor)
        #expect((plain[.font] as? NSFont)?.isFixedPitch == true)
        #expect((red[.font] as? NSFont)?.fontDescriptor.symbolicTraits.contains(.bold) == true)

        session.hexView = true
        #expect(textView.string == HexFormatter.dump(Data("plain \u{1B}[1;31mred bold\u{1B}[0m\n".utf8)))
        session.hexView = false
        session.filter = "nothing matches"
        #expect(textView.string.isEmpty)
    }

    /// 4 MB of coloured log lines as fast as the pty takes them: everything is received, the view
    /// stays bounded by the scrollback limit and the main thread keeps getting turns.
    @Test func fastStreamStaysBoundedAndResponsive() async throws {
        defaults.set(1000, forKey: Pref.scrollback)
        let pty = try PTY()
        session.selectedPath = pty.path
        session.connect()

        let lineCount = 60_000
        var payload = Data()
        for i in 1...lineCount {
            payload.append(Data("\u{1B}[0;3\(i % 7 + 1)mI (\(i)) app: sensor reading number \(i) is nominal, heap ok\u{1B}[0m\r\n".utf8))
        }
        let total = payload.count
        let stream = payload
        let master = pty.master
        Thread.detachNewThread {
            stream.withUnsafeBytes { buffer in
                var offset = 0
                while offset < buffer.count {
                    let n = write(master, buffer.baseAddress! + offset, min(8192, buffer.count - offset))
                    if n <= 0 { break }
                    offset += n
                }
            }
        }

        let clock = ContinuousClock()
        let start = clock.now
        var last = start
        var worstGap = Duration.zero
        while session.rxCount < total, clock.now - start < .seconds(60) {
            try await Task.sleep(for: .milliseconds(5))
            worstGap = max(worstGap, clock.now - last)
            last = clock.now
        }
        let elapsed = clock.now - start
        #expect(session.rxCount == total)
        #expect(await waitUntil { textView.string.hasSuffix("number \(lineCount) is nominal, heap ok\n") })
        let shown = textView.string.utf8.count { $0 == 0x0A }
        #expect(shown >= 1000 && shown <= 1100)
        #expect(session.displayText.utf8.count { $0 == 0x0A } == 1000)
        #expect(worstGap < .milliseconds(500))
        let rate = Double(total) / 1_048_576 / (Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18)
        print("fast stream: \(total) bytes in \(elapsed), \(String(format: "%.1f", rate)) MB/s, worst main-thread gap \(worstGap)")
    }
}
