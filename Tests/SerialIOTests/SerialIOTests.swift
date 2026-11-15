// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Alexey Pazyuk

import Foundation
import Testing
import SerialIO

struct Timeout: Error {}

/// Runs `op`, failing with `Timeout` instead of hanging.
func withTimeout<T: Sendable>(_ limit: Duration = .seconds(3), _ op: @escaping @Sendable () async -> T) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { group in
        group.addTask { await op() }
        group.addTask { try await Task.sleep(for: limit); throw Timeout() }
        defer { group.cancelAll() }
        return try await group.next()!
    }
}

/// A pty pair: the test drives `master`, SerialPort opens `path` (the slave side).
final class PTY {
    private(set) var master: Int32 = -1
    let path: String

    init() throws {
        var slave: Int32 = -1
        var name = [CChar](repeating: 0, count: 1024)
        guard openpty(&master, &slave, &name, nil, nil) == 0 else { throw POSIXError(.init(rawValue: errno)!) }
        path = name.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
        close(slave)
    }

    deinit { closeMaster() }

    func closeMaster() {
        if master >= 0 { close(master); master = -1 }
    }

    func send(_ text: String) {
        _ = text.withCString { write(master, $0, strlen($0)) }
    }

    /// Reads `count` bytes from the master, giving up after ~3 s.
    func receive(_ count: Int) -> Data {
        var out = Data()
        var buffer = [UInt8](repeating: 0, count: 256)
        while out.count < count {
            var p = pollfd(fd: master, events: Int16(POLLIN), revents: 0)
            guard poll(&p, 1, 3000) > 0 else { break }
            let n = read(master, &buffer, min(buffer.count, count - out.count))
            guard n > 0 else { break }
            out.append(contentsOf: buffer[..<n])
        }
        return out
    }
}

@Test func readsBytesWrittenByDevice() async throws {
    let pty = try PTY()
    let port = SerialPort(path: pty.path)
    try port.open()
    defer { port.close() }
    #expect(port.isOpen)

    pty.send("hello\r\n")
    let received = try await withTimeout {
        var data = Data()
        for await chunk in port.bytes {
            data += chunk
            if data.count >= 7 { break }
        }
        return data
    }
    #expect(received == Data("hello\r\n".utf8))   // raw mode: no CR/LF translation
}

@Test func writesReachDevice() throws {
    let pty = try PTY()
    let port = SerialPort(path: pty.path)
    try port.open()
    defer { port.close() }

    try port.write(Data("ping\n".utf8))
    #expect(pty.receive(5) == Data("ping\n".utf8))   // raw mode: no echo, no NL → CRNL

    let big = Data((0..<20_000).map { UInt8(truncatingIfNeeded: $0) })   // larger than the pty buffer → EAGAIN path
    let writer = Thread { try? port.write(big) }
    writer.start()
    #expect(pty.receive(big.count) == big)
}

@Test func closeFinishesStreamAndIsIdempotent() async throws {
    let pty = try PTY()
    let port = SerialPort(path: pty.path)
    try port.open()
    port.close()
    port.close()
    #expect(!port.isOpen)
    try await withTimeout { for await _ in port.bytes {} }

    #expect(throws: SerialError.notOpen) { try port.write(Data([1])) }
    #expect(throws: SerialError.notOpen) { try port.setDTR(true) }
    #expect(throws: SerialError.notOpen) { try port.apply(.init()) }
    #expect(throws: SerialError.self) { try port.open() }   // one-shot: reopening needs a new SerialPort
}

@Test func unplugFinishesStream() async throws {
    let pty = try PTY()
    let port = SerialPort(path: pty.path)
    try port.open()
    pty.closeMaster()
    try await withTimeout { for await _ in port.bytes {} }
    #expect(!port.isOpen)
}

@Test func applyChangesSettingsOnOpenPort() throws {
    let pty = try PTY()
    let port = SerialPort(path: pty.path)
    try port.open()
    defer { port.close() }

    try port.apply(PortSettings(baudRate: 9600, dataBits: 7, stopBits: 2, parity: .even, flowControl: .xonxoff))
    var t = termios()
    #expect(tcgetattr(pty.master, &t) == 0)   // master and slave share one termios
    #expect(cfgetospeed(&t) == 9600)
    #expect(t.c_cflag & tcflag_t(CSIZE) == tcflag_t(CS7))
    #expect(t.c_cflag & tcflag_t(PARENB) != 0)
    #expect(t.c_cflag & tcflag_t(PARODD) == 0)
    #expect(t.c_cflag & tcflag_t(CSTOPB) != 0)
    #expect(t.c_iflag & tcflag_t(IXON) != 0)
    #expect(t.c_lflag & tcflag_t(ECHO | ICANON) == 0)

    try port.apply(PortSettings(baudRate: 74880))   // non-standard: IOSSIOSPEED is ENOTTY on a pty and tolerated
    #expect(throws: SerialError.configurationFailed(errno: EINVAL)) { try port.apply(PortSettings(dataBits: 9)) }
}

@Test func openNonexistentPathFails() {
    let path = "/dev/cu.serialdeck-does-not-exist"
    let port = SerialPort(path: path)
    #expect(throws: SerialError.openFailed(path: path, errno: ENOENT)) { try port.open() }
    #expect(!port.isOpen)
    #expect(SerialError.openFailed(path: path, errno: ENOENT).errorDescription?.contains("no such device") == true)
    #expect(SerialError.openFailed(path: path, errno: EBUSY).errorDescription?.contains("in use") == true)
    #expect(SerialError.openFailed(path: path, errno: EACCES).errorDescription?.contains("permission denied") == true)
}

@Test func writeOnNeverOpenedPortFails() {
    #expect(throws: SerialError.notOpen) { try SerialPort(path: "/dev/null").write(Data([1])) }
}

@Test func discoveryHonoursExtraPorts() async throws {
    let pty = try PTY()
    setenv("SERIALDECK_EXTRA_PORTS", "/dev/serialdeck-missing, \(pty.path)", 1)
    defer { unsetenv("SERIALDECK_EXTRA_PORTS") }

    let ports = PortDiscovery.ports()
    #expect(ports.map(\.path) == ports.map(\.path).sorted())
    #expect(ports.contains { $0.path == pty.path && $0.name == (pty.path as NSString).lastPathComponent })
    #expect(!ports.contains { $0.path == "/dev/serialdeck-missing" })

    let first = try await withTimeout {
        var iterator = PortDiscovery.updates(interval: .milliseconds(20)).makeAsyncIterator()
        return await iterator.next()
    }
    #expect(first?.contains { $0.path == pty.path } == true)
}
