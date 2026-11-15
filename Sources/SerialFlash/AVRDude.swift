// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Alexey Pazyuk

import Foundation

/// An AVR Arduino board as avrdude needs it described.
public struct AVRBoard: Hashable, Identifiable, Sendable {
    public var name: String
    public var mcu: String
    public var programmer: String
    public var baud: Int
    /// Leonardo/Micro: the bootloader only runs after the port is opened at 1200 baud and closed; the board
    /// then re-enumerates, usually under a DIFFERENT port name. The caller must do that touch (SerialIO),
    /// wait for the new port to appear and pass that one to `AVRDude.flashArguments`.
    public var needs1200bpsTouch: Bool
    public var id: String { name }

    public init(name: String, mcu: String, programmer: String, baud: Int, needs1200bpsTouch: Bool = false) {
        self.name = name
        self.mcu = mcu
        self.programmer = programmer
        self.baud = baud
        self.needs1200bpsTouch = needs1200bpsTouch
    }

    public static let all: [AVRBoard] = [
        AVRBoard(name: "Arduino Uno", mcu: "atmega328p", programmer: "arduino", baud: 115_200),
        AVRBoard(name: "Arduino Nano", mcu: "atmega328p", programmer: "arduino", baud: 115_200),
        AVRBoard(name: "Arduino Nano (old bootloader)", mcu: "atmega328p", programmer: "arduino", baud: 57_600),
        AVRBoard(name: "Arduino Mega 2560", mcu: "atmega2560", programmer: "wiring", baud: 115_200),
        AVRBoard(name: "Arduino Leonardo", mcu: "atmega32u4", programmer: "avr109", baud: 57_600, needs1200bpsTouch: true),
        AVRBoard(name: "Arduino Micro", mcu: "atmega32u4", programmer: "avr109", baud: 57_600, needs1200bpsTouch: true),
        AVRBoard(name: "Arduino Pro Mini (5V, 16 MHz)", mcu: "atmega328p", programmer: "arduino", baud: 57_600),
    ]

    /// Boards to try, in order, when probing an unknown USB-serial adapter for an AVR bootloader
    /// (`AVRDude.signatureArguments`): ATmega328P at 115200 (Uno/Nano), then at 57600 (old Nano bootloader).
    public static let probeCandidates: [AVRBoard] = ["Arduino Uno", "Arduino Nano (old bootloader)"].compactMap { name in
        all.first { $0.name == name }
    }
}

/// Which flashing tool (and for AVR which board) fits a device.
public enum FlashTarget: Hashable, Sendable {
    case esp
    case avr(AVRBoard)

    /// What the USB ID alone tells, nil when it is ambiguous (CH340, CP210x, FTDI, … can sit in front of anything).
    /// Espressif's own VID → esptool; genuine Arduino AVR boards (VID 2341/2A03) → avrdude with that board.
    /// The Nano Every is deliberately absent: it is not programmed through the `arduino` bootloader protocol.
    public static func byUSBID(vendorID: Int?, productID: Int?) -> FlashTarget? {
        guard let vendorID, let productID else { return nil }
        if vendorID == 0x303A { return .esp }
        guard vendorID == 0x2341 || vendorID == 0x2A03 else { return nil }
        let name: String? = switch productID {
        case 0x0043, 0x0001, 0x0243: "Arduino Uno"
        case 0x0042, 0x0010, 0x0242: "Arduino Mega 2560"
        case 0x8036, 0x0036: "Arduino Leonardo"
        case 0x8037, 0x0037: "Arduino Micro"
        default: nil
        }
        return AVRBoard.all.first { $0.name == name }.map(FlashTarget.avr)
    }
}

public enum AVRDude {
    /// Arguments that write an Intel-HEX file to the board's flash through its bootloader (`-D`: no chip erase).
    /// - Parameter config: an `avrdude.conf` to pass via `-C`. Leave nil for a `Tool` from
    ///   `ToolLocator.avrdude`, which already carries `-C` in its `leadingArguments` when needed.
    // ponytail: avrdude splits `-U` on colons, so a hex path containing ":" fails; copy to a temp file if it happens.
    public static func flashArguments(board: AVRBoard, port: String, hex: URL, config: URL? = nil) -> [String] {
        (config.map { ["-C", $0.path] } ?? [])
            + ["-p", board.mcu, "-c", board.programmer, "-P", port, "-b", String(board.baud), "-D", "-U", "flash:w:\(hex.path):i"]
    }

    /// Arguments that only talk to the bootloader and read the device signature (`-n`: write nothing).
    /// Exit status 0 means a bootloader for `board` answered at its baud rate — used to probe what is connected.
    public static func signatureArguments(board: AVRBoard, port: String, config: URL? = nil) -> [String] {
        (config.map { ["-C", $0.path] } ?? [])
            + ["-p", board.mcu, "-c", board.programmer, "-P", port, "-b", String(board.baud), "-n"]
    }
}
