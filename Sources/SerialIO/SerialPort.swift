// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Alexey Pazyuk

import Foundation

public enum Parity: String, CaseIterable, Codable, Sendable { case none, even, odd }
public enum FlowControl: String, CaseIterable, Codable, Sendable { case none, rtscts, xonxoff }

public struct PortSettings: Codable, Hashable, Sendable {
    public var baudRate = 115200, dataBits = 8, stopBits = 1
    public var parity = Parity.none, flowControl = FlowControl.none

    public init(baudRate: Int = 115200, dataBits: Int = 8, stopBits: Int = 1,
                parity: Parity = .none, flowControl: FlowControl = .none) {
        self.baudRate = baudRate
        self.dataBits = dataBits
        self.stopBits = stopBits
        self.parity = parity
        self.flowControl = flowControl
    }

    public static let standardBaudRates: [Int] = [
        300, 1200, 2400, 4800, 9600, 19200, 38400, 57600, 74880, 115200,
        230400, 250000, 460800, 500000, 921600, 1_000_000, 1_500_000, 2_000_000,
    ]
}

public enum SerialError: Error, LocalizedError, Equatable {
    case openFailed(path: String, errno: Int32), configurationFailed(errno: Int32)
    case writeFailed(errno: Int32), notOpen

    public var errorDescription: String? {
        switch self {
        case let .openFailed(path, code):
            let reason: String
            switch code {
            case EBUSY: reason = "port is in use by another application"
            case EACCES, EPERM: reason = "permission denied"
            case ENOENT, ENXIO: reason = "no such device"
            default: reason = String(cString: strerror(code))
            }
            return "Cannot open \(path): \(reason) (\(String(cString: strerror(code))))"
        case let .configurationFailed(code):
            return "Cannot configure port: \(String(cString: strerror(code)))"
        case let .writeFailed(code):
            return "Write failed: \(String(cString: strerror(code)))"
        case .notOpen:
            return "Port is not open"
        }
    }
}

// ioctl request codes that Swift cannot import (function-like _IO/_IOW macros). 64-bit macOS values.
private let kTIOCEXCL: UInt = 0x2000_740d    // _IO('t', 13)
private let kTIOCMBIS: UInt = 0x8004_746c    // _IOW('t', 108, int)
private let kTIOCMBIC: UInt = 0x8004_746b    // _IOW('t', 107, int)
private let kIOSSIOSPEED: UInt = 0x8008_5402 // _IOW('T', 2, speed_t)
private let kTIOCM_DTR: Int32 = 0o002
private let kTIOCM_RTS: Int32 = 0o004

/// Baud rates termios accepts directly on macOS (the B* constants); anything else goes through IOSSIOSPEED.
private let termiosBaudRates: Set<Int> = [
    50, 75, 110, 134, 150, 200, 300, 600, 1200, 1800, 2400, 4800, 7200, 9600,
    14400, 19200, 28800, 38400, 57600, 76800, 115200, 230400,
]

/// One serial connection. One-shot: `bytes` finishes on `close()` (or when the device disappears) and
/// cannot be restarted, so `open()` after `close()` throws — create a new `SerialPort` to reconnect.
public final class SerialPort: @unchecked Sendable {
    public let path: String
    public let bytes: AsyncStream<Data>

    private let continuation: AsyncStream<Data>.Continuation
    private let lock = NSLock()   // guards everything below; every syscall on fd runs under it,
    private var fd: Int32 = -1    // so the fd can never be closed (and reused) mid-call
    private var closed = false
    private var settings: PortSettings
    private var source: DispatchSourceRead?

    public init(path: String, settings: PortSettings = .init()) {
        self.path = path
        self.settings = settings
        (bytes, continuation) = AsyncStream.makeStream(of: Data.self)
    }

    deinit { close() }

    public var isOpen: Bool { lock.withLock { fd >= 0 } }

    public func open() throws {
        try lock.withLock {
            guard fd < 0 else { return }
            guard !closed else { throw SerialError.openFailed(path: path, errno: EBADF) }
            let newFD = Darwin.open(path, O_RDWR | O_NOCTTY | O_NONBLOCK)
            guard newFD >= 0 else { throw SerialError.openFailed(path: path, errno: errno) }
            // Exclusive access is best effort: it is a courtesy lock, not something worth failing open() over.
            _ = ioctl(newFD, kTIOCEXCL)
            do {
                try Self.configure(newFD, settings)
            } catch {
                Darwin.close(newFD)
                throw error
            }
            fd = newFD

            let source = DispatchSource.makeReadSource(
                fileDescriptor: newFD, queue: DispatchQueue(label: "SerialPort.read"))
            source.setEventHandler { [weak self, continuation] in
                var buffer = [UInt8](repeating: 0, count: 16384)
                let n = read(newFD, &buffer, buffer.count)
                if n > 0 {
                    continuation.yield(Data(buffer[..<n]))
                } else if n == 0 || (errno != EAGAIN && errno != EINTR) {
                    self?.close()   // EOF or ENXIO/EIO: device is gone
                }
            }
            // The fd is closed only here, after the source is fully cancelled (required by DispatchSource).
            // O_NONBLOCK is still set, so close() discards unsent output instead of hanging on a dead device.
            source.setCancelHandler { Darwin.close(newFD) }
            self.source = source
            source.resume()
        }
    }

    public func close() {
        lock.withLock {
            closed = true
            fd = -1
            source?.cancel()
            source = nil
        }
        continuation.finish()
    }

    public func write(_ data: Data) throws {
        guard isOpen else { throw SerialError.notOpen }
        var offset = 0
        while offset < data.count {
            let (current, n, err): (Int32, Int, Int32) = try lock.withLock {
                guard fd >= 0 else { throw SerialError.notOpen }
                let n = data.withUnsafeBytes { Darwin.write(fd, $0.baseAddress! + offset, $0.count - offset) }
                return (fd, n, errno)
            }
            if n >= 0 {
                offset += n
            } else if err == EAGAIN {
                // Output buffer full (flow control / slow baud). Wait outside the lock; the timeout
                // makes us re-check that the port is still open.
                var p = pollfd(fd: current, events: Int16(POLLOUT), revents: 0)
                _ = poll(&p, 1, 100)
            } else if err != EINTR {
                throw SerialError.writeFailed(errno: err)
            }
        }
    }

    public func apply(_ settings: PortSettings) throws {
        try withFD { try Self.configure($0, settings) }
        lock.withLock { self.settings = settings }
    }

    public func setDTR(_ on: Bool) throws { try setModemLine(kTIOCM_DTR, on) }
    public func setRTS(_ on: Bool) throws { try setModemLine(kTIOCM_RTS, on) }

    public func sendBreak() throws {
        // ponytail: tcsendbreak holds the port lock for its ~0.4 s; switch to TIOCSBRK/sleep/TIOCCBRK if that ever matters.
        try withFD { if tcsendbreak($0, 0) != 0 { throw SerialError.configurationFailed(errno: errno) } }
    }

    // ESP32/ESP8266 auto-reset circuit (two cross-coupled transistors) inverts the lines:
    //   RTS asserted → EN low (chip held in reset);  DTR asserted → GPIO0 low (bootloader strap).
    // Timings are esptool's "classic reset" defaults; tune here if a board with a large EN capacitor misbehaves.
    private static let resetHold = Duration.milliseconds(100)     // how long EN is held low
    private static let bootStrapHold = Duration.milliseconds(50)  // how long GPIO0 stays low after EN is released

    public func resetESP32() async throws {
        try setDTR(false)   // GPIO0 high → normal boot
        try setRTS(true)    // EN low
        try await Task.sleep(for: Self.resetHold)
        try setRTS(false)   // EN high → chip runs
    }

    /// `usbJTAG`: the chip's built-in USB-Serial/JTAG port (ESP32-C3/S3/C6/H2, VID 303A PID 1001).
    /// It has no auto-reset transistors, so it needs esptool's "USB-JTAG-Serial reset" sequence
    /// instead of the classic one (verified on an ESP32-C3).
    public func enterESP32Bootloader(usbJTAG: Bool = false) async throws {
        if usbJTAG {
            try setRTS(false); try setDTR(false)    // idle
            try await Task.sleep(for: Self.resetHold)
            try setDTR(true); try setRTS(false)     // boot pin low
            try await Task.sleep(for: Self.resetHold)
            try setRTS(true)                        // reset, passing through (1,1) rather than (0,0)
            try setDTR(false)
            try setRTS(true)
            try await Task.sleep(for: Self.resetHold)
            try setDTR(false); try setRTS(false)    // out of reset → download mode
            return
        }
        try setDTR(false)   // GPIO0 high
        try setRTS(true)    // EN low
        try await Task.sleep(for: Self.resetHold)
        try setDTR(true)    // GPIO0 low
        try setRTS(false)   // EN high → chip samples GPIO0 low → download mode
        try await Task.sleep(for: Self.bootStrapHold)
        try setDTR(false)   // release GPIO0
    }

    // MARK: - Private

    private func withFD(_ body: (Int32) throws -> Void) throws {
        try lock.withLock {
            guard fd >= 0 else { throw SerialError.notOpen }
            try body(fd)
        }
    }

    private func setModemLine(_ line: Int32, _ on: Bool) throws {
        try withFD {
            var bits = line
            if ioctl($0, on ? kTIOCMBIS : kTIOCMBIC, &bits) != 0 {
                throw SerialError.configurationFailed(errno: errno)
            }
        }
    }

    private static func configure(_ fd: Int32, _ s: PortSettings) throws {
        guard s.baudRate > 0, (5...8).contains(s.dataBits), (1...2).contains(s.stopBits) else {
            throw SerialError.configurationFailed(errno: EINVAL)
        }
        var t = termios()
        guard tcgetattr(fd, &t) == 0 else { throw SerialError.configurationFailed(errno: errno) }
        cfmakeraw(&t)
        t.c_cflag |= tcflag_t(CLOCAL | CREAD)
        t.c_cflag &= ~tcflag_t(CSIZE | PARENB | PARODD | CSTOPB | CCTS_OFLOW | CRTS_IFLOW)
        t.c_iflag &= ~tcflag_t(IXON | IXOFF | IXANY)
        t.c_cflag |= tcflag_t([CS5, CS6, CS7, CS8][s.dataBits - 5])
        if s.parity != .none { t.c_cflag |= tcflag_t(PARENB) }
        if s.parity == .odd { t.c_cflag |= tcflag_t(PARODD) }
        if s.stopBits == 2 { t.c_cflag |= tcflag_t(CSTOPB) }
        switch s.flowControl {
        case .none: break
        case .rtscts: t.c_cflag |= tcflag_t(CCTS_OFLOW | CRTS_IFLOW)
        case .xonxoff: t.c_iflag |= tcflag_t(IXON | IXOFF)
        }
        // Non-standard rates are rejected by tcsetattr on many drivers: set a placeholder, then IOSSIOSPEED.
        let standard = termiosBaudRates.contains(s.baudRate)
        cfsetspeed(&t, speed_t(standard ? s.baudRate : 9600))
        guard tcsetattr(fd, TCSANOW, &t) == 0 else { throw SerialError.configurationFailed(errno: errno) }
        if !standard {
            var speed = speed_t(s.baudRate)
            // ENOTTY means "not a real serial device" (pty, socat) where baud rate is meaningless,
            // so it is ignored; a real driver refusing the rate (EINVAL etc.) is still an error.
            if ioctl(fd, kIOSSIOSPEED, &speed) != 0, errno != ENOTTY {
                throw SerialError.configurationFailed(errno: errno)
            }
        }
    }
}
