// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Alexey Pazyuk

import Foundation

/// Argument builders and output parsers for Espressif's `esptool`. Nothing here runs anything:
/// pass the arrays to `FlashRunner.run`.
///
/// `legacyCommandNames`: esptool v5 spells commands, options and reset modes with hyphens
/// (`write-flash`, `--flash-mode`, `default-reset`); v4 only understands underscores (`write_flash`,
/// `--flash_mode`, `default_reset`). Run the tool once with `["version"]`, feed the output to
/// `parseVersion` and pass `legacyCommandNames: major < 5`.
public enum ESPTool {
    public struct Segment: Hashable, Sendable {
        public var offset: UInt32
        public var file: URL
        public init(offset: UInt32, file: URL) {
            self.offset = offset
            self.file = file
        }
    }

    public static let defaultBaud = 460_800

    /// Writes `segments` to flash, keeping the image's own flash mode/frequency/size, then hard-resets into the firmware.
    /// - Parameter eraseAll: erase the whole chip first (wipes NVS/file systems), not just the written areas.
    public static func flashArguments(segments: [Segment], port: String, baud: Int = defaultBaud, chip: String = "auto",
                                      eraseAll: Bool = false, legacyCommandNames: Bool = false) -> [String] {
        connection(port, baud, chip, legacyCommandNames)
            + spell(["write-flash", "--flash-mode", "keep", "--flash-freq", "keep", "--flash-size", "keep"], legacyCommandNames)
            + (eraseAll ? ["--erase-all"] : [])  // same spelling in v4 and v5
            + segments.flatMap { [hex($0.offset), $0.file.path] }
    }

    /// Erases the entire flash chip.
    public static func eraseArguments(port: String, baud: Int = defaultBaud, chip: String = "auto",
                                      legacyCommandNames: Bool = false) -> [String] {
        connection(port, baud, chip, legacyCommandNames) + spell(["erase-flash"], legacyCommandNames)
    }

    /// Prints chip type, MAC and flash size; feed the output to `chipInfo(in:)`.
    public static func chipInfoArguments(port: String, baud: Int = defaultBaud, chip: String = "auto",
                                         legacyCommandNames: Bool = false) -> [String] {
        connection(port, baud, chip, legacyCommandNames) + spell(["flash-id"], legacyCommandNames)
    }

    /// Reads `size` bytes of flash starting at `offset` into `output` (firmware backup).
    public static func readFlashArguments(offset: UInt32, size: UInt32, output: URL, port: String, baud: Int = defaultBaud,
                                          chip: String = "auto", legacyCommandNames: Bool = false) -> [String] {
        connection(port, baud, chip, legacyCommandNames) + spell(["read-flash"], legacyCommandNames)
            + [hex(offset), hex(size), output.path]
    }

    /// Parses the output of `esptool version` ("esptool v5.6.0\n5.6.0", "esptool.py v4.8.1").
    public static func parseVersion(_ output: String) -> (major: Int, minor: Int)? {
        guard let match = output.firstMatch(of: /(\d+)\.(\d+)/), let major = Int(match.1), let minor = Int(match.2) else { return nil }
        return (major, minor)
    }

    /// Guesses the flash offset for a single `.bin` from its file name. This is a HEURISTIC — a wrong
    /// offset produces a board that does not boot, so the UI must show the value and let the user edit it.
    /// - `*.factory.bin`, `*merged*` → 0x0 (complete image)
    /// - `bootloader*.bin` → 0x1000 on ESP32/ESP32-S2, 0x2000 on ESP32-P4/C5, 0x0 on every other chip
    ///   (including `"auto"`: resolve the chip with `chipInfoArguments` first if you can)
    /// - `partitions*.bin` → 0x8000, `boot_app0.bin` → 0xe000, anything else (the application) → 0x10000
    public static func suggestedOffset(forFileNamed name: String, chip: String = "auto") -> UInt32 {
        let name = name.lowercased()
        if name.hasSuffix(".factory.bin") || name.contains("merged") { return 0x0 }
        if name.hasPrefix("bootloader") {
            switch chip.lowercased().replacingOccurrences(of: "-", with: "") {
            case "esp32", "esp32s2": return 0x1000
            case "esp32p4", "esp32c5": return 0x2000
            default: return 0x0
            }
        }
        if name.hasPrefix("partitions") { return 0x8000 }
        if name == "boot_app0.bin" { return 0xe000 }
        return 0x10000
    }

    /// Parses user-typed offsets: "0x10000" (hex) or "65536" (decimal). Nil when malformed or over 32 bits.
    public static func parseOffset(_ text: String) -> UInt32? {
        let text = text.trimmingCharacters(in: .whitespaces).lowercased()
        return text.hasPrefix("0x") ? UInt32(text.dropFirst(2), radix: 16) : UInt32(text)
    }

    public struct ChipInfo: Hashable, Sendable {
        public var chip: String?, mac: String?, flashSize: String?
        public init(chip: String? = nil, mac: String? = nil, flashSize: String? = nil) {
            self.chip = chip
            self.mac = mac
            self.flashSize = flashSize
        }
        /// e.g. "ESP32-S3 (QFN56) (revision v0.2) · MAC 34:85:18:aa:bb:cc · 16MB flash"
        public var summary: String {
            [chip, mac.map { "MAC \($0)" }, flashSize.map { "\($0) flash" }].compactMap { $0 }.joined(separator: " · ")
        }
    }

    /// Extracts chip type, MAC and flash size from `flash-id` output (v4 or v5); nil when none is present.
    public static func chipInfo(in output: String) -> ChipInfo? {
        let info = ChipInfo(
            chip: (output.firstMatch(of: /Chip type:[ \t]*(.+)/)?.1 ?? output.firstMatch(of: /Chip is (.+)/)?.1)
                .map { $0.trimmingCharacters(in: .whitespaces) },
            mac: output.firstMatch(of: /MAC:[ \t]*((?:[0-9A-Fa-f]{2}:){5,7}[0-9A-Fa-f]{2})/).map { String($0.1) },
            flashSize: output.firstMatch(of: /Detected flash size:[ \t]*(\S+)/).map { String($0.1) })
        return info == ChipInfo() ? nil : info
    }

    /// True when esptool output says it never reached the bootloader ("Failed to connect…",
    /// "No serial data received") — the case where the user must enter download mode by hand
    /// (hold BOOT, tap RESET), e.g. a crash-looping chip that ignores the automatic reset.
    public static func isConnectFailure(_ output: String) -> Bool {
        output.contains("Failed to connect") || output.contains("No serial data received")
    }

    /// Swaps the final hard reset for esptool's RTC-watchdog reset (esptool ≥ 5 spelling only; other
    /// argument lists pass through unchanged). Needed on built-in USB-Serial/JTAG ports: when download mode
    /// was entered with the BOOT button, a hard reset over USB re-enters download mode, a watchdog reset
    /// starts the firmware (verified on an ESP32-S3).
    public static func withWatchdogReset(_ arguments: [String]) -> [String] {
        guard let i = arguments.firstIndex(of: "--after"), i + 1 < arguments.count, arguments[i + 1] == "hard-reset" else { return arguments }
        var arguments = arguments
        arguments[i + 1] = "watchdog-reset"
        return arguments
    }

    private static func connection(_ port: String, _ baud: Int, _ chip: String, _ legacy: Bool) -> [String] {
        ["--chip", chip, "--port", port, "--baud", String(baud)]
            + spell(["--before", "default-reset", "--after", "hard-reset"], legacy)
    }

    /// v4 spelling: underscores inside words; the leading `--` of options stays.
    private static func spell(_ words: [String], _ legacy: Bool) -> [String] {
        guard legacy else { return words }
        return words.map { word in
            let dashes = word.prefix { $0 == "-" }
            return dashes + word.dropFirst(dashes.count).replacingOccurrences(of: "-", with: "_")
        }
    }

    private static func hex(_ value: UInt32) -> String { "0x" + String(value, radix: 16) }
}
