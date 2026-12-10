# Changelog

All notable changes to this project are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [0.1.0] - 2026-11-15

First release: a native macOS serial monitor, plotter and firmware-flashing front end for Arduino, ESP32, ESP8266 and other UART devices.

### Added

**Connection**
- Port list from IOKit (`/dev/cu.*`) with USB product name and VID:PID, updated on hot-plug; readable names for common USB-serial chips (CH340, CH9102, CP210x, FTDI, PL2303, Espressif USB JTAG/serial) and Arduino boards.
- Port settings: standard baud rates 300…2 000 000, 74880 and custom values; data bits 5–8; parity none/even/odd; stop bits 1/2; flow control none / RTS-CTS / XON-XOFF. Remembered per port and applied on the fly.
- Exclusive port access and readable errors for busy, permission-denied and missing ports.
- Auto-reconnect when the device disappears and comes back under the same path.
- Manual DTR / RTS control, Send Break, Reset ESP32 and ESP32 Bootloader.
- Support for the built-in USB-Serial/JTAG port of ESP32-C3/S3/C6/H2: its own bootloader-entry sequence, and DTR/RTS released right after connecting so that reopening the port cannot push the chip into download mode; flashing ends with a watchdog reset (esptool 5+) so the firmware starts even when download mode was entered with the BOOT button.

**Terminal**
- ANSI SGR colours and styles (16 / 256 / truecolor, bold, dim, italic, underline, inverse); other escape sequences are stripped.
- Timestamps drawn in a neutral colour, autoscroll, pause, clear, native search, case-insensitive line filter, scrollback limit, adjustable font size.
- HEX view of received data.
- Chunk-safe UTF-8 decoding with U+FFFD for invalid bytes.

**Sending**
- Selectable line ending (none / LF / CR / CRLF), command history kept between launches, escape sequences (`\n \r \t \0 \\ \xNN`), HEX input.
- Repeat send at an interval in milliseconds.
- Macros, send file, optional local echo.

**Plotter**
- Arduino Serial Plotter format (`,` `;` space or tab separators, optional `label:value`), up to 16 series, sliding window, legend.
- Y axis fitted to the data.
- Export Plot as CSV.

**Firmware flashing and crash decoding**
- Flash Firmware sheet that runs an installed `esptool` or `avrdude` on the selected port, with the tool's output in the terminal, a progress bar and Cancel. The session disconnects for the job and reconnects afterwards; the sheet's settings are remembered per port.
- Auto mode: tool chosen by USB ID (Espressif devices → esptool; genuine Arduino Uno / Mega 2560 / Leonardo / Micro → avrdude with the board preselected), or by a Detect probe for generic adapters.
- ESP: several `.bin` files with editable, suggested offsets; transfer baud rate; erase-all option; Chip Info; Erase Flash; Back Up Flash. Works with esptool 4.x and 5.x.
- AVR: `.hex` file and a board list (Uno, Nano, Nano with old bootloader, Mega 2560, Leonardo, Micro, Pro Mini), with the 1200-baud bootloader reset for Leonardo / Micro.
- Tools are found in Homebrew, Arduino IDE and PlatformIO locations, or set by path in Settings → Tools. A hint is shown when esptool cannot reach the chip.
- Decode Crashes with ELF: ESP32 backtraces (Xtensa) and RISC-V register dumps are resolved with `addr2line` from an installed toolchain and printed after the crash line.

**Logging and export**
- Real-time logging of received data to a file (raw bytes, or timestamped text when timestamps are on), saving the displayed output, copying.

**App**
- Multiple windows and tabs with independent sessions, menus and keyboard shortcuts, Settings window (General, Macros, Tools), status bar with RX / TX counters, light and dark appearance.
- Accessibility labels on all controls.
- Localisation: English, Russian, German, Spanish, Simplified Chinese.
- App icon; universal (Apple silicon + Intel) build with Hardened Runtime, distributed as a `.dmg` through GitHub Releases.

**Project**
- `SERIALDESK_EXTRA_PORTS` environment variable for testing against pseudo-terminals without hardware.
- Documentation: README and User Guide in English and Russian, architecture notes, release procedure, contributing guide, security policy.
- GitHub Actions workflows for CI and for releases on `v*` tags; `make dist` for a local release build.

### Known issues

- Releases are ad-hoc signed and not notarized, so Gatekeeper blocks the first launch; see "First launch" in the README.
- `esptool`, `avrdude` and `addr2line` are not bundled and must be installed separately.
- Not yet verified on real hardware: AVR flashing with avrdude, Detect probing, Erase Flash, Back Up Flash, classic auto-reset ESP boards (CP210x / CH340), non-standard baud rates and Send Break. See "Verification status" in docs/ARCHITECTURE.md.
