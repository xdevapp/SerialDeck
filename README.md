# SerialDeck

[Русская версия](README.ru.md)

SerialDeck is a native macOS serial monitor, plotter and firmware-flashing front end for Arduino, ESP32, ESP8266 and any other UART device. It shows coloured logs, charts numeric output, sends text or raw bytes, drives DTR/RTS, flashes boards through `esptool` and `avrdude`, and decodes ESP32 crash backtraces — in one window, with no third-party code inside. Swift 6, SwiftUI + AppKit, macOS 14 or later.

![SerialDeck terminal showing a coloured ESP32 log with timestamps, the port and baud pickers in the toolbar, the send bar and the RX/TX counters](docs/images/terminal.png)

## Features

**Connection**
- Port list from IOKit (`/dev/cu.*`) with the USB product name and VID:PID; common USB-serial chips (CH340, CP210x, FTDI, PL2303, …) get a readable name even when the device reports none. Updates on hot-plug.
- Baud rate: standard 300…2 000 000, 74880 (ESP8266 boot log) or any custom value; data bits 5–8; parity; stop bits; flow control none / RTS-CTS / XON-XOFF. Remembered per port.
- Auto-reconnect when the device disappears and comes back.
- DTR / RTS toggles, Send Break, **Reset ESP32**, **ESP32 Bootloader** — for classic auto-reset boards and for chips with the built-in USB-Serial/JTAG port (ESP32-C3/S3/C6/H2).
- Exclusive port access and readable errors (busy, permission denied, no such device).

**Terminal**
- ANSI SGR colours and styles (16 / 256 / truecolor, bold, dim, italic, underline, inverse); other escape sequences are stripped.
- Timestamps in a neutral colour, autoscroll, pause, clear, case-insensitive line filter, native search (⌘F).
- HEX view (offset + hex + ASCII).
- Scrollback limit (10 000 lines by default), adjustable font size.
- Correct UTF-8 across chunk boundaries.

**Sending**
- Input line with line ending none / LF / CR / CRLF, command history (↑ / ↓) kept between launches.
- Escape sequences in text mode (`\n \r \t \0 \\ \xNN`), HEX mode (`DE AD BE EF`, `0xDE,0xAD`).
- Repeat send at an interval, macros (quick buttons), send file, optional local echo.

**Plotter**
- Live chart in the Arduino Serial Plotter format: numbers separated by `,` `;` space or tab, optionally `label:value`.
- Up to 16 series, sliding window (500 points by default), Y axis fitted to the data, legend, export to CSV.

![SerialDeck plotter with several labelled series, the legend below the chart and the CSV export button](docs/images/plotter.png)

**Firmware flashing** (through external tools)
- **Flash Firmware…** runs `esptool` (ESP32 / ESP8266) or `avrdude` (Arduino AVR boards) on the selected port. *Auto* picks the tool from the USB ID or by probing the device.
- ESP: several `.bin` files with editable offsets, baud rate, erase-all option, Chip Info, Erase Flash, Back Up Flash.
- AVR: `.hex` file and a board list (Uno, Nano, Mega 2560, Leonardo, Micro, Pro Mini), including the 1200-baud reset for Leonardo / Micro.
- The session disconnects for the job, shows the tool's output and a progress bar, and reconnects afterwards.

![Flash Firmware sheet with the Auto / ESP / AVR switch, the detected esptool, a firmware file with its offset, and the progress bar](docs/images/flash.png)

**Crash decoding**
- **Decode Crashes with ELF…** resolves ESP32 backtraces (Xtensa) and RISC-V register dumps to function names and source lines with `addr2line` from an installed toolchain, right under the crash line.

![Terminal with an ESP32 backtrace followed by the decoded frames: function names, files and line numbers](docs/images/crash-decoder.png)

**Logging and export**
- Record received data to a file in real time (raw bytes, or timestamped text), save the displayed output, copy.

**App**
- Multiple windows and tabs, each an independent session; menus and keyboard shortcuts; Settings; accessibility labels on every control; light and dark appearance; five UI languages.

## Install

1. Download `SerialDeck-<version>.dmg` from the [Releases page](../../releases/latest).
2. Open it and drag **SerialDeck** to **Applications**.

The app is a universal binary (Apple silicon and Intel) for macOS 14 or later.

### First launch: the Gatekeeper prompt

Current releases are **ad-hoc signed and not notarized by Apple**, so macOS blocks the first launch of a downloaded copy with a message that it cannot check the app for malicious software. To open it:

- **macOS 15 and later:** try to open the app once, then go to **System Settings → Privacy & Security**, scroll down and click **Open Anyway**, and confirm.
- **macOS 14:** right-click the app → **Open** → **Open**.
- Or remove the quarantine flag in Terminal:
  ```sh
  xattr -dr com.apple.quarantine /Applications/SerialDeck.app
  ```

This is needed once per downloaded version. You can check the download against the `.sha256` file attached to the release first; see [Verifying a downloaded build](docs/RELEASING.md#verifying-a-downloaded-build).

### Tools for flashing (optional)

`esptool` and `avrdude` are not bundled. Install the ones you need:

```sh
brew install esptool avrdude
```

SerialDeck also finds the copies that come with the Arduino IDE and PlatformIO, and you can point it at any other copy in **Settings → Tools**. Crash decoding uses `addr2line` from the ESP32 toolchain of PlatformIO or the Arduino IDE.

## Build from source

Requirements: macOS 14+, Xcode 16 or later (Swift 6), [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).

```sh
make build   # generate SerialDeck.xcodeproj and build a Release app into build/
make run     # build and launch
make test    # swift test (core modules) + app tests via xcodebuild
make dist    # universal dmg + zip + checksums in dist/ (see docs/RELEASING.md)
```

`make gen` only regenerates the Xcode project, `make icon` redraws the app icon, `make clean` removes build output. The core modules can be tested on their own with `swift test` — no Xcode project and no hardware needed.

## Quick start

1. Plug in the board with a **data** USB cable.
2. Flash a sketch that prints something:
   ```cpp
   void setup() { Serial.begin(115200); }
   void loop()  { Serial.println(analogRead(A0)); delay(20); }
   ```
3. Close the Arduino IDE Serial Monitor (or any other program holding the port).
4. Start SerialDeck, pick the port in the toolbar, set the baud rate to match `Serial.begin(...)` — 115200 here — and press **Connect** (⌘D).
5. The output appears in the terminal (⌘1); switch to the plotter (⌘2) to see the values as a chart.

### Flashing an ESP32

1. `brew install esptool`.
2. Select the board's port, then **Port → Flash Firmware…** (also in the **Device** menu of the toolbar).
3. Leave the tool on **Auto**. If the USB ID does not identify the board, press **Detect** or choose **ESP (esptool)**.
4. **Add File…** and pick the firmware. A complete image (`*.factory.bin`, merged) goes to offset `0x0`; for separate files check each suggested offset.
5. Press **Flash**. Progress is shown in the sheet, the tool's output in the terminal; the session reconnects when the job is done.

For an Arduino AVR board choose **AVR (avrdude)**, pick the `.hex` file and the board. Details, plotter formats and troubleshooting: [User Guide](docs/USER_GUIDE.md).

## Keyboard shortcuts

| Shortcut | Action |
|---|---|
| ⌘D | Connect / disconnect |
| ⌘K | Clear the output and the plot |
| ⌘F | Find |
| ⌘G / ⇧⌘G | Find next / previous |
| ⌘S | Save output |
| ⇧⌘L | Start / stop logging |
| ⇧⌘R | Reset ESP32 |
| ⌘1 | Terminal |
| ⌘2 | Plotter |
| ⌘T | New tab |
| ⌘N | New window |
| ⌘, | Settings |
| Return | Send the input line |
| ↑ / ↓ | Command history |

## Languages

English (base), Russian, German, Spanish, Simplified Chinese. The app follows the system language.

## Verification status

As of 0.1.0 (2026-11-15):

- **Automated tests** cover the core modules, the session logic, flashing and crash decoding with fake tools, the terminal view and accessibility names — all over pseudo-terminals, without hardware.
- **Checked on real hardware:** an FT232R adapter in loopback (detection, send/receive, colours, UTF-8, plotter); an ESP32-C3 and an ESP32-S3 over their built-in USB-Serial/JTAG port (logs, reset, bootloader entry, auto-reconnect, timestamps, filter, HEX view; on the S3 also Chip Info, a full flash with esptool 5.6 and crash decoding with a real ELF).
- **Not yet checked on hardware:** AVR flashing with avrdude and the Leonardo reset, Detect probing, Erase Flash, Back Up Flash, classic auto-reset boards (CP210x / CH340 with the transistor circuit), non-standard baud rates such as 74880, Send Break. Also unchecked: the light appearance, the Settings window, the notarized release path and both GitHub workflows.

Full list: [Verification status](docs/ARCHITECTURE.md#verification-status).

## Not included

- No built-in flasher: flashing needs an installed `esptool` / `avrdude`.
- ESP8266 stack dumps are not decoded.
- No full VT100 emulation (cursor movement, full-screen programs).
- No network ports (TCP / Telnet / RFC 2217), no BLE, no scripting.
- No Mac App Store build; the app is not sandboxed.

## Project layout

```
Package.swift            SwiftPM package SerialKit (pure logic, tested with `swift test`)
Sources/SerialIO/        serial port (termios/POSIX), port discovery (IOKit)
Sources/SerialText/      ANSI parser, UTF-8 decoder, HEX, plot parser, history, line endings
Sources/SerialFlash/     esptool / avrdude / addr2line: tool lookup, arguments, progress, runner
Tests/                   tests for the three modules (pty-based, no hardware)
App/                     SwiftUI app SerialDeck (+ Localizable.xcstrings, Assets.xcassets)
AppTests/                session, flashing, terminal view, accessibility and localisation tests
project.yml              XcodeGen spec → SerialDeck.xcodeproj (not committed)
Makefile                 gen / build / test / run / dist / icon / clean
scripts/                 release.sh (build, sign, package), changelog-notes.sh, icon generator
.github/workflows/       ci.yml (tests + build), release.yml (GitHub Release on v* tags)
docs/                    USER_GUIDE (en, ru), ARCHITECTURE, RELEASING, PLAN (original plan, Russian)
CONTRIBUTING.md  SECURITY.md  CHANGELOG.md  LICENSE
```

## Documentation

- [User Guide](docs/USER_GUIDE.md) · [Руководство пользователя](docs/USER_GUIDE.ru.md)
- [Architecture](docs/ARCHITECTURE.md)
- [Releasing](docs/RELEASING.md)
- [Changelog](CHANGELOG.md)

## Contributing

Bug reports, fixes and translations are welcome — see [CONTRIBUTING.md](CONTRIBUTING.md). Security issues: [SECURITY.md](SECURITY.md).

## Licence

Copyright © 2026 Alexey Pazyuk.

SerialDeck is free software: you can redistribute it and/or modify it under the terms of the GNU General Public License as published by the Free Software Foundation, either version 3 of the License, or (at your option) any later version (**GPL-3.0-or-later**). It is distributed without any warranty. See [LICENSE](LICENSE).

`esptool`, `avrdude` and `addr2line` are separate programs with their own licences. SerialDeck does not include or link them; it runs the copies installed on your Mac as external processes.
