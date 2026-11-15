// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Alexey Pazyuk

import Foundation
import Testing
import SerialIO
import SerialText
@testable import SerialDeck

/// A pty pair: the test drives `master`, the Session opens `path` (the slave side).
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

    func send(_ data: Data) {
        _ = data.withUnsafeBytes { write(master, $0.baseAddress, $0.count) }
    }

    func send(_ text: String) { send(Data(text.utf8)) }

    /// Reads up to `count` bytes from the master, giving up after `timeout` ms of silence.
    func receive(_ count: Int, timeout: Int32 = 3000) -> Data {
        var out = Data()
        var buffer = [UInt8](repeating: 0, count: 256)
        while out.count < count {
            var p = pollfd(fd: master, events: Int16(POLLIN), revents: 0)
            guard poll(&p, 1, timeout) > 0 else { break }
            let n = read(master, &buffer, min(buffer.count, count - out.count))
            guard n > 0 else { break }
            out.append(contentsOf: buffer[..<n])
        }
        return out
    }
}

/// Polls `condition` on the main actor; false on timeout instead of hanging.
@MainActor
func waitUntil(_ timeout: Duration = .seconds(5), _ condition: () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while !condition() {
        if ContinuousClock.now > deadline { return false }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return true
}

/// Stands in for the terminal view: applies the same (reset, cut, append) updates to a string.
@MainActor
final class FakeTerminal {
    let text = NSMutableString()

    func attach(to session: Session) {
        session.terminalSink = { [text] reset, cut, runs in
            if reset { text.setString("") }
            if cut > 0 { text.deleteCharacters(in: NSRange(location: text.length - cut, length: cut)) }
            for run in runs { text.append(run.text) }
        }
    }
}

@MainActor @Suite(.serialized)
struct SessionTests {
    let defaults: UserDefaults
    let pty: PTY
    let session: Session

    init() throws {
        defaults = UserDefaults(suiteName: "SerialDeckTests-\(UUID().uuidString)")!
        pty = try PTY()
        session = Session(defaults: defaults)
        session.selectedPath = pty.path
    }

    @Test func connectsAndReceivesTextIntoTheTerminalBuffer() async {
        session.connect()
        #expect(session.state == .connected)
        #expect(session.errorText == nil)
        pty.send("hello\n\u{1B}[0;32mI (42) boot: ok\u{1B}[0m\r\nwor")
        #expect(await waitUntil { session.displayText == "hello\nI (42) boot: ok\nwor" })
        #expect(await waitUntil { session.rxCount == 37 })
        session.clear()
        #expect(session.displayText.isEmpty)
    }

    @Test func openFailureIsReported() {
        session.selectedPath = "/dev/cu.serialdeck-does-not-exist"
        session.connect()
        #expect(session.state == .disconnected)
        #expect(session.errorText?.isEmpty == false)
    }

    @Test func sendsTextWithLineEndingAndEscapes() async {
        session.connect()
        session.lineEnding = .crlf
        #expect(session.send("AT\\x41\\t"))
        #expect(pty.receive(6) == Data("ATA\t\r\n".utf8))
        #expect(await waitUntil { session.txCount == 6 })
        #expect(session.history.items == ["AT\\x41\\t"])
    }

    @Test func sendsHex() {
        session.connect()
        session.sendMode = .hex
        #expect(session.send("DE AD 0xBE,ef"))
        #expect(pty.receive(4) == Data([0xDE, 0xAD, 0xBE, 0xEF]))
    }

    @Test func invalidHexIsAnErrorAndSendsNothing() async {
        session.connect()
        session.sendMode = .hex
        #expect(!session.send("DE ZZ"))
        #expect(session.errorText?.contains("ZZ") == true)
        #expect(pty.receive(1, timeout: 300).isEmpty)
        #expect(session.txCount == 0)
        #expect(session.history.items.isEmpty)
    }

    @Test func sendingWhileDisconnectedIsAnError() {
        #expect(!session.send("hello"))
        #expect(session.errorText?.isEmpty == false)
    }

    @Test func localEchoShowsSentText() async {
        defaults.set(true, forKey: Pref.localEcho)
        session.connect()
        session.send("ping")
        #expect(await waitUntil { session.displayText == "ping\n" })
    }

    @Test func reconnectsWhenTheDeviceComesBack() async throws {
        // The "device node" is a symlink to a pty, so it can disappear and reappear at the same path.
        let link = NSTemporaryDirectory() + "serialdeck-test-\(UUID().uuidString)"
        defer { try? FileManager.default.removeItem(atPath: link) }
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: pty.path)
        session.reconnectInterval = .milliseconds(30)
        session.selectedPath = link
        session.connect()
        #expect(session.state == .connected)
        pty.send("one\n")
        #expect(await waitUntil { session.displayText == "one\n" })

        try FileManager.default.removeItem(atPath: link)
        pty.closeMaster()
        #expect(await waitUntil { session.state == .waiting })
        #expect(session.errorText?.isEmpty == false)   // the disconnect is visible
        try await Task.sleep(for: .milliseconds(100))
        #expect(session.state == .waiting)             // still gone: keeps waiting

        let second = try PTY()
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: second.path)
        #expect(await waitUntil { session.state == .connected })
        #expect(session.errorText == nil)
        second.send("two\n")
        #expect(await waitUntil { session.displayText == "one\ntwo\n" })
    }

    @Test func staysDisconnectedWhenAutoReconnectIsOff() async {
        defaults.set(false, forKey: Pref.autoReconnect)
        session.connect()
        pty.closeMaster()
        #expect(await waitUntil { session.state == .disconnected })
        #expect(session.errorText?.isEmpty == false)
    }

    @Test func userDisconnectDoesNotReconnectOrComplain() async throws {
        session.reconnectInterval = .milliseconds(30)
        session.connect()
        session.disconnect()
        try await Task.sleep(for: .milliseconds(150))
        #expect(session.state == .disconnected)
        #expect(session.errorText == nil)
    }

    @Test func filterHexAndTimestamps() async throws {
        session.connect()
        pty.send("apple\nbanana\n")
        #expect(await waitUntil { session.displayText == "apple\nbanana\n" })
        session.filter = "BAN"
        #expect(session.displayText == "banana\n")
        session.filter = ""
        session.hexView = true
        #expect(session.displayText == HexFormatter.dump(Data("apple\nbanana\n".utf8)))
        session.hexView = false
        session.clear()
        session.timestamps = true
        pty.send("x\n")
        #expect(await waitUntil { session.displayText.hasSuffix(" x\n") })
        #expect(session.displayText.wholeMatch(of: /\d\d:\d\d:\d\d\.\d\d\d x\n/) != nil)
    }

    @Test func viewReceivesIncrementalUpdatesMatchingTheModel() async {
        let terminal = FakeTerminal()
        terminal.attach(to: session)
        session.connect()
        pty.send("first li")
        #expect(await waitUntil { terminal.text as String == "first li" })
        pty.send("ne\nsecond\n")
        #expect(await waitUntil { terminal.text as String == "first line\nsecond\n" })

        // HEX rows stay 16 bytes wide although the data arrives in uneven pieces.
        session.hexView = true
        var all = Data("first line\nsecond\n".utf8)
        for piece in [Data(0..<7), Data(7..<40), Data(40..<41)] {
            pty.send(piece)
            all.append(piece)
            #expect(await waitUntil { terminal.text as String == HexFormatter.dump(all) })
        }

        // While paused nothing reaches the view, but nothing is lost either.
        session.hexView = false
        session.paused = true
        let before = terminal.text as String
        pty.send("while paused\n")
        #expect(await waitUntil { session.displayText.hasSuffix("while paused\n") })
        #expect(terminal.text as String == before)
        session.paused = false
        #expect(terminal.text as String == session.displayText)
    }

    @Test func plotsNumericLinesWithASlidingWindow() async {
        defaults.set(10, forKey: Pref.plotWindow)
        session.connect()
        pty.send("booting...\n" + (1...25).map { "\($0),temp:\($0 * 2)\n" }.joined())
        #expect(await waitUntil { session.plotSeries.first?.points.last?.y == 25 })
        #expect(session.plotSeries.map(\.name).last == "temp")
        #expect(session.plotSeries.count == 2)
        #expect(session.plotSeries[0].points.map(\.y) == (16...25).map(Double.init))
        #expect(session.plotSeries[1].points.last?.y == 50)
    }

    @Test func longLinesAreHardWrapped() async {
        session.connect()
        pty.send(Data(repeating: UInt8(ascii: "a"), count: Session.maxLineLength * 2 + 10))
        #expect(await waitUntil { session.rxCount == Session.maxLineLength * 2 + 10 })
        let lines = session.displayText.split(separator: "\n")
        #expect(lines.map(\.count) == [Session.maxLineLength, Session.maxLineLength, 10])
    }

    @Test func logsReceivedDataAndSavesOutput() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "serialdeck-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        session.connect()
        session.startLogging(to: dir.appending(path: "log.txt"))
        #expect(session.logURL != nil)
        pty.send("\u{1B}[31mred\u{1B}[0m\n")
        #expect(await waitUntil { session.displayText == "red\n" })
        session.stopLogging()
        session.saveOutput(to: dir.appending(path: "out.txt"))
        #expect(try String(contentsOf: dir.appending(path: "log.txt"), encoding: .utf8) == "\u{1B}[31mred\u{1B}[0m\n")
        #expect(try String(contentsOf: dir.appending(path: "out.txt"), encoding: .utf8) == "red\n")
        #expect(session.errorText == nil)
    }

    @Test func timestampsAreNeutralAndDoNotDisturbANSIState() async throws {
        let log = FileManager.default.temporaryDirectory.appending(path: "serialdeck-\(UUID().uuidString).log")
        defer { try? FileManager.default.removeItem(at: log) }
        var runs: [StyledRun] = []
        session.terminalSink = { reset, _, new in runs = reset ? new : runs + new }
        session.timestamps = true
        session.connect()
        session.startLogging(to: log)
        // A coloured multi-line message: the colour is set once and stays on for the second line.
        pty.send("\u{1B}[32mfirst\nsecond\u{1B}[0m\n\nplain\n")
        #expect(await waitUntil { runs.map(\.text).joined().hasSuffix(" plain\n") })   // flushed to the view
        session.stopLogging()

        let stamp = #/\d\d:\d\d:\d\d\.\d\d\d /#
        let stamps = runs.filter { $0.text.wholeMatch(of: stamp) != nil }
        #expect(stamps.count == 4)   // one per line, the empty line included
        #expect(stamps.allSatisfy { $0.style.foreground == nil && $0.style.dim })
        let green = runs.filter { $0.style.foreground == .standard(2) }.map(\.text)
        #expect(green == ["first\n", "second"])   // colour carried across the timestamp of line two
        #expect(runs.first { $0.text.contains("plain") }?.style == TextStyle())

        // The log has the same lines with the same timestamps, and the device's bytes untouched.
        let logged = try String(contentsOf: log, encoding: .utf8)
        #expect(logged.wholeMatch(of: #/\d\d:\d\d:\d\d\.\d\d\d \u{1B}\[32mfirst\n\d\d:\d\d:\d\d\.\d\d\d second\u{1B}\[0m\n\d\d:\d\d:\d\d\.\d\d\d \n\d\d:\d\d:\d\d\.\d\d\d plain\n/#) != nil)
        #expect(logged.replacing("\u{1B}[32m", with: "").replacing("\u{1B}[0m", with: "") == session.displayText)
    }

    @Test func repeatSendResendsUntilStoppedWithoutFloodingHistory() async {
        session.connect()
        session.repeatInterval = 20
        session.startRepeat("ab")
        #expect(session.isRepeating)
        // Poll without blocking: the repeat timer runs on the main actor, like this test.
        var received = Data()
        #expect(await waitUntil { received.append(pty.receive(64, timeout: 0)); return received.count >= 9 })
        #expect(received.prefix(9) == Data("ab\nab\nab\n".utf8))
        session.stopRepeat()
        #expect(!session.isRepeating)
        _ = pty.receive(64, timeout: 100)                 // drain what was already queued
        #expect(pty.receive(1, timeout: 150).isEmpty)     // and then silence
        #expect(session.history.items == ["ab"])

        session.repeatInterval = 1
        #expect(session.repeatDelay == .milliseconds(10)) // never faster than 10 ms
        session.sendMode = .hex
        session.startRepeat("0xZZ")                       // invalid payload: error, nothing started
        #expect(!session.isRepeating && session.errorText != nil)
        session.startRepeat("01 02")
        #expect(session.isRepeating)
        session.disconnect()
        #expect(!session.isRepeating)
    }

    @Test func repeatSendStopsWhenTheDeviceGoesAway() async {
        defaults.set(false, forKey: Pref.autoReconnect)
        session.connect()
        session.repeatInterval = 20
        session.startRepeat("x")
        pty.closeMaster()
        #expect(await waitUntil { !session.isRepeating })
    }

    @Test func plotDomainFitsTheDataWithPadding() {
        func series(_ values: [Double]) -> Session.PlotSeries {
            Session.PlotSeries(name: "s", points: values.enumerated().map { Session.PlotPoint(x: $0.offset, y: $0.element) })
        }
        #expect(Session.plotDomain([series([20, 50]), series([30, 40])]) == 18.5...51.5)   // no zero in sight
        #expect(Session.plotDomain([series([-10, 10])]) == -11.0...11.0)
        #expect(Session.plotDomain([series([100, 100])]) == 95.0...105.0)                  // flat line gets a band
        #expect(Session.plotDomain([series([0])]) == -1.0...1.0)
        #expect(Session.plotDomain([]) == 0.0...1.0)
    }

    @Test func exportsPlotAsCSV() async throws {
        session.connect()
        pty.send("a:1,b:2\na:3,b:4\nextra:5.5,q\"x:6\na:7\n")
        #expect(await waitUntil { session.plotSeries.count == 4 && session.plotSeries[0].points.count == 3 })
        let expected = """
            sample,a,b,extra,"q""x"
            1,1.0,2.0,,
            2,3.0,4.0,,
            3,,,5.5,6.0
            4,7.0,,,

            """
        #expect(session.plotCSV == expected)
        let url = FileManager.default.temporaryDirectory.appending(path: "serialdeck-\(UUID().uuidString).csv")
        defer { try? FileManager.default.removeItem(at: url) }
        session.exportPlot(to: url)
        #expect(try String(contentsOf: url, encoding: .utf8) == expected)
    }

    @Test func knownChipNamesReplaceGenericProductNames() {
        func name(_ name: String, _ vid: Int?, _ pid: Int?, path: String = "/dev/cu.usbserial-1420") -> String {
            USBChips.displayName(PortInfo(path: path, name: name, vendorID: vid, productID: pid))
        }
        #expect(name("usbserial-1420", 0x1A86, 0x7523) == "CH340/CH341")          // no product string at all
        #expect(name("USB Serial", 0x1A86, 0x7523) == "CH340/CH341")              // generic product string
        #expect(name("USB2.0-Ser!", 0x1A86, 0x5523) == "CH340/CH341")
        #expect(name("USB-Serial Controller", 0x067B, 0x2303) == "PL2303")
        #expect(name("usbmodem101", 0x303A, 0x1001, path: "/dev/cu.usbmodem101") == "Espressif USB JTAG/serial")
        #expect(name("usbmodem14201", 0x2341, 0x0043, path: "/dev/cu.usbmodem14201") == "Arduino Uno")
        #expect(name("CP2102 USB to UART Bridge Controller", 0x10C4, 0xEA60) == "CP2102 USB to UART Bridge Controller")  // real name wins
        #expect(name("FT232R USB UART", 0x0403, 0x6001) == "FT232R USB UART")
        #expect(name("usbserial-1420", 0x1234, 0x5678) == "usbserial-1420")       // unknown chip
        #expect(name("Bluetooth-Incoming-Port", nil, nil) == "Bluetooth-Incoming-Port")
        #expect(USBChips.names.count == 18)
    }

    @Test func selectedPortFallsBackToTheLastKnownInfoWhileTheDeviceIsGone() {
        let info = PortInfo(path: pty.path, name: "USB JTAG/serial debug unit", vendorID: 0x303A, productID: 0x1001, serialNumber: "AB:CD")
        #expect(session.selectedPort == nil && !session.isUSBJTAG)
        session.portsChanged([info])
        #expect(session.selectedPort == info)
        session.portsChanged([])                 // unplugged (or re-enumerating): gone from the list
        #expect(session.ports.isEmpty)
        #expect(session.selectedPort == info)    // still known, so a fast reconnect knows the VID:PID
        #expect(session.isUSBJTAG)
        session.selectedPath = "/dev/cu.never-seen"
        #expect(session.selectedPort == nil && !session.isUSBJTAG)
    }

    @Test func usbJTAGPortGetsItsControlLinesReleasedOnConnect() {
        // An ordinary adapter keeps the lines as the driver sets them on open: asserted.
        session.portsChanged([PortInfo(path: pty.path, name: "CP2102", vendorID: 0x10C4, productID: 0xEA60)])
        session.connect()
        #expect(session.state == .connected && session.dtr && session.rts)
        session.disconnect()
        // Espressif USB-Serial/JTAG: both released right after open. (A pty rejects the modem-line
        // ioctls; the session tolerates that, so this checks the state and that connecting still works.)
        session.portsChanged([PortInfo(path: pty.path, name: "USB JTAG/serial debug unit", vendorID: 0x303A, productID: 0x1001)])
        session.connect()
        #expect(session.state == .connected)
        #expect(!session.dtr && !session.rts)
        #expect(session.errorText == nil)
    }

    @Test func settingsAreRememberedPerPort() {
        session.selectedPath = "/dev/cu.test-a"
        session.settings.baudRate = 9600
        session.settings.parity = .even
        session.selectedPath = "/dev/cu.test-b"
        #expect(session.settings == PortSettings())
        session.selectedPath = "/dev/cu.test-a"
        #expect(session.settings == PortSettings(baudRate: 9600, parity: .even))

        let other = Session(defaults: defaults)
        other.selectedPath = "/dev/cu.test-a"
        #expect(other.settings.baudRate == 9600)
    }
}

/// Every key in the String Catalog must have a translated, non-empty value in every shipped language.
@Test func stringCatalogIsFullyTranslated() throws {
    let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "App/Localizable.xcstrings")
    let root = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    let strings = try #require(root["strings"] as? [String: [String: Any]])
    #expect(strings.count > 50)
    for (key, entry) in strings {
        let localizations = entry["localizations"] as? [String: [String: Any]] ?? [:]
        for language in ["ru", "de", "es", "zh-Hans"] {
            let unit = localizations[language]?["stringUnit"] as? [String: String]
            #expect(unit?["state"] == "translated", "\(language) missing for \"\(key)\"")
            #expect(unit?["value"]?.isEmpty == false, "\(language) empty for \"\(key)\"")
            // Placeholders must survive translation (positional forms like %1$@ count as %@).
            let specifiers = { (s: String) in s.matches(of: /%(?:\d+\$)?(lld|@|lf|d)/).map { String($0.1) }.sorted() }
            #expect(specifiers(unit?["value"] ?? "") == specifiers(key), "\(language) placeholders differ for \"\(key)\"")
        }
    }
}
