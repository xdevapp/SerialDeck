// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Alexey Pazyuk

import Foundation

public enum HexError: Error, Equatable {
    case invalid(String)
}

public enum HexFormatter {
    /// `00000000  48 65 6C 6C 6F                                   |Hello|\n` per row.
    public static func dump(_ data: Data, offset: Int = 0, bytesPerRow: Int = 16) -> String {
        let bytes = [UInt8](data)
        let perRow = max(1, bytesPerRow)
        var out = ""
        for start in stride(from: 0, to: bytes.count, by: perRow) {
            let row = bytes[start..<min(start + perRow, bytes.count)]
            let hex = row.map { String(format: "%02X", $0) }.joined(separator: " ")
            let ascii = String(decoding: row.map { (0x20...0x7E).contains($0) ? $0 : UInt8(ascii: ".") }, as: UTF8.self)
            out += String(format: "%08X", offset + start) + "  "
                + hex.padding(toLength: perRow * 3 - 1, withPad: " ", startingAt: 0) + "  |" + ascii + "|\n"
        }
        return out
    }

    /// Accepts "DE AD", "dead", "0xDE,0xAD"; separators are whitespace, `,` and `;`.
    public static func parse(_ text: String) throws -> Data {
        var data = Data()
        for token in text.split(whereSeparator: { $0.isWhitespace || $0 == "," || $0 == ";" }) {
            let digits = token.hasPrefix("0x") || token.hasPrefix("0X") ? token.dropFirst(2) : token
            guard !digits.isEmpty, digits.count % 2 == 0, digits.allSatisfy({ $0.isASCII && $0.isHexDigit }) else {
                throw HexError.invalid(String(token))
            }
            var rest = digits
            while !rest.isEmpty {
                data.append(UInt8(rest.prefix(2), radix: 16)!)
                rest = rest.dropFirst(2)
            }
        }
        return data
    }
}

public enum LineEnding: String, CaseIterable, Codable, Sendable {
    case none, lf, cr, crlf

    public var data: Data {
        switch self {
        case .none: Data()
        case .lf: Data([0x0A])
        case .cr: Data([0x0D])
        case .crlf: Data([0x0D, 0x0A])
        }
    }
}

public enum EscapeDecoder {
    /// `\n \r \t \0 \\ \xNN` → bytes; unknown escapes and a trailing backslash stay literal; the rest is UTF-8.
    public static func decode(_ text: String) -> Data {
        let simple: [Unicode.Scalar: UInt8] = ["n": 0x0A, "r": 0x0D, "t": 0x09, "0": 0x00, "\\": 0x5C]
        let s = Array(text.unicodeScalars)
        var data = Data()
        var i = 0
        while i < s.count {
            if s[i] == "\\", i + 1 < s.count {
                if let byte = simple[s[i + 1]] {
                    data.append(byte)
                    i += 2
                    continue
                }
                if s[i + 1] == "x", i + 3 < s.count, s[i + 2].isASCII, s[i + 3].isASCII,
                   let byte = UInt8(String(s[i + 2]) + String(s[i + 3]), radix: 16) {
                    data.append(byte)
                    i += 4
                    continue
                }
            }
            data.append(contentsOf: Array(String(s[i]).utf8))
            i += 1
        }
        return data
    }
}
