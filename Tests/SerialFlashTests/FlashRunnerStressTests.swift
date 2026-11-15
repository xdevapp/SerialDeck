// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Alexey Pazyuk

import Foundation
import Testing
import SerialFlash

/// Regression: FlashRunner used to wait for the exit from inside the EOF handler and occasionally
/// hung forever on a tool that had already finished. Also checks that a trailing multi-byte
/// character is not lost.
@Test func manyShortRunsAllFinishWithCompleteOutput() async throws {
    let sh = Tool(executable: URL(fileURLWithPath: "/bin/sh"), leadingArguments: ["-c"])
    for run in 0..<300 {
        let output = Output()
        let status = try await withThrowingTaskGroup(of: Int32.self) { group in
            group.addTask { try await FlashRunner.run(sh, arguments: ["printf 'done …'; exit 2"]) { output.append($0) } }
            group.addTask { try await Task.sleep(for: .seconds(10)); return -99 }
            defer { group.cancelAll() }
            return try await group.next()!
        }
        guard status == 2, output.text == "done …" else {
            Issue.record("run \(run): status \(status), output \(output.text)")
            return
        }
    }
}

private final class Output: @unchecked Sendable {
    private let lock = NSLock()
    private var storage = ""
    func append(_ chunk: String) { lock.withLock { storage += chunk } }
    var text: String { lock.withLock { storage } }
}
