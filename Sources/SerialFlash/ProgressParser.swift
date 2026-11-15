// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Alexey Pazyuk

/// Finds progress in raw esptool/avrdude output. Feed every chunk as it arrives (chunks may end
/// mid-line; `\r` rewrites are handled).
///
/// The fraction is per phase, not per job: it restarts at 0 for each esptool segment and for each
/// avrdude phase (read signature, write, verify) — do not assume it only grows.
public struct ProgressParser: Sendable {
    private var pending = ""  // the unterminated last line

    public init() {}

    /// Returns the latest progress (0…1) visible after this chunk, nil when the chunk carries none.
    public mutating func feed(_ chunk: String) -> Double? {
        let lines = (pending + chunk).split(omittingEmptySubsequences: false) { $0 == "\r" || $0 == "\n" }
        pending = String(lines.last?.suffix(1024) ?? "")
        return lines.reversed().lazy.compactMap(Self.fraction).first
    }

    /// esptool v4 `Writing at 0x00010000... (42 %)`, esptool v5 `Writing at 0x00010000 ━━━╸  42.0% 1024/4096 bytes...`,
    /// avrdude `Writing | ####### | 100% 0.15s` — or, while avrdude is still drawing, the `#` count out of 50.
    private static func fraction(in line: Substring) -> Double? {
        if let match = line.matches(of: /(\d{1,3}(?:\.\d+)?) ?%/).last, let percent = Double(match.1) {
            return min(percent, 100) / 100
        }
        guard let bar = line.firstIndex(of: "|"), line[bar...].contains("#") else { return nil }
        return min(Double(line[bar...].count { $0 == "#" }), 50) / 50
    }
}
