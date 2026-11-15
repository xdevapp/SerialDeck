// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Alexey Pazyuk

import Foundation

/// Finds code addresses in ESP32 crash output and prepares the `addr2line` call that names them.
/// Typical use: `addresses(in:)` on each monitor line → `FlashRunner.run(locator.addr2line(...),
/// arguments: addr2lineArguments(...))` → `cleanOutput`. ESP8266 `>>>stack>>>` dumps are not handled.
public enum BacktraceParser {
    /// Program-counter addresses in a crash line, nil for any other line.
    /// - Xtensa (ESP-IDF): `Backtrace: 0x400d1234:0x3ffb1f20 0x400d5678:0x3ffb1f40` → the PC before each colon.
    /// - RISC-V register dump: `MEPC    : 0x4200abcd  RA      : 0x4200ef01  SP …` → MEPC and RA.
    public static func addresses(in line: String) -> [String]? {
        var found: [String] = []
        if line.contains("Backtrace:") {
            found = line.matches(of: /(0x[0-9a-fA-F]{8}):0x[0-9a-fA-F]{8}/).map { String($0.1) }
        } else {
            found = line.matches(of: /\b(?:MEPC|RA)\s*:\s*(0x[0-9a-fA-F]{8})/).map { String($0.1) }
        }
        return found.isEmpty ? nil : found
    }

    /// `addr2line -pfiaC -e <elf> <addresses…>`: one line per address with function, file:line and inlined frames.
    public static func addr2lineArguments(elf: URL, addresses: [String]) -> [String] {
        ["-pfiaC", "-e", elf.path] + addresses
    }

    /// Drops the frames addr2line could not resolve (`0x40000000: ?? ??:0`, typically ROM code).
    public static func cleanOutput(_ output: String) -> String {
        output.split(whereSeparator: \.isNewline).filter { !$0.contains("?? ??:0") }.joined(separator: "\n")
    }
}
