// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Alexey Pazyuk

import Foundation
import Testing
import SerialFlash
import SerialIO
@testable import SerialDesk

/// Flashing and crash decoding with fake tools: /bin/sh scripts in a temporary "home" that the
/// session's ToolLocator is pointed at. Nothing real is ever flashed.
@MainActor @Suite(.serialized)
struct FlashingTests {
    let defaults = UserDefaults(suiteName: "SerialDeskTests-\(UUID().uuidString)")!
    let home = FileManager.default.temporaryDirectory.appending(path: "serialdesk-tools-\(UUID().uuidString)")
    let pty: PTY
    let session: Session

    init() throws {
        pty = try PTY()
        session = Session(defaults: defaults)
        session.selectedPath = pty.path
        session.tools = ToolLocator(home: home, searchPath: [home.appending(path: "bin").path])
        // Fake esptool: answers `version`, echoes its arguments, draws progress, then exits with the
        // status in "<script>.status"; while "<script>.hang" exists it stops at 50 % until killed.
        try install("bin/esptool", """
            #!/bin/sh
            if [ "$1" = version ]; then echo "esptool v5.6.0"; exit 0; fi
            echo "ARGS $*"
            if [ -f "$0.noconnect" ]; then
              echo "A fatal error occurred: Failed to connect to ESP32-S3: No serial data received."
              exit 2
            fi
            echo "Chip type:          ESP32-S3 (QFN56)"
            echo "Detected flash size: 8MB"
            printf 'Writing at 0x00010000  50.0%%\\r'
            while [ -f "$0.hang" ]; do sleep 0.05; done
            printf 'Writing at 0x00010000 100.0%%\\n'
            echo "Hard resetting via RTS pin..."
            exit $(cat "$0.status" 2>/dev/null || echo 0)
            """)
    }

    private func install(_ relative: String, _ script: String) throws {
        let url = home.appending(path: relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(script.utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    }

    private func cleanUp() { try? FileManager.default.removeItem(at: home) }

    private var write: FlashJob {
        .espWrite(segments: [.init(offset: 0x10000, file: URL(fileURLWithPath: "/tmp/app.bin"))], baud: 460_800, eraseAll: false)
    }

    @Test func flashDisconnectsStreamsOutputAndReconnects() async throws {
        defer { cleanUp() }
        try install("bin/esptool.hang", "")
        session.connect()
        session.startFlash(write)
        // While the tool runs the session must have let go of the port, and progress is live.
        #expect(await waitUntil { session.flash.progress == 0.5 })
        #expect(session.flash.status == .running)
        #expect(session.state == .disconnected)
        #expect(session.flash.phase.contains("50.0%"))
        try FileManager.default.removeItem(at: home.appending(path: "bin/esptool.hang"))

        #expect(await waitUntil { session.flash.status == .succeeded })
        #expect(session.flash.progress == 1)
        #expect(session.state == .connected)   // reconnected because it was connected before
        let text = session.displayText
        #expect(text.contains("ARGS --chip auto --port \(pty.path) --baud 460800 --before default-reset --after hard-reset write-flash"))
        #expect(text.contains("0x10000 /tmp/app.bin"))
        #expect(text.contains("Writing at 0x00010000 100.0%\n"))   // progress rewrites collapsed to the final line
        #expect(!text.contains("50.0%"))
        #expect(text.contains("Hard resetting via RTS pin...\n"))
        pty.send("device is back\n")                               // and device output continues below
        #expect(await waitUntil { session.displayText.hasSuffix("device is back\n") })
        #expect(await waitUntil { session.rxCount == 15 })         // tool output is not counted as received data
    }

    @Test func staysDisconnectedIfItWasDisconnected() async {
        defer { cleanUp() }
        session.startFlash(write)
        #expect(await waitUntil { session.flash.status == .succeeded })
        #expect(session.state == .disconnected)
    }

    @Test func nonZeroExitIsAFailure() async throws {
        defer { cleanUp() }
        try install("bin/esptool.status", "2")
        session.startFlash(write)
        #expect(await waitUntil { session.flash.status != .running })
        guard case .failed(let message) = session.flash.status else { Issue.record("expected failure"); return }
        #expect(message.contains("2"))
    }

    @Test func cancelStopsTheToolAndReconnects() async throws {
        defer { cleanUp() }
        try install("bin/esptool.hang", "")
        session.connect()
        session.startFlash(write)
        #expect(await waitUntil { session.flash.progress == 0.5 })
        session.cancelFlash()
        #expect(await waitUntil { session.flash.status != .running })
        guard case .failed = session.flash.status else { Issue.record("expected failure"); return }
        #expect(session.state == .connected)
    }

    @Test func launchFailureIsReportedWithAHint() async throws {
        defer { cleanUp() }
        // Executable but not something the kernel can run (like an x86_64-only binary without Rosetta).
        try install("bin/avrdude", "\u{7F}ELF this is not a Mach-O binary")
        session.connect()
        session.startFlash(.avrWrite(hex: URL(fileURLWithPath: "/tmp/blink.hex"), board: AVRBoard.all[0]))
        #expect(await waitUntil { session.flash.status != .running })
        guard case .failed(let message) = session.flash.status else { Issue.record("expected failure"); return }
        #expect(message.contains("brew install avrdude"))
        #expect(message.contains(home.appending(path: "bin/avrdude").path))
        #expect(session.state == .connected)
    }

    @Test func neverStartsWithoutAPortOrATool() async throws {
        defer { cleanUp() }
        session.selectedPath = nil
        session.startFlash(write)
        guard case .failed = session.flash.status else { Issue.record("expected failure without a port"); return }
        #expect(session.displayText.isEmpty)   // the tool was not run

        session.selectedPath = pty.path
        session.startFlash(.avrWrite(hex: URL(fileURLWithPath: "/tmp/blink.hex"), board: AVRBoard.all[0]))   // no avrdude installed
        #expect(await waitUntil { session.flash.status != .running })
        guard case .failed(let message) = session.flash.status else { Issue.record("expected failure without a tool"); return }
        #expect(message.contains("brew install avrdude"))
    }

    @Test func chipInfoAndBackupUseTheDetectedFlashSize() async {
        defer { cleanUp() }
        session.startFlash(.espBackup(baud: 115_200, output: URL(fileURLWithPath: "/tmp/backup.bin")))
        #expect(await waitUntil { session.flash.status == .succeeded })
        #expect(session.flash.chipInfo == "ESP32-S3 (QFN56) · 8MB flash")
        #expect(session.displayText.contains("flash-id"))
        #expect(session.displayText.contains("read-flash 0x0 0x800000 /tmp/backup.bin"))
        #expect(Session.flashBytes("16MB") == 16 << 20)
        #expect(Session.flashBytes("512KB") == 512 << 10)
        #expect(Session.flashBytes("unknown") == nil)
    }

    @Test func usbIDChoosesTheToolWhenItIsUnambiguous() {
        defer { cleanUp() }
        func target(_ vid: Int?, _ pid: Int?) -> FlashTarget? {
            session.portsChanged([PortInfo(path: pty.path, name: "x", vendorID: vid, productID: pid)])
            return session.flashTargetByUSBID
        }
        #expect(target(0x303A, 0x1001) == .esp)
        #expect(target(0x2341, 0x0043) == .avr(AVRBoard.all[0]))
        #expect(target(0x1A86, 0x7523) == nil)   // CH340: could be anything, needs Detect
        #expect(target(nil, nil) == nil)
        #expect(FlashSettings().auto == true)    // Auto is the default for a port without saved settings
        // Settings saved before Auto existed stay a manual choice.
        let old = try? JSONDecoder().decode(FlashSettings.self, from: Data(#"{"avr":true,"segments":[],"baud":460800,"eraseAll":false,"hexPath":"","board":"Arduino Uno"}"#.utf8))
        #expect(old?.auto == nil && old?.avr == true)
    }

    @Test func detectFindsAnESPByChipInfo() async {
        defer { cleanUp() }
        session.connect()
        session.startFlash(.detect(baud: 115_200))
        #expect(await waitUntil { session.flash.status == .succeeded })
        #expect(session.flash.detected == .esp)
        #expect(session.flash.detection == .probed("ESP32-S3 (QFN56) · 8MB flash"))
        #expect(session.state == .connected)
    }

    @Test func detectFallsBackToAVRSignatureProbes() async throws {
        defer { cleanUp() }
        try install("bin/esptool.noconnect", "")
        // Fake avrdude: a bootloader answers only at 57600 baud (old Nano bootloader).
        try install("bin/avrdude", """
            #!/bin/sh
            echo "AVRDUDE $*"
            case "$*" in *"-b 57600 -n") echo "Device signature = 0x1e950f"; exit 0;; esac
            echo "stk500_getsync(): not in sync"; exit 1
            """)
        session.startFlash(.detect(baud: 115_200))
        #expect(await waitUntil { session.flash.status == .succeeded })
        let nano = try #require(AVRBoard.all.first { $0.name == "Arduino Nano (old bootloader)" })
        #expect(session.flash.detected == .avr(nano))
        #expect(session.flash.detection == .probed(nano.name))
        #expect(session.displayText.contains("AVRDUDE -p atmega328p -c arduino -P \(pty.path) -b 115200 -n"))
        #expect(session.flash.hint == nil)   // esptool not connecting is expected while probing
    }

    @Test func detectReportsWhenNothingAnswers() async throws {
        defer { cleanUp() }
        try install("bin/esptool.noconnect", "")
        try install("bin/avrdude", "#!/bin/sh\nexit 1\n")
        session.startFlash(.detect(baud: 115_200))
        #expect(await waitUntil { session.flash.status != .running })
        guard case .failed = session.flash.status else { Issue.record("expected failure"); return }
        #expect(session.flash.detected == nil)
        #expect(session.flash.detection == .none)
    }

    @Test func connectFailureGetsTheManualBootHint() async throws {
        defer { cleanUp() }
        try install("bin/esptool.noconnect", "")
        session.startFlash(write)
        #expect(await waitUntil { session.flash.status != .running })
        guard case .failed = session.flash.status else { Issue.record("expected failure"); return }
        #expect(session.flash.hint?.contains("BOOT") == true)

        try FileManager.default.removeItem(at: home.appending(path: "bin/esptool.noconnect"))
        try install("bin/esptool.status", "2")
        session.startFlash(write)             // an ordinary failure has no such hint
        #expect(await waitUntil { session.flash.status != .running })
        #expect(session.flash.hint == nil)
    }

    @Test func flashSettingsAndELFAreRememberedPerPort() {
        defer { cleanUp() }
        var settings = FlashSettings()
        settings.segments = [.init(path: "/tmp/app.bin", offset: "0x10000")]
        settings.baud = 921_600
        session.saveFlashSettings(settings)
        session.setCrashELF(URL(fileURLWithPath: "/tmp/firmware.elf"))
        session.selectedPath = "/dev/cu.other"
        #expect(session.flashSettings() == FlashSettings())
        #expect(session.crashELF == nil)

        let other = Session(defaults: defaults)
        other.selectedPath = pty.path
        #expect(other.flashSettings() == settings)
        #expect(other.crashELF?.path == "/tmp/firmware.elf")
    }

    @Test func decodesBacktracesWithAddr2line() async throws {
        defer { cleanUp() }
        // Xtensa knows nothing (as for a RISC-V ELF), so the decoder must fall back to riscv32.
        try install(".platformio/packages/toolchain-xtensa-esp-elf/bin/xtensa-esp-elf-addr2line", """
            #!/bin/sh
            echo "0x400d1234: ?? ??:0"
            """)
        try install(".platformio/packages/toolchain-riscv32-esp/bin/riscv32-esp-elf-addr2line", """
            #!/bin/sh
            echo "ARGS $*"
            echo "0x400d1234: app_main at /src/main.c:42"
            echo "0x400d5678: ?? ??:0"
            """)
        session.connect()
        pty.send("Backtrace: 0x400d1234:0x3ffb1f20 0x400d5678:0x3ffb1f40\n")
        #expect(await waitUntil { session.rxCount > 0 })
        try await Task.sleep(for: .milliseconds(200))
        #expect(!session.displayText.contains("app_main"))   // no ELF chosen: nothing is decoded

        session.setCrashELF(URL(fileURLWithPath: "/tmp/firmware.elf"))
        pty.send("Backtrace: 0x400d1234:0x3ffb1f20 0x400d5678:0x3ffb1f40\nRebooting...\n")
        #expect(await waitUntil { session.displayText.contains("  0x400d1234: app_main at /src/main.c:42\n") })
        #expect(session.displayText.contains("ARGS -pfiaC -e /tmp/firmware.elf 0x400d1234 0x400d5678"))
        #expect(!session.displayText.contains("?? ??:0"))
        #expect(session.errorText == nil)
    }

    @Test func missingAddr2lineIsReportedOnce() async {
        defer { cleanUp() }
        session.connect()
        session.setCrashELF(URL(fileURLWithPath: "/tmp/firmware.elf"))
        pty.send("Backtrace: 0x400d1234:0x3ffb1f20\n")
        #expect(await waitUntil { session.errorText?.contains("addr2line") == true })
        session.errorText = nil
        pty.send("Backtrace: 0x400d1234:0x3ffb1f20\n")
        #expect(await waitUntil { session.displayText.split(separator: "\n").count == 2 })
        #expect(session.errorText == nil)   // not again on every crash line
    }
}
