// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Alexey Pazyuk

import Foundation

/// A runnable command-line tool: run `executable` with `leadingArguments + yourArguments`.
/// `leadingArguments` covers `python /path/esptool.py` and avrdude's `-C /path/avrdude.conf`.
public struct Tool: Hashable, Sendable {
    public var executable: URL
    public var leadingArguments: [String]

    public init(executable: URL, leadingArguments: [String] = []) {
        self.executable = executable
        self.leadingArguments = leadingArguments
    }
}

/// Finds installed copies of esptool, avrdude and addr2line (Homebrew/pip, Arduino IDE, PlatformIO).
/// A candidate only counts when it resolves (through symlinks) to an executable file and, for
/// scripts, its `#!` interpreter does too — a venv script whose python was uninstalled is skipped.
public struct ToolLocator: Sendable {
    public enum Architecture: Sendable { case xtensa, riscv32 }

    /// Home directory under which `Library/Arduino15` and `.platformio` are searched.
    public var home: URL
    /// Directories searched for bare tool names, in order.
    public var searchPath: [String]

    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                searchPath: [String] = ToolLocator.defaultSearchPath()) {
        self.home = home
        self.searchPath = searchPath
    }

    /// `$PATH` plus the Homebrew directories: apps launched from Finder get only `/usr/bin:/bin:/usr/sbin:/sbin`.
    public static func defaultSearchPath(environment: [String: String] = ProcessInfo.processInfo.environment) -> [String] {
        var dirs = (environment["PATH"] ?? "/usr/bin:/bin").split(separator: ":").map(String.init)
        for extra in ["/opt/homebrew/bin", "/usr/local/bin"] where !dirs.contains(extra) { dirs.append(extra) }
        return dirs
    }

    /// Search order: `override` (a path chosen by the user; ignored when not runnable) → `esptool` /
    /// `esptool.py` on the search path → Arduino IDE esp32/esp8266 packages (newest version) → PlatformIO.
    public func esptool(override: String? = nil) -> Tool? {
        if let override, isRunnable(override) { return Tool(executable: URL(fileURLWithPath: override)) }
        let arduino = ["esp32", "esp8266"].flatMap { core in
            ["esptool", "esptool.py"].flatMap { newestFirst("Library/Arduino15/packages/\(core)/tools/esptool_py/*/\($0)") }
        }
        let candidates = ["esptool", "esptool.py"].flatMap { name in searchPath.map { "\($0)/\(name)" } }
            + arduino + [path(".platformio/penv/bin/esptool")]
        if let found = candidates.first(where: isRunnable) { return Tool(executable: URL(fileURLWithPath: found)) }
        let python = path(".platformio/penv/bin/python"), script = path(".platformio/packages/tool-esptoolpy/esptool.py")
        if isRunnable(python), FileManager.default.isReadableFile(atPath: script) {
            return Tool(executable: URL(fileURLWithPath: python), leadingArguments: [script])
        }
        return nil
    }

    /// Search order: `override` → `avrdude` on the search path → Arduino IDE → PlatformIO. For the
    /// bundled copies, `-C <their avrdude.conf>` is put into `leadingArguments` (they cannot find it themselves).
    public func avrdude(override: String? = nil) -> Tool? {
        if let override, isRunnable(override) { return Tool(executable: URL(fileURLWithPath: override)) }
        if let found = searchPath.map({ "\($0)/avrdude" }).first(where: isRunnable) {
            return Tool(executable: URL(fileURLWithPath: found))
        }
        let bundled = newestFirst("Library/Arduino15/packages/arduino/tools/avrdude/*/bin/avrdude").map { ($0, "../etc/avrdude.conf") }
            + [(path(".platformio/packages/tool-avrdude/avrdude"), "avrdude.conf")]
        guard let (binary, conf) = bundled.first(where: { isRunnable($0.0) }) else { return nil }
        let confPath = URL(fileURLWithPath: binary).deletingLastPathComponent().appendingPathComponent(conf).standardizedFileURL.path
        return Tool(executable: URL(fileURLWithPath: binary),
                    leadingArguments: FileManager.default.fileExists(atPath: confPath) ? ["-C", confPath] : [])
    }

    /// `<arch>-…-addr2line` from a PlatformIO or Arduino IDE ESP32 toolchain, for `BacktraceParser`.
    public func addr2line(architecture: Architecture) -> Tool? {
        let prefix = architecture == .xtensa ? "xtensa-" : "riscv32-"
        let found = (newestFirst(".platformio/packages/toolchain-*/bin/\(prefix)*-addr2line")
            + newestFirst("Library/Arduino15/packages/esp32/tools/*/*/bin/\(prefix)*-addr2line")).filter(isRunnable)
        // ponytail: shortest name wins, which prefers the all-chips `xtensa-esp-elf-` over `xtensa-esp32s3-elf-`
        // (and over ESP8266's lx106); take the chip as a parameter if a per-chip toolchain ever decodes differently.
        return found.min { ($0 as NSString).lastPathComponent.count < ($1 as NSString).lastPathComponent.count }
            .map { Tool(executable: URL(fileURLWithPath: $0)) }
    }

    private func path(_ relative: String) -> String { home.appendingPathComponent(relative).path }

    /// glob(3) under `home`, highest version directory first ("4.10.0" before "4.9.1").
    // ponytail: a home path containing glob metacharacters (`*?[`) finds nothing; escape them if anyone has one.
    private func newestFirst(_ pattern: String) -> [String] {
        var g = glob_t()
        defer { globfree(&g) }
        guard glob(path(pattern), 0, nil, &g) == 0 else { return [] }
        return (0..<Int(g.gl_pathc)).compactMap { g.gl_pathv[$0].map { String(cString: $0) } }
            .sorted { $0.compare($1, options: .numeric) == .orderedDescending }
    }

    private func isExecutableFile(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        // Both calls follow symlinks, so a dangling link fails here.
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && !isDirectory.boolValue
            && FileManager.default.isExecutableFile(atPath: path)
    }

    // ponytail: does not check the Mach-O architecture — an x86_64-only binary on Apple Silicon without
    // Rosetta passes and then fails in FlashRunner.run with "bad CPU type". Read the header if that bites.
    private func isRunnable(_ path: String) -> Bool {
        guard isExecutableFile(path) else { return false }
        guard let handle = FileHandle(forReadingAtPath: path) else { return false }
        defer { try? handle.close() }
        let head = (try? handle.read(upToCount: 512)) ?? Data()
        guard head.starts(with: Data("#!".utf8)) else { return true }
        let line = String(decoding: head.dropFirst(2), as: UTF8.self).prefix { $0 != "\n" }
        let words = line.split(separator: " ").map(String.init)
        guard let interpreter = words.first else { return false }
        if interpreter.hasSuffix("/env") {  // `#!/usr/bin/env python3`
            guard let name = words.dropFirst().first(where: { !$0.hasPrefix("-") }) else { return false }
            return searchPath.contains { isExecutableFile("\($0)/\(name)") }
        }
        return isExecutableFile(interpreter)
    }
}
