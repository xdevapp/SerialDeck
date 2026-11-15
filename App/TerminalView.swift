// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Alexey Pazyuk

import AppKit
import SwiftUI
import SerialText

/// The log view: a read-only NSTextView fed with batches of styled runs by `Session`.
struct TerminalView: NSViewRepresentable {
    let session: Session
    var fontSize: Double
    var scrollback: Int
    var autoscroll: Bool

    func makeCoordinator() -> Coordinator { Coordinator(session: session) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = TerminalScrollView()
        scroll.hasVerticalScroller = true
        scroll.borderType = .noBorder

        let text = NSTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        text.autoresizingMask = [.width]
        text.isVerticallyResizable = true
        text.isHorizontallyResizable = false
        text.minSize = .zero
        text.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        text.textContainer?.widthTracksTextView = true
        text.isEditable = false
        text.isSelectable = true
        text.usesFindBar = true
        text.isIncrementalSearchingEnabled = true
        text.textContainerInset = NSSize(width: 4, height: 6)
        text.backgroundColor = .textBackgroundColor
        text.layoutManager?.allowsNonContiguousLayout = true   // also opts into TextKit 1, which appends cheaply
        text.setAccessibilityLabel(String(localized: "Terminal output"))
        scroll.documentView = text

        let coordinator = context.coordinator
        coordinator.textView = text
        coordinator.fontSize = fontSize
        coordinator.limit = scrollback
        coordinator.autoscroll = autoscroll
        scroll.onUserScroll = { [weak coordinator] in coordinator?.userScrolled() }
        NotificationCenter.default.addObserver(
            coordinator, selector: #selector(Coordinator.liveScrolled),
            name: NSScrollView.didLiveScrollNotification, object: scroll)
        session.terminalFind = { [weak coordinator] in coordinator?.find($0) }
        session.terminalSink = { [weak coordinator] in coordinator?.apply(reset: $0, cut: $1, runs: $2) }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let coordinator = context.coordinator
        coordinator.limit = scrollback
        if coordinator.autoscroll != autoscroll {
            coordinator.autoscroll = autoscroll
            if autoscroll { coordinator.textView?.scrollToEndOfDocument(nil) }
        }
        if coordinator.fontSize != fontSize {
            coordinator.fontSize = fontSize
            session.reloadDisplay()   // attributes carry the font, so re-render
        }
    }

    @MainActor
    final class Coordinator: NSObject {
        let session: Session
        weak var textView: NSTextView?
        var limit = 10_000
        var autoscroll = true
        var fontSize = 12.0 { didSet { attributeCache = [:] } }
        private var lineCount = 0
        private var attributeCache: [TextStyle: [NSAttributedString.Key: Any]] = [:]

        init(session: Session) { self.session = session }

        func apply(reset: Bool, cut: Int, runs: [StyledRun]) {
            guard let textView, let storage = textView.textStorage else { return }
            let chunk = NSMutableAttributedString()
            var newlines = 0
            for run in runs {
                chunk.append(NSAttributedString(string: run.text, attributes: attributes(run.style)))
                newlines += run.text.utf8.count { $0 == 0x0A }
            }
            storage.beginEditing()
            if reset {
                storage.setAttributedString(chunk)
                lineCount = newlines
            } else {
                if cut > 0, cut <= storage.length {
                    let range = NSRange(location: storage.length - cut, length: cut)
                    lineCount -= storage.mutableString.substring(with: range).utf8.count { $0 == 0x0A }
                    storage.deleteCharacters(in: range)
                }
                storage.append(chunk)
                lineCount += newlines
            }
            // Trim the scrollback with 10 % slack so the head is not cut on every batch.
            // ponytail: when autoscroll is off, trimming shifts the text under the reader; compensate
            // the scroll offset by the removed height if that proves annoying.
            if lineCount > limit + limit / 10 {
                let string = storage.mutableString
                var location = 0
                while lineCount > limit {
                    let found = string.range(of: "\n", range: NSRange(location: location, length: string.length - location))
                    if found.location == NSNotFound { break }
                    location = found.location + 1
                    lineCount -= 1
                }
                storage.deleteCharacters(in: NSRange(location: 0, length: location))
            }
            storage.endEditing()
            if autoscroll { textView.scrollToEndOfDocument(nil) }
        }

        func find(_ action: Int) {
            guard let textView else { return }
            textView.window?.makeFirstResponder(textView)
            let item = NSMenuItem()
            item.tag = action
            textView.performTextFinderAction(item)
        }

        /// Scrolling up by hand turns autoscroll off; scrolling back to the bottom turns it on again.
        func userScrolled() {
            guard let textView, let clip = textView.enclosingScrollView?.contentView else { return }
            let atBottom = clip.bounds.maxY >= textView.frame.height - 2 * fontSize
            if session.autoscroll != atBottom { session.autoscroll = atBottom }
        }

        @objc func liveScrolled(_ note: Notification) { userScrolled() }

        private func attributes(_ style: TextStyle) -> [NSAttributedString.Key: Any] {
            if let cached = attributeCache[style] { return cached }
            if attributeCache.count > 512 { attributeCache = [:] }   // truecolor logs could grow it forever
            var foreground = style.foreground.map { Self.color($0, dim: style.dim) }
                ?? (style.dim ? NSColor.secondaryLabelColor : NSColor.textColor)
            var background = style.background.map { Self.color($0, dim: false) }
            if style.inverse {
                (foreground, background) = (background ?? .textBackgroundColor, foreground)
            }
            var attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedSystemFont(ofSize: fontSize, weight: style.bold ? .bold : .regular),
                .foregroundColor: foreground,
            ]
            if let background { attributes[.backgroundColor] = background }
            if style.underline { attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue }
            if style.italic { attributes[.obliqueness] = 0.2 }
            attributeCache[style] = attributes
            return attributes
        }

        // The 16 standard colours as (light appearance, dark appearance) pairs chosen to stay readable
        // on the system text background in both. "Black" and "white" are deliberately greys.
        private static let standard: [(UInt32, UInt32)] = [
            (0x000000, 0x8A8A8A), (0xC4261B, 0xFF6B60), (0x008A00, 0x5AD75A), (0x946200, 0xE5C043),
            (0x0A4BD6, 0x6CA8FF), (0xA626A4, 0xE07BE0), (0x007F8C, 0x4FD6E0), (0x5C5C5C, 0xD0D0D0),
            (0x666666, 0xA8A8A8), (0xE0321B, 0xFF8A80), (0x1A9E1A, 0x7BF07B), (0xB07A00, 0xFFE066),
            (0x2A6BF0, 0x8FC0FF), (0xC040C0, 0xF0A0F0), (0x0097A7, 0x7FE9F0), (0x3A3A3A, 0xFFFFFF),
        ]

        // ponytail: 256-colour cube/greys and truecolor are used verbatim, so a device that picks e.g.
        // pure yellow can be hard to read in light mode. Upgrade: clamp contrast against the background.
        private static func color(_ color: ANSIColor, dim: Bool) -> NSColor {
            let alpha = dim ? 0.6 : 1.0
            func rgb(_ value: UInt32) -> NSColor {
                NSColor(srgbRed: CGFloat(value >> 16 & 0xFF) / 255, green: CGFloat(value >> 8 & 0xFF) / 255,
                        blue: CGFloat(value & 0xFF) / 255, alpha: alpha)
            }
            switch color {
            case .palette(let n) where n < 16, .standard(let n):
                let (light, dark) = standard[Int(n) & 15]
                return NSColor(name: nil) { appearance in
                    appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? rgb(dark) : rgb(light)
                }
            case .palette(let n) where n >= 232:
                let level = UInt32(8 + 10 * (Int(n) - 232))
                return rgb(level << 16 | level << 8 | level)
            case .palette(let n):
                let levels: [UInt32] = [0, 95, 135, 175, 215, 255]
                let index = Int(n) - 16
                return rgb(levels[index / 36] << 16 | levels[index / 6 % 6] << 8 | levels[index % 6])
            case .rgb(let r, let g, let b):
                return rgb(UInt32(r) << 16 | UInt32(g) << 8 | UInt32(b))
            }
        }
    }
}

/// Reports wheel scrolling: legacy mouse wheels do not post live-scroll notifications.
private final class TerminalScrollView: NSScrollView {
    var onUserScroll: (() -> Void)?

    override func scrollWheel(with event: NSEvent) {
        super.scrollWheel(with: event)
        onUserScroll?()
    }
}
