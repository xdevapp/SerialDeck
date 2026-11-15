// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Alexey Pazyuk

import Foundation
import Testing
import SerialFlash

/// A throwaway home directory; paths are relative to it.
private struct Sandbox {
    let home = URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath().appendingPathComponent("SerialFlashTests-\(UUID().uuidString)")
    var locator: ToolLocator { ToolLocator(home: home, searchPath: [path("bin")]) }

    func path(_ relative: String) -> String { home.appendingPathComponent(relative).path }

    func file(_ relative: String, _ contents: String = "", executable: Bool = true) throws {
        let url = home.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try contents.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: executable ? 0o755 : 0o644], ofItemAtPath: url.path)
    }

    func symlink(_ relative: String, to target: String) throws {
        let url = home.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: url.path, withDestinationPath: target)
    }

    func remove() { try? FileManager.default.removeItem(at: home) }
}

@Suite struct ToolLocatorTests {
    @Test func nothingInstalled() {
        let box = Sandbox()
        #expect(box.locator.esptool() == nil)
        #expect(box.locator.avrdude() == nil)
        #expect(box.locator.addr2line(architecture: .xtensa) == nil)
    }

    @Test func esptoolSearchOrder() throws {
        let box = Sandbox()
        defer { box.remove() }
        let arduino = "Library/Arduino15/packages/esp32/tools/esptool_py"
        // PlatformIO fallback: esptool.py run through the penv python.
        try box.file(".platformio/penv/bin/python")
        try box.file(".platformio/packages/tool-esptoolpy/esptool.py", executable: false)
        #expect(box.locator.esptool() == Tool(executable: URL(fileURLWithPath: box.path(".platformio/penv/bin/python")),
                                              leadingArguments: [box.path(".platformio/packages/tool-esptoolpy/esptool.py")]))
        try box.file(".platformio/penv/bin/esptool", "#!\(box.path(".platformio/penv/bin/python"))\n")
        #expect(box.locator.esptool()?.executable.path == box.path(".platformio/penv/bin/esptool"))
        // Arduino beats PlatformIO; the newest version directory wins numerically, not alphabetically.
        try box.file("\(arduino)/4.9.1/esptool")
        try box.file("\(arduino)/4.10.0/esptool")
        try box.file("\(arduino)/5.0.0/esptool", executable: false)
        #expect(box.locator.esptool()?.executable.path == box.path("\(arduino)/4.10.0/esptool"))
        // The search path beats Arduino, `esptool` beats `esptool.py`.
        try box.file("bin/esptool.py")
        #expect(box.locator.esptool()?.executable.path == box.path("bin/esptool.py"))
        try box.file("bin/esptool")
        #expect(box.locator.esptool() == Tool(executable: URL(fileURLWithPath: box.path("bin/esptool"))))
        // The override beats everything, unless it is not runnable.
        try box.file("custom/esptool")
        #expect(box.locator.esptool(override: box.path("custom/esptool"))?.executable.path == box.path("custom/esptool"))
        #expect(box.locator.esptool(override: box.path("missing"))?.executable.path == box.path("bin/esptool"))
        #expect(box.locator.esptool(override: box.path("custom"))?.executable.path == box.path("bin/esptool"))  // a directory
    }

    /// As found on a real machine: penv/bin/python is a symlink to an uninstalled Homebrew python.
    @Test func danglingInterpreterIsNotRunnable() throws {
        let box = Sandbox()
        defer { box.remove() }
        try box.symlink(".platformio/penv/bin/python", to: box.path("Cellar/python/bin/python3.14"))
        try box.file(".platformio/penv/bin/esptool", "#!\(box.path(".platformio/penv/bin/python"))\nimport sys\n")
        try box.file(".platformio/packages/tool-esptoolpy/esptool.py", executable: false)
        try box.symlink("bin/esptool", to: box.path("gone/esptool"))
        try box.file("bin/esptool.py", "#!/usr/bin/env python3\n")  // no python3 in the search path
        #expect(box.locator.esptool() == nil)
        // Once the link target exists, the same tree resolves.
        try box.file("Cellar/python/bin/python3.14")
        #expect(box.locator.esptool()?.executable.path == box.path(".platformio/penv/bin/esptool"))
        try box.file("bin/python3")
        #expect(box.locator.esptool()?.executable.path == box.path("bin/esptool.py"))
    }

    @Test func avrdudeSearchOrderAndConfig() throws {
        let box = Sandbox()
        defer { box.remove() }
        try box.file(".platformio/packages/tool-avrdude/avrdude")
        try box.file(".platformio/packages/tool-avrdude/avrdude.conf", executable: false)
        #expect(box.locator.avrdude() == Tool(executable: URL(fileURLWithPath: box.path(".platformio/packages/tool-avrdude/avrdude")),
                                              leadingArguments: ["-C", box.path(".platformio/packages/tool-avrdude/avrdude.conf")]))
        let arduino = "Library/Arduino15/packages/arduino/tools/avrdude"
        try box.file("\(arduino)/6.3.0-arduino17/bin/avrdude")
        try box.file("\(arduino)/8.0.0-arduino1/bin/avrdude")
        try box.file("\(arduino)/8.0.0-arduino1/etc/avrdude.conf", executable: false)
        #expect(box.locator.avrdude() == Tool(executable: URL(fileURLWithPath: box.path("\(arduino)/8.0.0-arduino1/bin/avrdude")),
                                              leadingArguments: ["-C", box.path("\(arduino)/8.0.0-arduino1/etc/avrdude.conf")]))
        try box.file("bin/avrdude")
        #expect(box.locator.avrdude() == Tool(executable: URL(fileURLWithPath: box.path("bin/avrdude"))))
        #expect(box.locator.avrdude(override: box.path("\(arduino)/6.3.0-arduino17/bin/avrdude"))?.leadingArguments == [])
    }

    @Test func addr2lineByArchitecture() throws {
        let box = Sandbox()
        defer { box.remove() }
        try box.file("Library/Arduino15/packages/esp32/tools/esp-x32/2405/bin/xtensa-esp32-elf-addr2line")
        #expect(box.locator.addr2line(architecture: .xtensa)?.executable.lastPathComponent == "xtensa-esp32-elf-addr2line")
        #expect(box.locator.addr2line(architecture: .riscv32) == nil)
        try box.file(".platformio/packages/toolchain-xtensa-esp32s3/bin/xtensa-esp32s3-elf-addr2line")
        try box.file(".platformio/packages/toolchain-xtensa-esp-elf/bin/xtensa-esp-elf-addr2line")
        try box.file(".platformio/packages/toolchain-xtensa-esp-elf/bin/xtensa-esp-elf-gcc")
        try box.file(".platformio/packages/toolchain-riscv32-esp/bin/riscv32-esp-elf-addr2line")
        #expect(box.locator.addr2line(architecture: .xtensa)?.executable.path
            == box.path(".platformio/packages/toolchain-xtensa-esp-elf/bin/xtensa-esp-elf-addr2line"))
        #expect(box.locator.addr2line(architecture: .riscv32)?.executable.lastPathComponent == "riscv32-esp-elf-addr2line")
    }

    @Test func defaultSearchPathAddsHomebrew() {
        #expect(ToolLocator.defaultSearchPath(environment: ["PATH": "/usr/bin:/bin"]) == ["/usr/bin", "/bin", "/opt/homebrew/bin", "/usr/local/bin"])
        #expect(ToolLocator.defaultSearchPath(environment: ["PATH": "/usr/local/bin:/bin"]) == ["/usr/local/bin", "/bin", "/opt/homebrew/bin"])
    }
}

@Suite struct ESPToolTests {
    let app = URL(fileURLWithPath: "/tmp/fw/firmware.bin")
    let boot = URL(fileURLWithPath: "/tmp/fw/bootloader.bin")

    @Test func flash() {
        #expect(ESPTool.flashArguments(segments: [.init(offset: 0x1000, file: boot), .init(offset: 0x10000, file: app)], port: "/dev/cu.x") == [
            "--chip", "auto", "--port", "/dev/cu.x", "--baud", "460800", "--before", "default-reset", "--after", "hard-reset",
            "write-flash", "--flash-mode", "keep", "--flash-freq", "keep", "--flash-size", "keep",
            "0x1000", "/tmp/fw/bootloader.bin", "0x10000", "/tmp/fw/firmware.bin",
        ])
    }

    @Test func flashLegacyWithEraseAll() {
        #expect(ESPTool.flashArguments(segments: [.init(offset: 0, file: app)], port: "/dev/cu.x", baud: 921_600, chip: "esp32s3",
                                       eraseAll: true, legacyCommandNames: true) == [
            "--chip", "esp32s3", "--port", "/dev/cu.x", "--baud", "921600", "--before", "default_reset", "--after", "hard_reset",
            "write_flash", "--flash_mode", "keep", "--flash_freq", "keep", "--flash_size", "keep", "--erase-all",
            "0x0", "/tmp/fw/firmware.bin",
        ])
    }

    @Test func eraseChipInfoAndRead() {
        let v5 = ["--chip", "auto", "--port", "P", "--baud", "460800", "--before", "default-reset", "--after", "hard-reset"]
        let v4 = ["--chip", "auto", "--port", "P", "--baud", "460800", "--before", "default_reset", "--after", "hard_reset"]
        #expect(ESPTool.eraseArguments(port: "P") == v5 + ["erase-flash"])
        #expect(ESPTool.eraseArguments(port: "P", legacyCommandNames: true) == v4 + ["erase_flash"])
        #expect(ESPTool.chipInfoArguments(port: "P") == v5 + ["flash-id"])
        #expect(ESPTool.chipInfoArguments(port: "P", legacyCommandNames: true) == v4 + ["flash_id"])
        let out = URL(fileURLWithPath: "/tmp/backup.bin")
        #expect(ESPTool.readFlashArguments(offset: 0, size: 0x400000, output: out, port: "P") == v5 + ["read-flash", "0x0", "0x400000", "/tmp/backup.bin"])
        #expect(ESPTool.readFlashArguments(offset: 0x8000, size: 0x1000, output: out, port: "P", legacyCommandNames: true)
            == v4 + ["read_flash", "0x8000", "0x1000", "/tmp/backup.bin"])
    }

    @Test(arguments: [
        ("esptool v5.6.0\n5.6.0\n", 5, 6), ("esptool.py v4.8.1\n4.8.1\n", 4, 8), ("esptool.py v3.0-dev", 3, 0),
    ])
    func version(output: String, major: Int, minor: Int) {
        let parsed = ESPTool.parseVersion(output)
        #expect(parsed?.major == major)
        #expect(parsed?.minor == minor)
    }

    @Test func versionGarbage() {
        #expect(ESPTool.parseVersion("command not found") == nil)
    }

    @Test(arguments: [
        ("firmware.factory.bin", "esp32", 0x0), ("project-merged.bin", "esp32", 0x0), ("Merged-Flash.bin", "auto", 0x0),
        ("bootloader.bin", "esp32", 0x1000), ("bootloader_dio_40m.bin", "ESP32-S2", 0x1000),
        ("bootloader.bin", "esp32s3", 0x0), ("bootloader.bin", "esp32c3", 0x0), ("bootloader.bin", "auto", 0x0),
        ("bootloader.bin", "esp32p4", 0x2000),
        ("partitions.bin", "esp32", 0x8000), ("partitions_singleapp.bin", "auto", 0x8000),
        ("boot_app0.bin", "esp32", 0xe000), ("firmware.bin", "esp32", 0x10000), ("Blink.ino.bin", "auto", 0x10000),
    ] as [(String, String, UInt32)])
    func suggestedOffset(name: String, chip: String, expected: UInt32) {
        #expect(ESPTool.suggestedOffset(forFileNamed: name, chip: chip) == expected)
    }

    @Test func parseOffset() {
        #expect(ESPTool.parseOffset("0x10000") == 0x10000)
        #expect(ESPTool.parseOffset(" 0X1000 ") == 0x1000)
        #expect(ESPTool.parseOffset("65536") == 65536)
        #expect(ESPTool.parseOffset("0") == 0)
        for bad in ["", "0x", "abc", "10000h", "-1", "0x100000000", "1 000"] { #expect(ESPTool.parseOffset(bad) == nil) }
    }

    @Test func chipInfoV5() {
        let output = """
            esptool v5.6.0
            Connected to ESP32-S3 on /dev/cu.usbmodem101:
            Chip type:          ESP32-S3 (QFN56) (revision v0.2)
            Features:           Wi-Fi, BT 5 (LE), Dual Core + LP Core, 240MHz, Embedded PSRAM 8MB (AP_3v3)
            Crystal frequency:  40MHz
            MAC:                34:85:18:aa:bb:cc

            Flash Memory Information:
            =========================
            Manufacturer: c8
            Device: 4018
            Detected flash size: 16MB
            """
        let info = ESPTool.chipInfo(in: output)
        #expect(info == ESPTool.ChipInfo(chip: "ESP32-S3 (QFN56) (revision v0.2)", mac: "34:85:18:aa:bb:cc", flashSize: "16MB"))
        #expect(info?.summary == "ESP32-S3 (QFN56) (revision v0.2) · MAC 34:85:18:aa:bb:cc · 16MB flash")
    }

    @Test func chipInfoV4AndAbsent() {
        let output = "Detecting chip type... ESP32\r\nChip is ESP32-D0WD-V3 (revision v3.1)\r\nCrystal is 40MHz\r\nMAC: 24:0a:c4:00:11:22\r\nManufacturer: 20\r\n"
        #expect(ESPTool.chipInfo(in: output) == ESPTool.ChipInfo(chip: "ESP32-D0WD-V3 (revision v3.1)", mac: "24:0a:c4:00:11:22", flashSize: nil))
        #expect(ESPTool.chipInfo(in: "A fatal error occurred: Failed to connect to ESP32: No serial data received.") == nil)
    }
}

@Test func espConnectFailureIsRecognised() {
    #expect(ESPTool.isConnectFailure("A fatal error occurred: Failed to connect to ESP32-S3: No serial data received."))
    #expect(ESPTool.isConnectFailure("Connecting......\nNo serial data received."))
    #expect(!ESPTool.isConnectFailure("A fatal error occurred: MD5 of file does not match data in flash!"))
}

@Suite struct AVRDudeTests {
    @Test func boardTable() {
        let boards = Dictionary(uniqueKeysWithValues: AVRBoard.all.map { ($0.name, $0) })
        #expect(boards.count == 7)
        #expect(boards["Arduino Uno"] == AVRBoard(name: "Arduino Uno", mcu: "atmega328p", programmer: "arduino", baud: 115_200))
        #expect(boards["Arduino Nano (old bootloader)"]?.baud == 57_600)
        #expect(boards["Arduino Mega 2560"]?.programmer == "wiring")
        #expect(AVRBoard.all.filter(\.needs1200bpsTouch).map(\.name) == ["Arduino Leonardo", "Arduino Micro"])
        #expect(boards["Arduino Leonardo"]?.programmer == "avr109")
    }

    @Test func signatureProbe() {
        #expect(AVRBoard.probeCandidates.map(\.baud) == [115_200, 57_600])
        #expect(AVRBoard.probeCandidates.allSatisfy { $0.mcu == "atmega328p" && $0.programmer == "arduino" })
        #expect(AVRDude.signatureArguments(board: AVRBoard.probeCandidates[1], port: "/dev/cu.usbserial-1")
            == ["-p", "atmega328p", "-c", "arduino", "-P", "/dev/cu.usbserial-1", "-b", "57600", "-n"])
    }

    @Test(arguments: [
        (0x303A, 0x1001, "esp"), (0x303A, 0x0002, "esp"),
        (0x2341, 0x0043, "Arduino Uno"), (0x2341, 0x0001, "Arduino Uno"), (0x2A03, 0x0243, "Arduino Uno"),
        (0x2341, 0x0042, "Arduino Mega 2560"), (0x2341, 0x0010, "Arduino Mega 2560"), (0x2341, 0x0242, "Arduino Mega 2560"),
        (0x2341, 0x8036, "Arduino Leonardo"), (0x2A03, 0x0036, "Arduino Leonardo"),
        (0x2341, 0x8037, "Arduino Micro"), (0x2341, 0x0037, "Arduino Micro"),
        (0x2341, 0x0058, "ambiguous"),   // Nano Every: not an `arduino`-protocol board
        (0x1A86, 0x7523, "ambiguous"), (0x10C4, 0xEA60, "ambiguous"), (0x0403, 0x6001, "ambiguous"), (0x067B, 0x2303, "ambiguous"),
    ])
    func targetByUSBID(vendorID: Int, productID: Int, expected: String) {
        let name = switch FlashTarget.byUSBID(vendorID: vendorID, productID: productID) {
        case .esp: "esp"
        case .avr(let board): board.name
        case nil: "ambiguous"
        }
        #expect(name == expected)
        #expect(FlashTarget.byUSBID(vendorID: nil, productID: nil) == nil)
    }

    @Test func flashArguments() {
        let hex = URL(fileURLWithPath: "/tmp/Blink.ino.hex")
        #expect(AVRDude.flashArguments(board: AVRBoard.all[0], port: "/dev/cu.usbmodem1", hex: hex)
            == ["-p", "atmega328p", "-c", "arduino", "-P", "/dev/cu.usbmodem1", "-b", "115200", "-D", "-U", "flash:w:/tmp/Blink.ino.hex:i"])
        #expect(AVRDude.flashArguments(board: AVRBoard.all[3], port: "P", hex: hex, config: URL(fileURLWithPath: "/etc/avrdude.conf"))
            == ["-C", "/etc/avrdude.conf", "-p", "atmega2560", "-c", "wiring", "-P", "P", "-b", "115200", "-D", "-U", "flash:w:/tmp/Blink.ino.hex:i"])
    }
}

@Suite struct ProgressParserTests {
    private func feedAll(_ chunks: [String]) -> [Double?] {
        var parser = ProgressParser()
        return chunks.map { parser.feed($0) }
    }

    /// Typed locals keep the comparison cheap for the type checker (Swift 6.2 timed out on the inline form).
    private func expectProgress(_ chunks: [String], _ expected: [Double?], sourceLocation: SourceLocation = #_sourceLocation) {
        let actual: [Double?] = feedAll(chunks)
        #expect(actual == expected, sourceLocation: sourceLocation)
    }

    @Test func esptoolV4CarriageReturnUpdates() {
        expectProgress([
            "Compressed 262144 bytes to 140000...\n",
            "Writing at 0x00010000... (11 %)",
            "\rWriting at 0x00014000... (22 %)\rWriting at 0x00018000... (33 %)",
            "\rWriting at 0x0004c000... (100 %)\nWrote 262144 bytes (140000 compressed) at 0x00010000 in 3.2 seconds (effective 655.4 kbit/s)...\n",
            "Hash of data verified.\n",
        ], [nil, 0.11, 0.33, 1.0, nil])
    }

    @Test func chunkSplitMidLine() {
        // Splits inside the number, before the percent sign and inside the address.
        expectProgress(["Writing at 0x0001", "4000... (4", "2 %", ")\rWriting at 0x00018000... (5", "7 %)\r"], [nil, nil, 0.42, 0.42, 0.57])
    }

    /// Captured from esptool v5.6.0's own progress_bar() with stdout piped.
    @Test func esptoolV5() {
        expectProgress([
            "Connected to ESP32-S3 on /dev/x:\n",
            "Writing at 0x00010000                                  0.0% 0/262144 bytes... \n",
            "Writing at 0x0001c350 ━━━━━╸                          19.1% 50000/262144 bytes... \nWriting at 0x0002e240 ━━━━━━━━━━━━━━",
            "                 47.1% 123456/262144 bytes... \n",
            "Writing at 0x00050000 ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━ 100.0% 262144/262144 bytes... \n",
            "Wrote 262144 bytes (140000 compressed) at 0x00010000 in 3.2 seconds (655.4 kbit/s).\n",
        ], [nil, 0.0, 19.1 / 100, 47.1 / 100, 1.0, nil])
    }

    @Test func avrdudeBar() {
        expectProgress([
            "avrdude: writing 924 bytes flash ...\n\nWriting | ",
            "#####", "####################",
            "######################### | 100% 0.15s\n\n",
            "avrdude: 924 bytes of flash written\n",
            "Reading | ##########",
        ], [nil, 0.1, 0.5, 1.0, nil, 0.2])
    }

    @Test func avrdudeTerminalStylePercent() {
        expectProgress(["\rWriting | ################                                   | 32% 0.05s", "\rWriting | ######", "########### | 33"], [0.32, 0.12, 0.34])
    }

    @Test func ordinaryOutputHasNoProgress() {
        expectProgress(["Serial port /dev/cu.x\n", "Connecting....\n", "Stub flasher running.\n", "a | b\n", "# comment\n"], [nil, nil, nil, nil, nil])
    }
}

@Suite struct BacktraceParserTests {
    @Test func xtensa() {
        #expect(BacktraceParser.addresses(in: "Backtrace: 0x400d1234:0x3ffb1f20 0x400d5678:0x3ffb1f40 0x40085e1d:0x3ffb1f60")
            == ["0x400d1234", "0x400d5678", "0x40085e1d"])
        #expect(BacktraceParser.addresses(in: "Backtrace:0x400D1234:0x3FFB1F20 |<-CORRUPTED") == ["0x400D1234"])
    }

    @Test func riscv() {
        #expect(BacktraceParser.addresses(in: "MEPC    : 0x4200abcd  RA      : 0x4200ef01  SP      : 0x3fc9a1b0  GP      : 0x3fc8f400")
            == ["0x4200abcd", "0x4200ef01"])
    }

    @Test(arguments: [
        "I (123) wifi: connected 0x400d1234", "Backtrace: CORRUPTED", "", "temp:21.5,hum:40",
        "S0/FP   : 0x00000000  S1      : 0x3fc9a2c4  A0      : 0x00000001  A1      : 0x3fc9a1f8",
        "MSTATUS : 0x00001881  MTVEC   : 0x40380001  MCAUSE  : 0x00000007  MTVAL   : 0x00000000",
        "Guru Meditation Error: Core  0 panic'ed (LoadProhibited). Exception was unhandled.",
    ])
    func ordinaryLines(line: String) {
        #expect(BacktraceParser.addresses(in: line) == nil)
    }

    @Test func addr2line() {
        #expect(BacktraceParser.addr2lineArguments(elf: URL(fileURLWithPath: "/tmp/firmware.elf"), addresses: ["0x400d1234", "0x400d5678"])
            == ["-pfiaC", "-e", "/tmp/firmware.elf", "0x400d1234", "0x400d5678"])
        let output = "0x400d1234: app_main at /src/main.cpp:12\n (inlined by) loop() at /src/main.cpp:40\n0x40000000: ?? ??:0\n0x400d5678: loopTask(void*) at /core/main.cpp:74\n"
        #expect(BacktraceParser.cleanOutput(output)
            == "0x400d1234: app_main at /src/main.cpp:12\n (inlined by) loop() at /src/main.cpp:40\n0x400d5678: loopTask(void*) at /core/main.cpp:74")
    }
}

@Suite struct FlashRunnerTests {
    private final class Output: @unchecked Sendable {
        private let lock = NSLock()
        private var storage = ""
        var text: String { lock.withLock { storage } }
        func append(_ chunk: String) { lock.withLock { storage += chunk } }
    }

    private let sh = Tool(executable: URL(fileURLWithPath: "/bin/sh"), leadingArguments: ["-c"])

    @Test func streamsMergedOutputAndExitCode() async throws {
        let output = Output()
        let status = try await FlashRunner.run(sh, arguments: ["echo out; echo err >&2; printf '%s %s' \"$PYTHONUNBUFFERED\" \"$PATH\"; exit 3"],
                                               environment: ["PATH": "/usr/bin:/bin"]) { output.append($0) }
        #expect(status == 3)
        #expect(output.text == "out\nerr\n1 /usr/bin:/bin:/opt/homebrew/bin:/usr/local/bin")
    }

    @Test func outputArrivesWhileRunning() async throws {
        let output = Output()
        let start = ContinuousClock.now
        let firstChunkAfter = Output()
        let status = try await FlashRunner.run(sh, arguments: ["echo first; sleep 1; printf '━━╸ 50.0%%'"]) {
            if output.text.isEmpty { firstChunkAfter.append("\((ContinuousClock.now - start) < .milliseconds(800))") }
            output.append($0)
        }
        #expect(status == 0)
        #expect(firstChunkAfter.text == "true")
        #expect(output.text == "first\n━━╸ 50.0%")
    }

    @Test func cancelTerminates() async throws {
        let output = Output()
        let start = ContinuousClock.now
        let task = Task { [sh] in try await FlashRunner.run(sh, arguments: ["echo started; exec sleep 30"]) { output.append($0) } }
        while output.text.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        task.cancel()
        #expect(try await task.value == SIGTERM)
        #expect(ContinuousClock.now - start < .seconds(10))
    }

    /// An executable file the kernel refuses (like an x86_64-only binary without Rosetta) must throw, not crash.
    @Test func unrunnableExecutableThrows() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("serialflash-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: file) }
        try Data("\u{7F}ELF not a Mach-O binary".utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        for _ in 0..<20 {  // the old failure was a race, so try a few times
            await #expect(throws: (any Error).self) {
                _ = try await FlashRunner.run(Tool(executable: file), arguments: []) { _ in }
            }
        }
    }

    @Test func missingExecutableThrows() async {
        await #expect(throws: (any Error).self) {
            _ = try await FlashRunner.run(Tool(executable: URL(fileURLWithPath: "/nonexistent/esptool")), arguments: []) { _ in }
        }
    }
}

@Test func watchdogResetReplacesOnlyTheV5HardReset() {
    let v5 = ESPTool.chipInfoArguments(port: "/dev/x")
    #expect(ESPTool.withWatchdogReset(v5).contains("watchdog-reset"))
    #expect(!ESPTool.withWatchdogReset(v5).contains("hard-reset"))
    let v4 = ESPTool.chipInfoArguments(port: "/dev/x", legacyCommandNames: true)
    #expect(ESPTool.withWatchdogReset(v4) == v4)
    #expect(ESPTool.withWatchdogReset(["-p", "atmega328p"]) == ["-p", "atmega328p"])
}
