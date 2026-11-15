// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Alexey Pazyuk

import Foundation

public enum FlashRunner {
    /// Runs `tool` and returns its exit status (0 = success). stdout and stderr are merged and delivered
    /// to `onOutput` in arrival order, as raw chunks (not lines), on a background queue.
    ///
    /// Cancel by cancelling the calling `Task`: the tool gets SIGTERM and the call returns its
    /// non-zero status (15) once it has exited. Throws only when the tool cannot be launched.
    ///
    /// The child gets `PATH` extended with the Homebrew directories and `PYTHONUNBUFFERED=1`
    /// (otherwise esptool's progress arrives in one block at the end).
    public static func run(_ tool: Tool, arguments: [String],
                           environment: [String: String] = ProcessInfo.processInfo.environment,
                           onOutput: @escaping @Sendable (String) -> Void) async throws -> Int32 {
        let pipe = Pipe()
        let process = Process()
        process.executableURL = tool.executable
        process.arguments = tool.leadingArguments + arguments
        process.environment = environment.merging([
            "PATH": ToolLocator.defaultSearchPath(environment: environment).joined(separator: ":"),
            "PYTHONUNBUFFERED": "1",
        ]) { $1 }
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        process.standardError = pipe
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                // The call returns once the output has ended AND the process has exited, whichever comes
                // last. (Not waitUntilExit() from the EOF handler: that spins a run loop on Foundation's
                // file-handle queue and can miss the exit notification, hanging forever.)
                let lock = NSLock()
                nonisolated(unsafe) var sawEOF = false
                nonisolated(unsafe) var exitStatus: Int32?
                process.terminationHandler = { process in
                    let done = lock.withLock { exitStatus = process.terminationStatus; return sawEOF }
                    if done { continuation.resume(returning: process.terminationStatus) }
                }
                // Launch before installing the reader: when run() fails the pipe can hit EOF at once, and
                // there would be no exit to wait for. Output written before the handler is installed
                // just waits in the pipe.
                do {
                    try process.run()
                } catch {
                    continuation.resume(throwing: error)
                    return
                }
                try? pipe.fileHandleForWriting.close()  // or our own copy keeps the pipe from reaching EOF
                nonisolated(unsafe) var partial = Data()  // readabilityHandler calls are serial
                pipe.fileHandleForReading.readabilityHandler = { handle in
                    let data = handle.availableData
                    if data.isEmpty {  // EOF: every writer (the tool and its children) is gone
                        handle.readabilityHandler = nil
                        if !partial.isEmpty { onOutput(String(decoding: partial, as: UTF8.self)) }  // held-back tail
                        let status = lock.withLock { sawEOF = true; return exitStatus }
                        if let status { continuation.resume(returning: status) }
                        return
                    }
                    partial += data
                    // esptool v5 draws its bar with multi-byte characters: keep a split one for the next chunk.
                    let cut = partial.lastIndex { $0 & 0xC0 != 0x80 }.flatMap { partial[$0] >= 0xC0 && partial.endIndex - $0 < 4 ? $0 : nil }
                        ?? partial.endIndex
                    onOutput(String(decoding: partial[..<cut], as: UTF8.self))
                    partial = Data(partial[cut...])
                }
                if Task.isCancelled { process.terminate() }  // cancelled before launch: onCancel found nothing to stop
            }
        } onCancel: {
            if process.isRunning { process.terminate() }
        }
    }
}
