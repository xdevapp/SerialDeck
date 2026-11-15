// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Alexey Pazyuk

import Foundation
import Testing
import SerialText

private func style(_ configure: (inout TextStyle) -> Void) -> TextStyle {
    var s = TextStyle()
    configure(&s)
    return s
}

@Suite struct ANSIParserTests {
    @Test func plainTextIsOneRun() {
        var p = ANSIParser()
        #expect(p.parse("hello\tworld\n") == [StyledRun(text: "hello\tworld\n", style: TextStyle())])
        #expect(p.parse("").isEmpty)
    }

    @Test func espIdfLogLine() {
        var p = ANSIParser()
        let runs = p.parse("\u{1B}[0;32mI (123) tag: msg\u{1B}[0m\r\nnext")
        #expect(runs == [
            StyledRun(text: "I (123) tag: msg", style: style { $0.foreground = .standard(2) }),
            StyledRun(text: "\nnext", style: TextStyle()),
        ])
    }

    @Test(arguments: [
        ("1", style { $0.bold = true }),
        ("2", style { $0.dim = true }),
        ("3", style { $0.italic = true }),
        ("4", style { $0.underline = true }),
        ("7", style { $0.inverse = true }),
        ("1;2;3;4;7;22;23;24;27", TextStyle()),
        ("31", style { $0.foreground = .standard(1) }),
        ("97", style { $0.foreground = .standard(15) }),
        ("44", style { $0.background = .standard(4) }),
        ("100", style { $0.background = .standard(8) }),
        ("31;44;39;49", TextStyle()),
        ("38;5;200", style { $0.foreground = .palette(200) }),
        ("48;5;17", style { $0.background = .palette(17) }),
        ("38;2;1;2;3", style { $0.foreground = .rgb(1, 2, 3) }),
        ("48;2;255;0;128;1", style { $0.background = .rgb(255, 0, 128); $0.bold = true }),
        ("1;31;0", TextStyle()),
        ("1;", TextStyle()),
        ("38;5", TextStyle()),
    ])
    func sgr(params: String, expected: TextStyle) {
        var p = ANSIParser()
        #expect(p.parse("\u{1B}[\(params)mx") == [StyledRun(text: "x", style: expected)])
    }

    @Test func emptySGRResetsAndStylePersistsAcrossCalls() {
        var p = ANSIParser()
        #expect(p.parse("\u{1B}[1;31m").isEmpty)
        #expect(p.parse("a") == [StyledRun(text: "a", style: style { $0.bold = true; $0.foreground = .standard(1) })])
        #expect(p.parse("\u{1B}[mb") == [StyledRun(text: "b", style: TextStyle())])
    }

    @Test func escapeSplitAtEveryPosition() {
        let input = "a\u{1B}[38;5;200mb\u{1B}]0;title\u{1B}\\c\u{1B}[0m\r\nd"
        var whole = ANSIParser()
        let expected = whole.parse(input)
        #expect(expected == [
            StyledRun(text: "a", style: TextStyle()),
            StyledRun(text: "bc", style: style { $0.foreground = .palette(200) }),
            StyledRun(text: "\nd", style: TextStyle()),
        ])
        let scalars = Array(input.unicodeScalars)
        for cut in 1..<scalars.count {
            var p = ANSIParser()
            var head = String.UnicodeScalarView(), rest = String.UnicodeScalarView()
            head.append(contentsOf: scalars[..<cut])
            rest.append(contentsOf: scalars[cut...])
            let runs = p.parse(String(head)) + p.parse(String(rest))
            #expect(runs.map(\.text).joined() == "abc\nd", "cut at \(cut)")
            #expect(runs.allSatisfy { !$0.text.isEmpty })
            #expect(runs.last?.style == TextStyle())
            #expect(runs.first { $0.text.contains("b") }?.style.foreground == .palette(200))
        }
    }

    @Test(arguments: [
        ("a\u{1B}[2Jb\u{1B}[?25lc\u{1B}[10;20Hd", "abcd"),  // non-SGR CSI
        ("a\u{1B}]0;title\u{07}b", "ab"),                    // OSC + BEL
        ("a\u{1B}]0;title\u{1B}\\b", "ab"),                  // OSC + ST
        ("a\u{1B}cb\u{1B}7c\u{1B}(Bd", "abcd"),              // short escapes
        ("a\u{07}b\u{08}c\u{00}d\u{7F}e", "abcde"),          // control characters
        ("a\rb\r\nc\n\td", "ab\nc\n\td"),                    // CR handling
        ("a\u{1B}[?1mb", "ab"),
    ])
    func stripping(input: String, expected: String) {
        var p = ANSIParser()
        #expect(p.parse(input) == [StyledRun(text: expected, style: TextStyle())])
    }

    @Test func crlfSplitAcrossChunks() {
        var p = ANSIParser()
        #expect((p.parse("a\r") + p.parse("\nb")).map(\.text).joined() == "a\nb")
    }
}

@Suite struct UTF8StreamDecoderTests {
    @Test func splitAtEveryByte() {
        let text = "aé€😀я\n"
        let bytes = Array(text.utf8)
        for cut in 0...bytes.count {
            var d = UTF8StreamDecoder()
            #expect(d.decode(Data(bytes[..<cut])) + d.decode(Data(bytes[cut...])) == text, "cut at \(cut)")
        }
        var d = UTF8StreamDecoder()
        #expect(bytes.map { d.decode(Data([$0])) }.joined() == text)
    }

    @Test func invalidBytesBecomeReplacementCharacter() {
        var d = UTF8StreamDecoder()
        #expect(d.decode(Data([0x61, 0xFF, 0x62, 0x80, 0x63])) == "a\u{FFFD}b\u{FFFD}c")
        // Truncated lead byte followed by ASCII in the next chunk.
        #expect(d.decode(Data([0x61, 0xE2])) == "a")
        #expect(d.decode(Data([0x62])) == "\u{FFFD}b")
        #expect(d.decode(Data()) == "")
    }

    @Test func worksOnDataSlice() {
        var d = UTF8StreamDecoder()
        #expect(d.decode(Data("xxhi".utf8).dropFirst(2)) == "hi")
    }
}

@Suite struct LineAssemblerTests {
    @Test func terminatorsAndPending() {
        var a = LineAssembler()
        #expect(a.feed("one\ntwo\r\nthree\rfour") == ["one", "two", "three"])
        #expect(a.pending == "four")
        #expect(a.feed("!\n\n") == ["four!", ""])
        #expect(a.pending == "")
    }

    @Test func crlfSplitAcrossFeeds() {
        var a = LineAssembler()
        #expect(a.feed("a\r") == ["a"])
        #expect(a.feed("\nb\r") == ["b"])
        #expect(a.feed("\n\nc") == [""])
        #expect(a.pending == "c")
    }
}

@Suite struct LinePrefixerTests {
    @Test func prefixesEveryLineLazily() {
        var p = LinePrefixer()
        var calls = 0
        let prefix = { () -> String in calls += 1; return "[\(calls)] " }
        #expect(p.apply("", prefix: prefix) == "")
        #expect(p.apply("a\nb", prefix: prefix) == "[1] a\n[2] b")
        #expect(p.apply("c\n", prefix: prefix) == "c\n")   // same line: no new prefix, none after the newline
        #expect(calls == 2)
        #expect(p.apply("\r\n\nd", prefix: prefix) == "[3] \r\n[4] \n[5] d")
        #expect(calls == 5)
    }
}

@Suite struct HexTests {
    @Test func dump() {
        let pad = String(repeating: " ", count: 9)
        #expect(HexFormatter.dump(Data([0x48, 0x69, 0x00, 0xFF, 0x41]), bytesPerRow: 4)
            == "00000000  48 69 00 FF  |Hi..|\n00000004  41\(pad)  |A|\n")
        #expect(HexFormatter.dump(Data("0123456789abcdef".utf8), offset: 0x1F0)
            == "000001F0  30 31 32 33 34 35 36 37 38 39 61 62 63 64 65 66  |0123456789abcdef|\n")
        #expect(HexFormatter.dump(Data()) == "")
        #expect(HexFormatter.dump(Data([0, 0x41, 0x42]).dropFirst(), bytesPerRow: 2) == "00000000  41 42  |AB|\n")
    }

    @Test(arguments: [
        ("DE AD BE EF", [0xDE, 0xAD, 0xBE, 0xEF]),
        ("deadbeef", [0xDE, 0xAD, 0xBE, 0xEF]),
        ("0xDE,0xAD", [0xDE, 0xAD]),
        ("0XDE; ad,\t0xBEEF\n01", [0xDE, 0xAD, 0xBE, 0xEF, 0x01]),
        ("", []),
        ("  \n", []),
    ] as [(String, [UInt8])])
    func parse(text: String, expected: [UInt8]) throws {
        #expect(try HexFormatter.parse(text) == Data(expected))
    }

    @Test(arguments: [("DE A", "A"), ("xyz", "xyz"), ("0x", "0x"), ("12 0xG1", "0xG1"), ("abc", "abc")])
    func parseErrors(text: String, token: String) {
        #expect(throws: HexError.invalid(token)) { try HexFormatter.parse(text) }
    }

    @Test(arguments: [
        (LineEnding.none, []), (.lf, [0x0A]), (.cr, [0x0D]), (.crlf, [0x0D, 0x0A]),
    ] as [(LineEnding, [UInt8])])
    func lineEnding(ending: LineEnding, expected: [UInt8]) {
        #expect(ending.data == Data(expected))
    }

    @Test(arguments: [
        ("AT\\r\\n", Array("AT\r\n".utf8)),
        ("a\\tb\\0c\\\\d", [0x61, 0x09, 0x62, 0x00, 0x63, 0x5C, 0x64]),
        ("\\x41\\xff\\x0A", [0x41, 0xFF, 0x0A]),
        ("\\q\\x4\\xZZ", Array("\\q\\x4\\xZZ".utf8)),   // unknown / malformed stay literal
        ("end\\", Array("end\\".utf8)),
        ("\\\\n", Array("\\n".utf8)),
        ("привет", Array("привет".utf8)),
        ("", []),
    ] as [(String, [UInt8])])
    func escapeDecoder(text: String, expected: [UInt8]) {
        #expect(EscapeDecoder.decode(text) == Data(expected))
    }
}

@Suite struct PlotParserTests {
    @Test(arguments: [
        ("1,2,3", [1, 2, 3]),
        ("1;2;3", [1, 2, 3]),
        ("1 2\t3", [1, 2, 3]),
        ("  1,  2 ;3 \r", [1, 2, 3]),
        ("-1.5,+2,1e3,2.5E-1,.5", [-1.5, 2, 1000, 0.25, 0.5]),
        ("42", [42]),
    ] as [(String, [Double])])
    func numbers(line: String, expected: [Double]) {
        #expect(PlotParser.parse(line) == expected.map { PlotValue(label: nil, value: $0) })
    }

    @Test func labels() {
        #expect(PlotParser.parse("temp:21.5,hum:40 7") == [
            PlotValue(label: "temp", value: 21.5), PlotValue(label: "hum", value: 40), PlotValue(label: nil, value: 7),
        ])
    }

    @Test(arguments: [
        "", "   ", ",", "hello", "1,abc,3", "I (123) tag: msg", "nan", "inf", "-inf", "1,nan", "0x10",
        "temp:", ":5", "a:b", "12:30:45", "1e999", "1.2.3", "-",
    ])
    func rejected(line: String) {
        #expect(PlotParser.parse(line) == nil)
    }
}

@Suite struct SendHistoryTests {
    @Test func addRules() {
        var h = SendHistory(limit: 3)
        for s in ["a", "", "a", "b", "a", "c", "d"] { h.add(s) }
        #expect(h.items == ["a", "c", "d"])   // a, b, a, c, d → oldest two dropped
    }

    @Test func navigation() {
        var h = SendHistory()
        #expect(h.previous() == nil)
        #expect(h.next() == nil)
        for s in ["a", "b", "c"] { h.add(s) }
        #expect(h.next() == nil)
        #expect(h.previous() == "c")
        #expect(h.previous() == "b")
        #expect(h.previous() == "a")
        #expect(h.previous() == "a")   // stays on the oldest
        #expect(h.next() == "b")
        #expect(h.next() == "c")
        #expect(h.next() == "")        // past the newest
        #expect(h.previous() == "c")
        #expect(h.previous() == "b")
        h.add("d")                     // resets the cursor
        #expect(h.previous() == "d")
    }

    @Test func codableRoundTrip() throws {
        var h = SendHistory(limit: 2)
        h.add("a"); h.add("b")
        _ = h.previous()
        var copy = try JSONDecoder().decode(SendHistory.self, from: JSONEncoder().encode(h))
        #expect(copy.items == ["a", "b"])
        #expect(copy.previous() == "b")   // cursor is not persisted
        copy.add("c")
        #expect(copy.items == ["b", "c"]) // limit is
    }
}
