// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Alexey Pazyuk

import Foundation

/// Incremental UTF-8 decoder: a scalar split between chunks is completed by the next chunk,
/// invalid bytes become U+FFFD.
public struct UTF8StreamDecoder: Sendable {
    private var tail: [UInt8] = []

    public init() {}

    public mutating func decode(_ data: Data) -> String {
        var bytes = tail + data
        tail = []
        // Hold back an incomplete scalar at the end (at most 3 bytes).
        var i = bytes.count - 1
        while i >= 0, i >= bytes.count - 3 {
            let b = bytes[i]
            if b & 0xC0 != 0x80 {  // not a continuation byte: lead byte or ASCII
                let needed = b >= 0xF8 ? 1 : b >= 0xF0 ? 4 : b >= 0xE0 ? 3 : b >= 0xC0 ? 2 : 1
                if needed > bytes.count - i {
                    tail = Array(bytes[i...])
                    bytes.removeSubrange(i...)
                }
                break
            }
            i -= 1
        }
        return String(decoding: bytes, as: UTF8.self)
    }
}

/// Splits a text stream into completed lines (without terminators). `\n`, `\r\n` and a lone `\r`
/// each end a line; a `\r\n` split across feeds still counts as one terminator.
public struct LineAssembler: Sendable {
    public private(set) var pending = ""
    private var skipLF = false

    public init() {}

    public mutating func feed(_ text: String) -> [String] {
        var lines: [String] = []
        for scalar in text.unicodeScalars {
            let afterCR = skipLF
            skipLF = false
            if scalar == "\n" && afterCR { continue }
            if scalar == "\n" || scalar == "\r" {
                lines.append(pending)
                pending = ""
                skipLF = scalar == "\r"
            } else {
                pending.unicodeScalars.append(scalar)
            }
        }
        return lines
    }
}

/// Inserts `prefix()` before the first character of every line of a stream (timestamps).
public struct LinePrefixer: Sendable {
    private var atLineStart = true

    public init() {}

    public mutating func apply(_ text: String, prefix: () -> String) -> String {
        var out = ""
        for scalar in text.unicodeScalars {
            if atLineStart {
                out += prefix()
                atLineStart = false
            }
            out.unicodeScalars.append(scalar)
            if scalar == "\n" { atLineStart = true }
        }
        return out
    }
}
