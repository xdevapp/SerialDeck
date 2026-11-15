// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Alexey Pazyuk

public enum ANSIColor: Hashable, Sendable {
    case standard(UInt8)  // 0…15
    case palette(UInt8)
    case rgb(UInt8, UInt8, UInt8)
}

public struct TextStyle: Hashable, Sendable {
    public var foreground: ANSIColor?, background: ANSIColor?
    public var bold = false, underline = false, dim = false, italic = false, inverse = false
    public init() {}
}

public struct StyledRun: Hashable, Sendable {
    public var text: String
    public var style: TextStyle
    public init(text: String, style: TextStyle = TextStyle()) {
        self.text = text
        self.style = style
    }
}

/// Turns a text stream with ANSI escapes into styled runs. State (current style and an
/// unfinished escape sequence) persists between `parse` calls.
public struct ANSIParser: Sendable {
    private enum State: Sendable { case ground, escape, csi(String), osc }
    private var state = State.ground
    private var style = TextStyle()

    public init() {}

    public mutating func parse(_ text: String) -> [StyledRun] {
        var runs: [StyledRun] = []
        for scalar in text.unicodeScalars {
            let v = scalar.value
            // Each non-ground case either consumes the scalar (`continue`) or falls out to ground handling.
            switch state {
            case .ground:
                break
            case .escape:
                if scalar == "[" { state = .csi(""); continue }
                if scalar == "]" { state = .osc; continue }
                if (0x20...0x2F).contains(v) { continue }  // intermediate byte, e.g. ESC ( B
                state = .ground
                if (0x30...0x7E).contains(v) { continue }  // final byte of a short escape
            case .csi(let params):
                if (0x20...0x3F).contains(v) { state = .csi(params + String(scalar)); continue }
                state = .ground
                if (0x40...0x7E).contains(v) {
                    if scalar == "m" { applySGR(params) }
                    continue
                }
            case .osc:
                switch scalar {
                case "\u{07}": state = .ground; continue
                case "\u{1B}": state = .escape; continue  // ESC \ — the "\" is then eaten as a short escape
                case "\n": state = .ground  // unterminated OSC (line noise) must not swallow the stream forever
                default: continue
                }
            }
            if scalar == "\u{1B}" { state = .escape; continue }
            // Dropping every \r gives both "\r\n → \n" and "lone \r removed".
            if (v < 0x20 && scalar != "\n" && scalar != "\t") || (0x7F...0x9F).contains(v) { continue }
            if runs.last?.style == style {
                runs[runs.count - 1].text.unicodeScalars.append(scalar)
            } else {
                runs.append(StyledRun(text: String(scalar), style: style))
            }
        }
        return runs
    }

    private mutating func applySGR(_ params: String) {
        // Private/odd forms like "ESC[?1m" are not SGR — ignore them.
        guard params.allSatisfy({ ("0"..."9").contains($0) || $0 == ";" }) else { return }
        let p = params.split(separator: ";", omittingEmptySubsequences: false).map { Int($0) ?? 0 }
        var i = 0
        while i < p.count {
            let n = p[i]
            switch n {
            case 0: style = TextStyle()
            case 1: style.bold = true
            case 2: style.dim = true
            case 3: style.italic = true
            case 4: style.underline = true
            case 7: style.inverse = true
            case 22: style.bold = false; style.dim = false
            case 23: style.italic = false
            case 24: style.underline = false
            case 27: style.inverse = false
            case 30...37: style.foreground = .standard(UInt8(n - 30))
            case 90...97: style.foreground = .standard(UInt8(n - 90 + 8))
            case 39: style.foreground = nil
            case 40...47: style.background = .standard(UInt8(n - 40))
            case 100...107: style.background = .standard(UInt8(n - 100 + 8))
            case 49: style.background = nil
            case 38, 48:
                var color: ANSIColor?
                if i + 2 < p.count, p[i + 1] == 5 {
                    color = .palette(UInt8(clamping: p[i + 2]))
                    i += 2
                } else if i + 4 < p.count, p[i + 1] == 2 {
                    color = .rgb(UInt8(clamping: p[i + 2]), UInt8(clamping: p[i + 3]), UInt8(clamping: p[i + 4]))
                    i += 4
                } else {
                    i = p.count  // malformed extended colour: ignore the rest
                }
                if let color {
                    if n == 38 { style.foreground = color } else { style.background = color }
                }
            default: break
            }
            i += 1
        }
    }
}
