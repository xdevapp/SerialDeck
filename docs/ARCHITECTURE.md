# SerialDeck Architecture

[README](../README.md) · [User Guide](USER_GUIDE.md) · [Releasing](RELEASING.md) · [Contributing](../CONTRIBUTING.md)

Contents: [Modules](#modules) · [Data flow](#data-flow) · [Flashing and crash decoding](#flashing-and-crash-decoding) · [ESP32 control lines and USB-Serial/JTAG](#esp32-control-lines-and-usb-serialjtag) · [Threading model](#threading-model) · [Public API: SerialIO](#public-api-serialio) · [Public API: SerialText](#public-api-serialtext) · [Public API: SerialFlash](#public-api-serialflash) · [Testing without hardware](#testing-without-hardware) · [Adding a UI language](#adding-a-ui-language) · [Packaging and signing](#packaging-and-signing) · [Verification status](#verification-status) · [Known limitations](#known-limitations)

## Modules

| Module | Location | Responsibility | Depends on |
|---|---|---|---|
| `SerialIO` | `Sources/SerialIO/` | Opening and configuring a serial port (POSIX / termios / ioctl), reading, writing, modem lines, ESP32 reset sequences; port discovery through IOKit | Foundation, IOKit |
| `SerialText` | `Sources/SerialText/` | Pure text and byte processing: UTF-8 stream decoding, ANSI parsing, line assembly, timestamp prefixing, HEX dump/parse, escape decoding, plot line parsing, send history | Foundation |
| `SerialFlash` | `Sources/SerialFlash/` | Everything about external tools except the UI: locating `esptool`, `avrdude` and `addr2line`, building their arguments, parsing their output and progress, running them as child processes | Foundation |
| `SerialDeck` app | `App/` | SwiftUI + AppKit user interface, the per-window `Session`, settings, localisation (`Localizable.xcstrings`), app icon | all three |

The three libraries are products of the SwiftPM package **SerialKit** (`Package.swift`). They do not depend on each other or on any UI framework, and are tested with plain `swift test`. The app target is described by `project.yml`; XcodeGen turns it into `SerialDeck.xcodeproj`, which is not committed. The app links SerialKit statically as a local package.

App sources:

| File | Contents |
|---|---|
| `Session.swift` | `Session` — the per-window model and all serial logic; `Pref` (UserDefaults keys); `Macro`; `USBChips` (friendly names by VID:PID) |
| `Flashing.swift` | Everything that launches external tools: `FlashJob`, `FlashSettings`, `FlashState`, the `Session` extension that runs jobs and decodes crashes, `FlashSheet`, `FlashMenuItems`, `ToolSettings` |
| `ContentView.swift` | Toolbar, display bar, error banner, status bar, file panels |
| `TerminalView.swift` | `NSTextView` wrapper and ANSI colour mapping |
| `PlotterView.swift` | Swift Charts plot |
| `SendBar.swift` | Input field, line ending, send mode, repeat, macros |
| `SettingsView.swift` | Settings window: General, Macros (Tools is in `Flashing.swift`) |
| `SerialDeckApp.swift` | Scenes and menu commands |

There are no third-party dependencies. `esptool`, `avrdude` and `addr2line` are not bundled or linked; they are separate programs found on the user's Mac and run as child processes.

## Data flow

```
                    SerialPort.bytes  (AsyncStream<Data>)
                              │  chunk
                              ▼
                 Session.receive  (@MainActor, @Observable)
                              │
        ┌─────────────────────┼───────────────────────────┐
        │ raw bytes           │                           │
        ▼                     ▼                           │
   HEX buffer          UTF8StreamDecoder                  │
   (HexFormatter.dump)        │                           │
                        hard wrap at 4096                 │
                              │                           │
          ┌───────────────────┼──────────────────┐        │
          ▼                   ▼                  ▼        ▼
    LineAssembler        timestamp           LinePrefixer → log file
          │              (one per chunk)     (if timestamps;  (else the
     ┌────┴─────┐             │               same stamp)     raw chunk)
     ▼          ▼             ▼
 PlotParser  BacktraceParser  ANSIParser
     │          │             │
     ▼          ▼             ▼
 plot series  addr2line ──► line model (completed lines + unfinished one)
     │        (async note)    │
     ▼                        ▼   flush, at most every 33 ms
 PlotterView            TerminalView (NSTextView)
```

All app-side names below are in `App/Session.swift` unless noted.

- **Receive.** `Session` consumes `SerialPort.bytes` in a task on the main actor. Each chunk is appended to the raw buffer for the HEX view, decoded with `UTF8StreamDecoder`, and hard-wrapped: a newline is inserted into any line longer than `Session.maxLineLength` (4096) so one endless line cannot stall text layout.
- **Plot.** The wrapped text goes through `LineAssembler`; each completed line is offered to `PlotParser`. Values are appended to series named by label, or `Channel N` by position; at most `Session.maxPlotSeries` (16) series exist, each trimmed to the plot window. Nothing is plotted while paused. The plot sees the text before timestamps are added. `Session.plotDomain` computes the Y range (min…max with 5 % padding); `plotCSV` renders the window as CSV.
- **Crash lines.** If any port has an ELF configured, each completed line is also passed to `decodeBacktrace` (see [Flashing and crash decoding](#flashing-and-crash-decoding)).
- **Timestamps.** One timestamp string (`HH:mm:ss.SSS `) is taken per received chunk and used for every line that starts in that chunk, both on screen and in the log file, so the two always agree. On screen it is inserted as its own run in a neutral (dim) style, independent of the device's current ANSI style.
- **Terminal.** `ANSIParser` turns the text into `[StyledRun]`, which is split into the line model: completed lines (trimmed to the scrollback limit) plus the unfinished last line.
- **Notes.** `insertNote` adds app-generated lines — tool output (dim), decoded crash frames (magenta) — as completed lines above the device's unfinished line. They go through a separate throw-away `ANSIParser`, so they cannot disturb the device's ANSI state. They are not logged, plotted or added to the HEX buffer, and they trigger a full reload of the view.
- **Flush.** Updates reach the UI at most every `Session.flushInterval` (33 ms, about 30 Hz): byte counters, plot series, and the terminal. The terminal view (`App/TerminalView.swift`) gets either an incremental update (styled runs to append; in HEX view, the incomplete last dump row is cut and redrawn so rows stay 16 bytes wide) or a full reload — after a change of filter, HEX switch, font size, clear, a note, or resume from pause. The view trims its own text storage to the scrollback limit with 10 % slack.
- **Filter.** With a filter set, only completed lines containing the text (case-insensitive) are shown; the unfinished line is not.
- **Pause.** The model keeps filling; nothing is sent to the view until resume, which triggers a full reload.
- **Log.** With timestamps off the log file receives each raw chunk unchanged. With timestamps on it receives the decoded, wrapped text with the chunk's timestamp at each line start (through `LinePrefixer`; ANSI sequences still present). Sent data, local echo and notes are never logged.
- **HEX buffer.** Raw bytes are trimmed in multiples of 16 once they exceed twice *scrollback × 16*, down to *scrollback × 16*.
- **Send.** Text mode: `EscapeDecoder.decode(text) + lineEnding.data`. HEX mode: `HexFormatter.parse(text)` with no line ending. Macros always use the text path. Send File passes the file's bytes unchanged. A successfully queued input line is added to `SendHistory`, which is stored in `UserDefaults` and shared by all sessions. With local echo on, the sent bytes are also fed into the terminal pipeline (not into the HEX buffer or the log).
- **Repeat send.** `startRepeat` computes the payload once, sends it through `send` (so it enters the history once) and then rewrites the same bytes every `repeatDelay` (the typed interval, at least 10 ms) from a task, until `stopRepeat`, a disconnect or a write error.
- **Discovery.** Each session iterates `PortDiscovery.updates()` for its port picker and remembers the last known `PortInfo` per path, so the VID:PID is still available while a device is momentarily gone. Auto-reconnect does not use discovery: after the stream ends unexpectedly, the session probes the device path with `FileManager.fileExists` every `reconnectInterval` (0.5 s) and tries to open a fresh `SerialPort` when it exists.
- **Port names.** `USBChips.displayName` keeps a meaningful USB product name and substitutes a chip name from its VID:PID table when the product name is empty, derived from the device node, or a stock placeholder ("USB Serial", "USB2.0-Ser!" …).
- **Preferences.** `UserDefaults` keys are listed in `enum Pref`. Stored per device path: port settings, flash-sheet settings, crash ELF. Global: font size, scrollback, plot window, auto-reconnect, local echo, default line ending, default timestamps, macros, send history, custom tool paths, last used port.

## Flashing and crash decoding

All of this is in `App/Flashing.swift`, on top of `SerialFlash`.

### A flash job

`Session.startFlash(_ job: FlashJob)` handles `espWrite`, `espErase`, `espChipInfo`, `espBackup`, `avrWrite` and `detect`:

1. Remember whether the session was connected and call `disconnect()`. From here nothing in the session touches the port (no reconnect probing), so the tool has it to itself.
2. Locate the tool with `session.tools` (`ToolLocator`), passing the custom path from Settings as the override. A missing tool is a failure with an install hint.
3. For esptool jobs, run `esptool version` once and derive `legacyCommandNames` (major version below 5).
4. Run the tool through `FlashRunner.run`. The command line is echoed as a note (`$ …`). Output chunks are hopped to the main queue in arrival order and fed to
   - `ProgressParser` → `FlashState.progress` (0…1 per phase),
   - a line splitter that collapses `\r` progress rewrites to their final state, inserts each completed line as a dim note and publishes the latest line as `FlashState.phase`,
   - `ESPTool.isConnectFailure` → a flag that later adds the "hold BOOT, tap RESET" hint.
5. Set `FlashState.status` to `.succeeded` or `.failed(message)` (non-zero exit status, launch failure, or "Cancelled").
6. If the session was connected, `reconnectAfterTool()`: try to open at once and, if the device is still rebooting or re-enumerating, fall into the same waiting loop as auto-reconnect.

Job specifics:

- **`espBackup`** first runs chip info, converts the reported flash size ("16MB") to bytes with `Session.flashBytes`, then runs `read-flash 0 <size>`.
- **`avrWrite`** for boards with `needs1200bpsTouch` first calls `touch1200`: open the port at 1200 baud, close it, then poll `PortDiscovery.ports()` for up to 5 s and take the first new port (or the original one once it has gone and come back).
- **`detect`** runs esptool chip info; on success the target is ESP. Otherwise it runs `avrdude … -n` (signature read only) for each `AVRBoard.probeCandidates` entry. The result is published as `FlashState.detected` / `.detection`, and the sheet applies it while in Auto mode.
- **Cancel** cancels the job's task; `FlashRunner` sends SIGTERM to the tool.

`FlashSheet` owns the form state (`FlashSettings`: mode, segments with offsets as typed, baud, erase-all, hex path, board), loads it for the selected port and saves every change. Auto mode first asks `FlashTarget.byUSBID`; only when that returns nil is the Detect button offered. Offsets for added files come from `ESPTool.suggestedOffset(forFileNamed:)` with the chip unknown, and are validated with `ESPTool.parseOffset` when Flash is pressed. `ToolInfo.detect` runs each tool once (`esptool version`, `avrdude -?`) to prove that it launches and to show its version — a tool that exists but cannot start (wrong CPU architecture) is reported as broken rather than found.

### Crash decoding

`Session.decodeBacktrace(_ line:)` is called for every completed device line while any ELF is configured:

1. `BacktraceParser.addresses(in:)` returns the code addresses, or nil for ordinary lines.
2. The toolchain order follows the line format: `Backtrace:` → Xtensa first, otherwise RISC-V first; the other architecture's `addr2line` is the fallback.
3. In a background task, `addr2line -pfiaC -e <elf> <addresses>` runs through `FlashRunner`; `BacktraceParser.cleanOutput` drops unresolved frames; the rest is inserted as an indented magenta note.
4. If no `addr2line` is installed, the banner says so once per ELF selection.

The ELF path is stored per port (`Pref.crashELF`).

## ESP32 control lines and USB-Serial/JTAG

Two different pieces of hardware sit behind "DTR" and "RTS":

- **Classic boards** (CP210x / CH340 / FTDI plus two transistors): RTS asserted pulls EN low, DTR asserted pulls GPIO0 low. `SerialPort.resetESP32()` and `enterESP32Bootloader()` implement esptool's classic reset with 100 ms / 50 ms holds.
- **Built-in USB-Serial/JTAG** (ESP32-C3/S3/C6/H2, VID `303A` PID `1001`): no transistors; the chip's USB peripheral interprets the line states itself. `enterESP32Bootloader(usbJTAG: true)` implements esptool's "USB-JTAG-Serial reset" sequence, which passes through (DTR 1, RTS 1) rather than (0, 0).

`Session.isUSBJTAG` selects the sequence from the selected port's VID:PID. In addition, right after opening such a port the session releases RTS and then DTR. The driver asserts both on open; left asserted, a later close or reopen can drop the chip into download mode (observed on an ESP32-S3: silent after reconnect). RTS is released first so the lines never pass through the reset state (DTR 0, RTS 1).

The `dtr` / `rts` values shown in the UI are what the session last set — `true` after open, `false` after the release above or after a reset sequence. The line state is never read back from the driver.

## Threading model

**`SerialPort`** is a `final class` marked `@unchecked Sendable`; it does its own locking.

- One `NSLock` guards the file descriptor, the settings and the dispatch source. Every syscall on the descriptor runs under that lock, so the descriptor can never be closed (and its number reused) in the middle of a call.
- Reading happens on a private serial `DispatchQueue` (`SerialPort.read`) through a `DispatchSourceRead`. The handler reads up to 16 KiB and yields it into the `AsyncStream` continuation. The stream uses the default unbounded buffering, so a slow consumer accumulates memory rather than losing data.
- The descriptor is opened `O_NONBLOCK`. It is closed only in the dispatch source's cancel handler, after the source is fully cancelled.
- `write(_:)` is synchronous and blocks the calling thread until everything is written. When the output buffer is full (`EAGAIN`) it waits in `poll` **outside** the lock in 100 ms slices and re-checks that the port is still open, so `close()` from another thread ends a stuck write with `SerialError.notOpen`.
- `close()` may be called from any thread, any number of times. It finishes `bytes`. Unsent output is discarded rather than drained, so closing a dead device cannot hang.
- When the device disappears (`read` returns 0 or an error other than `EAGAIN`/`EINTR`), the read handler calls `close()` itself; the consumer sees the stream end.
- `resetESP32()` and `enterESP32Bootloader()` are `async` only because they sleep between line changes; each line change takes the lock briefly.
- `sendBreak()` uses `tcsendbreak`, which holds the lock for the duration of the break (about 0.4 s).

**`PortDiscovery.updates`** runs an unstructured `Task` that polls `ports()` at the given interval and yields only when the list changed. The task is cancelled when the stream's consumer goes away.

**`SerialText`** types are `Sendable` value types (or caseless enums with static functions) with no shared state and no synchronisation. The stateful ones are meant to be owned by one session and mutated from one place.

**`FlashRunner.run`** is an `async` function around `Process`.

- stdout and stderr share one pipe; the `readabilityHandler` delivers chunks to `onOutput` on Foundation's background queue, in order. A multi-byte UTF-8 character split at a chunk end is held back for the next chunk.
- The call returns only when **both** the pipe has reached EOF and the termination handler has fired, whichever comes last, guarded by a lock. (Waiting for the exit from inside the EOF handler used to hang occasionally; `FlashRunnerStressTests` is the regression test.)
- Cancelling the calling task terminates the process (SIGTERM); the call then returns the non-zero status. It throws only when the tool cannot be launched.
- The child gets `PATH` extended with the Homebrew directories and `PYTHONUNBUFFERED=1`, without which esptool's progress arrives in one block at the end.

**App.** `Session` and `FlashState` are `@MainActor` and `@Observable`; one pair per window or tab.

- The whole receive pipeline (decode, wrap, plot parsing, ANSI parsing, logging) runs on the main actor, one hop per chunk of at most 16 KiB, with a `Task.yield()` between chunks so UI events get in during a fast stream. `TerminalViewTests.fastStreamStaysBoundedAndResponsive` pushes about 4 MB through this path and asserts that the main thread is never blocked for 500 ms.
- Writes go through a private serial `DispatchQueue` (`Session.write`), which keeps the blocking `SerialPort.write` off the main thread and preserves order. `sendBreak()` uses the same queue because `tcsendbreak` blocks.
- `SerialPort.open()` is called on the main thread (normally milliseconds, since the descriptor is opened non-blocking).
- The log file is written synchronously on the main actor.
- Tool output is forwarded with `DispatchQueue.main.async` rather than separate tasks, because the main queue preserves chunk order. After the tool exits, one more main-queue hop lets queued chunks land before the status is set.

## Public API: SerialIO

### Discovery

```swift
public struct PortInfo: Identifiable, Hashable, Sendable {
    public let path: String            // "/dev/cu.usbserial-0001"; also the id
    public let name: String            // USB product name, else the last path component without "cu."
    public let vendorID: Int?, productID: Int?
    public let serialNumber: String?
    public init(path: String, name: String, vendorID: Int? = nil, productID: Int? = nil, serialNumber: String? = nil)
}

public enum PortDiscovery {
    public static func ports() -> [PortInfo]
    public static func updates(interval: Duration = .seconds(1)) -> AsyncStream<[PortInfo]>
}
```

- `ports()` enumerates `IOSerialBSDClient` services, takes each callout device (`/dev/cu.*`) and looks up `USB Product Name`, `idVendor`, `idProduct` and `USB Serial Number` on the service's parents. It then adds every existing path from the `SERIALDECK_EXTRA_PORTS` environment variable (comma-separated, duplicates skipped). The result is sorted by path.
- `updates()` yields the current list immediately, then again whenever it changes.

### Settings and errors

```swift
public enum Parity: String, CaseIterable, Codable, Sendable { case none, even, odd }
public enum FlowControl: String, CaseIterable, Codable, Sendable { case none, rtscts, xonxoff }

public struct PortSettings: Codable, Hashable, Sendable {
    public var baudRate = 115200, dataBits = 8, stopBits = 1
    public var parity = Parity.none, flowControl = FlowControl.none
    public init(baudRate: Int = 115200, dataBits: Int = 8, stopBits: Int = 1,
                parity: Parity = .none, flowControl: FlowControl = .none)
    public static let standardBaudRates: [Int]   // 300 … 2_000_000, including 74880
}

public enum SerialError: Error, LocalizedError, Equatable {
    case openFailed(path: String, errno: Int32)
    case configurationFailed(errno: Int32)
    case writeFailed(errno: Int32)
    case notOpen
}
```

- Valid ranges: `baudRate > 0`, `dataBits` 5…8, `stopBits` 1…2; anything else throws `configurationFailed(errno: EINVAL)`.
- `errorDescription` maps `EBUSY` to "port is in use by another application", `EACCES`/`EPERM` to "permission denied", `ENOENT`/`ENXIO` to "no such device". These strings are English only. The app does not show them: `Session.describe(_:)` switches on the error case and `errno` and builds a localised message from the String Catalog.

### SerialPort

```swift
public final class SerialPort: @unchecked Sendable {
    public let path: String
    public let bytes: AsyncStream<Data>
    public init(path: String, settings: PortSettings = .init())
    public var isOpen: Bool { get }
    public func open() throws
    public func close()
    public func write(_ data: Data) throws
    public func apply(_ settings: PortSettings) throws
    public func setDTR(_ on: Bool) throws
    public func setRTS(_ on: Bool) throws
    public func sendBreak() throws
    public func resetESP32() async throws
    public func enterESP32Bootloader(usbJTAG: Bool = false) async throws
}
```

- **One-shot.** A `SerialPort` is a single connection. `bytes` finishes on `close()` or when the device disappears and cannot be restarted; `open()` after `close()` throws. To reconnect, create a new `SerialPort`. `deinit` closes the port.
- **`bytes`** is for a single consumer.
- **`open()`** opens with `O_RDWR | O_NOCTTY | O_NONBLOCK`, requests exclusive access (`TIOCEXCL`, best effort), and configures the port in raw mode (`cfmakeraw`, `CLOCAL | CREAD`): no echo, no CR/LF translation. Calling it on an already open port is a no-op.
- **Baud rates.** Rates that termios accepts on macOS (up to 230400) are set through `cfsetspeed`. Any other rate — 74880, 250000, 460800 and above, custom values — is set with the `IOSSIOSPEED` ioctl after `tcsetattr`.
- **`apply(_:)`** reconfigures an open port on the fly.
- **`setDTR` / `setRTS`** use `TIOCMBIS` / `TIOCMBIC`.
- **`resetESP32()`**: DTR off, RTS on, 100 ms, RTS off.
- **`enterESP32Bootloader()`**: DTR off, RTS on, 100 ms, DTR on, RTS off, 50 ms, DTR off (esptool's classic reset). With `usbJTAG: true`: both off, 100 ms, DTR on, 100 ms, RTS on, DTR off, 100 ms, both off. The delays are private constants in `SerialPort.swift` (`resetHold`, `bootStrapHold`) — the place to tune if a board with a large EN capacitor misbehaves.
- All methods other than `open()`/`close()` throw `SerialError.notOpen` on a port that is not open.

## Public API: SerialText

### Text stream

```swift
public struct UTF8StreamDecoder: Sendable {
    public init()
    public mutating func decode(_ data: Data) -> String
}
public struct LineAssembler: Sendable {
    public init()
    public mutating func feed(_ text: String) -> [String]
    public private(set) var pending: String
}
public struct LinePrefixer: Sendable {
    public init()
    public mutating func apply(_ text: String, prefix: () -> String) -> String
}
```

- `UTF8StreamDecoder` holds back an incomplete scalar at the end of a chunk (at most 3 bytes) and completes it with the next chunk. Invalid bytes become U+FFFD.
- `LineAssembler` returns completed lines without terminators. `\n`, `\r\n` and a lone `\r` each end a line; a `\r\n` split across two feeds counts once. `pending` is the unfinished tail.
- `LinePrefixer` calls `prefix()` lazily, right before the first character of each line; no prefix is emitted after a trailing newline until more text arrives. The app uses it for the timestamped log file.

### ANSI

```swift
public enum ANSIColor: Hashable, Sendable {
    case standard(UInt8)          // 0…15
    case palette(UInt8)           // 256-colour index
    case rgb(UInt8, UInt8, UInt8)
}
public struct TextStyle: Hashable, Sendable {
    public var foreground: ANSIColor?, background: ANSIColor?
    public var bold = false, underline = false, dim = false, italic = false, inverse = false
    public init()
}
public struct StyledRun: Hashable, Sendable {
    public var text: String
    public var style: TextStyle
    public init(text: String, style: TextStyle = TextStyle())
}
public struct ANSIParser: Sendable {
    public init()
    public mutating func parse(_ text: String) -> [StyledRun]
}
```

- The current style and an unfinished escape sequence persist between `parse` calls, so chunks may be cut anywhere.
- SGR codes handled: `0` reset; `1` bold, `2` dim, `3` italic, `4` underline, `7` inverse and their resets `22`, `23`, `24`, `27`; `30–37`, `90–97`, `39` foreground; `40–47`, `100–107`, `49` background; `38;5;n` / `48;5;n` palette; `38;2;r;g;b` / `48;2;r;g;b` truecolor. A malformed extended colour makes the rest of that sequence ignored.
- Everything else is stripped: other CSI sequences, OSC (terminated by BEL or ST; an unterminated OSC ends at the next newline), short escapes, and C0/C1 control characters except `\n` and `\t`. Every `\r` is dropped, which turns `\r\n` into `\n`.
- Adjacent text with the same style is merged into one run; no empty runs are returned.

### HEX, line endings, escapes

```swift
public enum HexError: Error, Equatable { case invalid(String) }
public enum HexFormatter {
    public static func dump(_ data: Data, offset: Int = 0, bytesPerRow: Int = 16) -> String
    public static func parse(_ text: String) throws -> Data
}
public enum LineEnding: String, CaseIterable, Codable, Sendable {
    case none, lf, cr, crlf
    public var data: Data { get }
}
public enum EscapeDecoder {
    public static func decode(_ text: String) -> Data
}
```

- `dump` produces one row per `bytesPerRow` bytes: 8-digit hex offset, two spaces, upper-case hex bytes padded to full width, two spaces, `|ASCII|`, newline. `offset` is the offset of the first byte, for dumping a stream chunk by chunk.
- `parse` splits on whitespace, `,` and `;`; each token may start with `0x`/`0X` and must be a non-empty, even number of hex digits. A bad token throws `HexError.invalid(token)`. Empty input gives empty `Data`.
- `EscapeDecoder.decode` handles `\n \r \t \0 \\ \xNN` (exactly two hex digits). Unknown escapes, malformed `\x` and a trailing backslash stay literal; the rest is UTF-8. It never fails.

### Plot

```swift
public struct PlotValue: Hashable, Sendable {
    public var label: String?
    public var value: Double
    public init(label: String? = nil, value: Double)
}
public enum PlotParser {
    public static func parse(_ line: String) -> [PlotValue]?
}
```

`parse` splits the line on `,`, `;` and whitespace. Each field is either a number or `label:number` (split at the first colon; the label must be non-empty). Numbers may contain only the characters `0123456789+-.eE` and must be finite. If any field fails, or the line has no fields, the result is `nil` — so log lines are ignored as a whole. The exact accepted and rejected inputs are listed in the [User Guide](USER_GUIDE.md#accepted-line-format) and in `PlotParserTests`.

### History

```swift
public struct SendHistory: Codable, Sendable {
    public init(limit: Int = 100)
    public private(set) var items: [String]
    public mutating func add(_ s: String)
    public mutating func previous() -> String?
    public mutating func next() -> String?
}
```

- `add` ignores empty strings and a repeat of the last entry, drops the oldest entries above `limit`, and resets the browsing cursor.
- `previous()` moves to an older entry and stays on the oldest; `nil` when the history is empty.
- `next()` moves to a newer entry; returns `""` after the newest; `nil` when not browsing.
- `items` and `limit` are encoded; the cursor is not.

## Public API: SerialFlash

Nothing in this module touches a serial port or any UI. Argument builders return `[String]`; the only thing that runs anything is `FlashRunner`.

### ToolLocator

```swift
public struct Tool: Hashable, Sendable {
    public var executable: URL
    public var leadingArguments: [String]      // e.g. ["/path/esptool.py"] or ["-C", "/path/avrdude.conf"]
    public init(executable: URL, leadingArguments: [String] = [])
}

public struct ToolLocator: Sendable {
    public enum Architecture: Sendable { case xtensa, riscv32 }
    public var home: URL                       // where Library/Arduino15 and .platformio are searched
    public var searchPath: [String]            // directories for bare tool names, in order
    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                searchPath: [String] = ToolLocator.defaultSearchPath())
    public static func defaultSearchPath(environment: [String: String] = ProcessInfo.processInfo.environment) -> [String]
    public func esptool(override: String? = nil) -> Tool?
    public func avrdude(override: String? = nil) -> Tool?
    public func addr2line(architecture: Architecture) -> Tool?
}
```

- `defaultSearchPath` is `$PATH` plus `/opt/homebrew/bin` and `/usr/local/bin`, because apps launched from Finder get only the system directories.
- **`esptool`** search order: `override` (ignored when not runnable) → `esptool`, then `esptool.py`, in each search-path directory → Arduino IDE packages `Library/Arduino15/packages/{esp32,esp8266}/tools/esptool_py/<version>/` (newest version first, compared numerically) → PlatformIO `.platformio/penv/bin/esptool` → PlatformIO's `penv/bin/python` with `packages/tool-esptoolpy/esptool.py` as a leading argument.
- **`avrdude`** search order: `override` → `avrdude` in the search path → Arduino IDE `Library/Arduino15/packages/arduino/tools/avrdude/<version>/bin/avrdude` → PlatformIO `.platformio/packages/tool-avrdude/avrdude`. For the two bundled copies, `-C <their avrdude.conf>` is put into `leadingArguments`, because they cannot find their configuration themselves.
- **`addr2line`** globs `.platformio/packages/toolchain-*/bin/` and `Library/Arduino15/packages/esp32/tools/*/*/bin/` for `xtensa-*-addr2line` or `riscv32-*-addr2line` and takes the shortest file name, which prefers the all-chips toolchain over per-chip ones.
- A candidate counts only when it resolves through symlinks to an executable file and, for a `#!` script, its interpreter does too (`#!/usr/bin/env name` is looked up in the search path). A virtual-environment script whose Python was uninstalled is therefore skipped.

### ESPTool

```swift
public enum ESPTool {
    public struct Segment: Hashable, Sendable { public var offset: UInt32; public var file: URL }
    public static let defaultBaud = 460_800

    public static func flashArguments(segments: [Segment], port: String, baud: Int = defaultBaud, chip: String = "auto",
                                      eraseAll: Bool = false, legacyCommandNames: Bool = false) -> [String]
    public static func eraseArguments(port: String, baud: Int = defaultBaud, chip: String = "auto",
                                      legacyCommandNames: Bool = false) -> [String]
    public static func chipInfoArguments(port: String, baud: Int = defaultBaud, chip: String = "auto",
                                         legacyCommandNames: Bool = false) -> [String]
    public static func readFlashArguments(offset: UInt32, size: UInt32, output: URL, port: String, baud: Int = defaultBaud,
                                          chip: String = "auto", legacyCommandNames: Bool = false) -> [String]

    public static func parseVersion(_ output: String) -> (major: Int, minor: Int)?
    public static func suggestedOffset(forFileNamed name: String, chip: String = "auto") -> UInt32
    public static func parseOffset(_ text: String) -> UInt32?

    public struct ChipInfo: Hashable, Sendable {
        public var chip: String?, mac: String?, flashSize: String?
        public var summary: String { get }
    }
    public static func chipInfo(in output: String) -> ChipInfo?
    public static func isConnectFailure(_ output: String) -> Bool
}
```

- Every command starts with `--chip <chip> --port <port> --baud <baud> --before default-reset --after hard-reset`.
- `flashArguments` adds `write-flash --flash-mode keep --flash-freq keep --flash-size keep`, optionally `--erase-all`, then `0x<offset> <file>` per segment. `eraseArguments` → `erase-flash`; `chipInfoArguments` → `flash-id`; `readFlashArguments` → `read-flash 0x<offset> 0x<size> <file>`.
- **`legacyCommandNames`.** esptool 5 spells commands, options and reset modes with hyphens; version 4 only understands underscores (`write_flash`, `--flash_mode`, `default_reset`). Run the tool with `["version"]`, feed the output to `parseVersion`, pass `legacyCommandNames: major < 5`.
- `suggestedOffset` is a heuristic from the file name: `*.factory.bin` or `*merged*` → `0x0`; `bootloader*` → `0x1000` for `esp32` / `esp32s2`, `0x2000` for `esp32p4` / `esp32c5`, `0x0` for every other chip **including `"auto"`**; `partitions*` → `0x8000`; `boot_app0.bin` → `0xe000`; anything else → `0x10000`. The UI must show the value and let the user edit it.
- `parseOffset` accepts `0x…` hex or decimal, nil when malformed or over 32 bits.
- `chipInfo(in:)` extracts chip type, MAC and flash size from `flash-id` output of either major version.
- `isConnectFailure` recognises "Failed to connect" and "No serial data received".

### AVRDude

```swift
public struct AVRBoard: Hashable, Identifiable, Sendable {
    public var name: String, mcu: String, programmer: String
    public var baud: Int
    public var needs1200bpsTouch: Bool
    public static let all: [AVRBoard]              // Uno, Nano, Nano (old bootloader), Mega 2560, Leonardo, Micro, Pro Mini
    public static let probeCandidates: [AVRBoard]  // Uno (115200), Nano old bootloader (57600)
}

public enum FlashTarget: Hashable, Sendable {
    case esp
    case avr(AVRBoard)
    public static func byUSBID(vendorID: Int?, productID: Int?) -> FlashTarget?
}

public enum AVRDude {
    public static func flashArguments(board: AVRBoard, port: String, hex: URL, config: URL? = nil) -> [String]
    public static func signatureArguments(board: AVRBoard, port: String, config: URL? = nil) -> [String]
}
```

- `flashArguments`: `-p <mcu> -c <programmer> -P <port> -b <baud> -D -U flash:w:<hex>:i` (`-D`: no chip erase, as the bootloader requires). `signatureArguments` is the same connection with `-n`: talk to the bootloader, write nothing; exit status 0 means a bootloader for that board answered.
- `config` adds `-C`; leave it nil for a `Tool` from `ToolLocator.avrdude`, which already carries `-C` when needed.
- `needs1200bpsTouch` (Leonardo, Micro): the caller must open the port at 1200 baud, close it, wait for the board to re-enumerate and pass the **new** port name.
- `FlashTarget.byUSBID`: vendor `303A` → `.esp`; vendors `2341` / `2A03` with the product IDs of the Uno, Mega 2560, Leonardo and Micro → `.avr` with that board; everything else (CH340, CP210x, FTDI, …) → nil. The Nano Every is deliberately absent — it is not programmed through the `arduino` bootloader protocol.

### ProgressParser

```swift
public struct ProgressParser: Sendable {
    public init()
    public mutating func feed(_ chunk: String) -> Double?   // latest progress 0…1 in this chunk, else nil
}
```

Understands esptool 4 (`Writing at 0x00010000... (42 %)`), esptool 5 (`… 42.0% 1024/4096 bytes...`) and avrdude (`Writing | ####### | 100% 0.15s`, or the `#` count out of 50 while the bar is still being drawn). Chunks may end mid-line and may contain `\r` rewrites. The fraction is per phase — it restarts for each esptool segment and each avrdude phase.

### FlashRunner

```swift
public enum FlashRunner {
    public static func run(_ tool: Tool, arguments: [String],
                           environment: [String: String] = ProcessInfo.processInfo.environment,
                           onOutput: @escaping @Sendable (String) -> Void) async throws -> Int32
}
```

Runs `tool.executable` with `tool.leadingArguments + arguments` and returns the exit status. See [Threading model](#threading-model) for output delivery and cancellation.

### BacktraceParser

```swift
public enum BacktraceParser {
    public static func addresses(in line: String) -> [String]?
    public static func addr2lineArguments(elf: URL, addresses: [String]) -> [String]
    public static func cleanOutput(_ output: String) -> String
}
```

- `addresses(in:)`: for a line containing `Backtrace:`, the PC of every `0xPC:0xSP` pair; otherwise the `MEPC` and `RA` values of a RISC-V register dump; nil for any other line.
- `addr2lineArguments`: `-pfiaC -e <elf> <addresses…>` — one line per address with function, file:line and inlined frames.
- `cleanOutput` drops frames addr2line could not resolve (`?? ??:0`).
- ESP8266 `>>>stack>>>` dumps are not handled.

## Testing without hardware

### Automated tests

| Suite | Runs with | Covers |
|---|---|---|
| `Tests/SerialTextTests` | `swift test` | ANSI (colours, reset, escapes split at every position, stripping), UTF-8 split at every byte, `LineAssembler`, `LinePrefixer`, HEX dump/parse and errors, `LineEnding`, `EscapeDecoder`, `PlotParser`, `SendHistory` |
| `Tests/SerialIOTests` | `swift test` | Over a pty pair from `openpty`: read, write (including a payload larger than the pty buffer), `close()` finishing the stream, closing the master side as an unplug, `apply`, errors for a missing path, `SERIALDECK_EXTRA_PORTS` |
| `Tests/SerialFlashTests` | `swift test` | `ToolLocator` against a temporary fake home (search order, version ordering, dangling interpreters, avrdude config, addr2line by architecture); `ESPTool` arguments for v5 and v4, version / offset / chip-info parsing, connect-failure detection; `AVRBoard` table, `FlashTarget.byUSBID`, avrdude arguments; `ProgressParser` for all three output styles; `BacktraceParser`; `FlashRunner` with `/bin/sh` (merged output, streaming, cancel, launch failures) plus a 300-run stress test |
| `AppTests/SessionTests.swift` | `make test` | `Session` over a pty with an isolated `UserDefaults` suite: connect and receive, open failure, text / HEX send, local echo, auto-reconnect (the "device" is a symlink to a pty that is removed and recreated), filter / HEX / timestamps, neutral timestamps not disturbing ANSI state, incremental view updates and pause, plotting, plot domain, CSV export, hard wrap, logging and Save Output, repeat send, chip names, last-known port info, USB-JTAG line release on connect, per-port settings. Also the String Catalog completeness test |
| `AppTests/FlashingTests.swift` | `make test` | Flash jobs against **fake `esptool` / `avrdude` / `addr2line` shell scripts** in a temporary home: disconnect → output in the terminal → reconnect, staying disconnected, non-zero exit, cancel, launch failure, no port / no tool, chip info and backup size, tool choice by USB ID, Detect (ESP, AVR fallback, nothing answers), the manual-boot hint, per-port flash settings and ELF, backtrace decoding, missing addr2line reported once |
| `AppTests/TerminalViewTests.swift` | `make test` | The real `TerminalView` in an off-screen window: text and attributes, read-only with find bar, HEX and filter; a 4 MB fast stream stays within the scrollback limit and keeps the main thread responsive |
| `AppTests/AccessibilityTests.swift` | `make test` | Walks the accessibility tree of the main window, the flash sheet and the plotter (hosted off-screen): every control has a name, icon-only controls are found under their localised names |

All suites use Swift Testing. `make test` runs `swift test` and then the app tests through `xcodebuild`.

In the pty tests, `SerialPort` opens the slave side as if it were a serial device and the test drives the master side. Master and slave share one termios, which lets the tests verify the applied settings with `tcgetattr` on the master. The flashing tests never start a real flashing tool: `Session.tools` is pointed at a `ToolLocator` whose home and search path contain only the fake scripts.

### Running the app against a fake device

`SERIALDECK_EXTRA_PORTS` adds arbitrary device paths to the port list (comma-separated; paths that do not exist are skipped). The variable must be set in the app's environment, so start the binary directly rather than through Finder:

```sh
make build
SERIALDECK_EXTRA_PORTS=/dev/ttys003 build/Build/Products/Release/SerialDeck.app/Contents/MacOS/SerialDeck
```

**Python** (standard library only). This script creates a pty, prints its path, emits plotter data and prints whatever the app sends:

```python
import math, os, pty, select, tty

master, slave = pty.openpty()   # keep `slave` open so the path stays valid
tty.setraw(slave)               # no echo before the app connects
print("SERIALDECK_EXTRA_PORTS=" + os.ttyname(slave), flush=True)
t = 0.0
while True:
    if select.select([], [master], [], 0)[1]:   # skip the sample if nobody is reading
        os.write(master, f"sin:{math.sin(t):.3f},cos:{math.cos(t):.3f}\r\n".encode())
    if select.select([master], [], [], 0.05)[0]:
        print("rx:", os.read(master, 1024), flush=True)
    t += 0.1
```

Run it in one terminal, then start the app in another with the printed variable.

**socat** (`brew install socat`) creates two linked ptys and prints their paths:

```sh
socat -d -d pty,raw,echo=0 pty,raw,echo=0
# ... N PTY is /dev/ttys003
# ... N PTY is /dev/ttys004
```

Give one path to the app through `SERIALDECK_EXTRA_PORTS` and use the other as the "device":

```sh
printf '\033[0;32mI (123) boot: hello\033[0m\r\n' > /dev/ttys004   # device → app
cat /dev/ttys004                                                   # app → device
```

A pty has no modem lines: on a fake device the DTR and RTS toggles, Send Break, Reset ESP32 and ESP32 Bootloader report an error in the banner instead of doing anything, and a real `esptool` or `avrdude` has nothing to talk to. Everything else a pty cannot emulate is listed under [Not verifiable without hardware](#not-verifiable-without-hardware).

## Adding a UI language

UI strings live in one String Catalog, `App/Localizable.xcstrings`. English is the source language and the key of every entry; the shipped translations are `ru`, `de`, `es` and `zh-Hans`.

1. In `App/Localizable.xcstrings`, add the new language code to **every** key, with `"state": "translated"` and a non-empty value. Keep the format specifiers of the key (`%@`, `%lld`; positional forms such as `%1$@` are fine).
2. Add the language code to the list in `stringCatalogIsFullyTranslated` (`AppTests/SessionTests.swift`): `["ru", "de", "es", "zh-Hans"]`.
3. Run `make test`.
4. Mention the language in `README.md`, `README.ru.md` and both user guides.

The completeness test checks, for every key **present in the catalog** and every listed language, that the translation exists, is in the state `translated`, is not empty and has the same placeholders as the key.

Adding a new user-visible string:

- The catalog is maintained by hand. When you add a string to the code, add its key to `App/Localizable.xcstrings` with all four translations in the same change.
- The test cannot notice a string that is used in code but missing from the catalog — such a string silently stays English in every language. Check new UI text against the catalog when reviewing.
- Strings that must not be translated (`DTR`, `RTS`, `HEX`, `LF`, `esptool`, baud rates) use `Text(verbatim:)`.
- Icon-only controls need an `accessibilityLabel`; `AccessibilityTests` fails for an unnamed control.
- Texts from `SerialError.errorDescription` are not shown in the UI; `Session.describe(_:)` produces the localised equivalents. Output of the external tools is shown as the tool printed it.

## Packaging and signing

The full procedure is in [RELEASING.md](RELEASING.md); in short:

- **Bundle.** Identifier `io.github.pazyuk.serialdeck`, deployment target macOS 14, app icon generated by `scripts/make-icon.swift` into `App/Assets.xcassets`.
- **Not sandboxed.** The app opens arbitrary serial devices and runs `esptool` / `avrdude` / `addr2line`. Hardened Runtime is enabled for Release builds and needs no entitlements for either, so the app is signed without an entitlements file.
- **The release build** (`make dist`, and the Release workflow) is the organisation's shared process, [xdevapp/release](https://github.com/xdevapp/release), not a script of this repository. It builds a universal (arm64 + x86_64) Release app into its own derived-data directory `build-release/`, re-signs it, and produces `dist/SerialDeck-<version>.dmg`, the same app as `.zip`, and a `.sha256` file. The bundle contains no nested code (the SwiftPM libraries are linked statically); the script refuses to continue if it finds any.
- **Signing.** A release is signed with Developer ID, the app and the dmg are notarized and stapled, and any failure aborts — there is no fallback to an ad-hoc signature. A local `make dist` without the certificate is signed to run locally. **The releases published so far are ad-hoc signed**; users then meet the Gatekeeper prompt described in the README.
- **Version.** A release takes the newest `vX.Y.Z` tag with its patch raised by one as `MARKETING_VERSION` (or the value in `project.yml`, when that is higher) and creates the tag itself; the values in `project.yml` are otherwise defaults for local builds.
- **Workflows.** `.github/workflows/ci.yml` runs the package tests, the app tests and a Release build on every branch push and pull request, through the organisation's shared check. `.github/workflows/release.yml` runs on a push to `master` that changes the app (or manually, for a draft): package tests, then the shared release workflow, which publishes the GitHub Release with notes from `CHANGELOG.md`.
- **Distribution** is through GitHub Releases only; there is no Mac App Store build.

## Verification status

As of 0.1.0, 2026-11-15.

### Verified by automated tests

Everything listed under [Automated tests](#automated-tests): the three core modules, the session logic over pseudo-terminals, flash jobs and crash decoding against fake tools, the terminal view off-screen, accessibility names, String Catalog completeness.

### Verified on real hardware (2026-11-15)

| Hardware | What was checked |
|---|---|
| FT232R USB-UART adapter with TX wired to RX | Detection with USB name and VID:PID; open at 115200; send and receive; ANSI colours; UTF-8; plotter; RX / TX counters |
| ESP32-C3, built-in USB-Serial/JTAG, blank flash | Log stream; ESP32 Bootloader (`waiting for download`); Reset ESP32; Pause; Clear |
| ESP32-S3, built-in USB-Serial/JTAG | Coloured ESPHome logs; auto-reconnect; bootloader entry; reset; manual RTS; timestamps; filter; HEX view. Flash sheet: detection of esptool 5.6, Chip Info, a full flash with progress and verification, failure reporting, reconnect afterwards. Crash decoder on a real backtrace with the real ELF |

### Not verified on hardware

- **AVR flashing with avrdude**, including the Leonardo / Micro 1200-baud touch. No AVR board was available, and the only avrdude on the test Mac was an x86_64-only copy that does not launch on Apple silicon.
- **Detect** probing of generic adapters.
- **Erase Flash** and **Back Up Flash**.
- **Classic auto-reset boards** (CP210x / CH340 with the transistor circuit): Reset ESP32 and ESP32 Bootloader with the classic sequence, and flashing through such a board.
- **Non-standard baud rates** such as 74880 or custom values (the `IOSSIOSPEED` path).
- **Send Break.**
- ESP8266 boards, esptool 4.x against a real chip, RISC-V crash decoding on a real chip (the C3 had blank flash), parity / stop bits / flow control on the wire, a port held by another program (`EBUSY`).

### Not checked at all

- The **light appearance** and the **Settings window** have not been looked at; the UI was exercised in the dark appearance with the English localisation.
- The **Developer ID / notarization path** of the shared release process, for this app.
- **The Release workflow** (tag → signed, notarized dmg → GitHub Release) has never run. The CI workflow runs on GitHub's `macos-26` image; the accessibility tests are skipped there because the runner grants no accessibility permission.

The [hardware check-list](USER_GUIDE.md#hardware-check-list) in the User Guide tracks the same items per check.

## Known limitations

- **VoiceOver labels are unconfirmed.** Icon-only controls carry `.accessibilityLabel`s and an in-process test sees them, but an external inspection of the running app through the macOS accessibility API still reported only their help text. Treat screen-reader support as unverified.

From the source; the items marked *(noted in source)* are the deliberate shortcuts recorded there as `ponytail:` comments, with their upgrade path.

### SerialIO

- **Hot-plug detection is polling** *(noted in source)*. `PortDiscovery.updates` re-enumerates every second, so plug/unplug shows up with up to about 1 s latency and the app wakes up once a second while idle. Upgrade: IOKit matching notifications.
- **`sendBreak()` blocks the port lock** for about 0.4 s *(noted in source)*. Upgrade: `TIOCSBRK` / sleep / `TIOCCBRK`.
- **`SerialPort` is one-shot** — reconnecting means a new instance; `bytes` supports one consumer.
- **Exclusive access is best effort.** A failing `TIOCEXCL` does not fail `open()`.
- **`close()` discards unsent output** instead of draining it.
- **ioctl request codes are hard-coded** (`TIOCEXCL`, `TIOCMBIS`, `TIOCMBIC`, `IOSSIOSPEED`) with their 64-bit macOS values, because Swift cannot import the function-like C macros.
- **ESP32 reset timings are fixed** at 100 ms / 50 ms.

### SerialText

- **Not a terminal emulator.** Non-SGR escape sequences are removed and every lone `\r` is dropped, so cursor addressing, in-place progress bars and full-screen programs do not render as intended. Control characters other than `\n` and `\t` are dropped from the text view (they remain visible in the HEX view).
- **`LineAssembler` and `ANSIParser` treat a lone `\r` differently**: the former ends a line (plot input), the latter drops it (terminal text).
- **UTF-8 only.** Other encodings show up as U+FFFD.
- **Plot format is strict.** One non-numeric field rejects the whole line; `label: value` with a space, `nan`, `inf`, hex numbers and clock times such as `12:30:45` are rejected.
- **HEX input needs whole bytes**: a token with an odd number of digits is an error rather than being padded.

### SerialFlash

- **No CPU-architecture check** *(noted in source)*. `ToolLocator` accepts an x86_64-only binary on Apple silicon without Rosetta; it then fails to launch ("Bad CPU type"). The app reports this as a broken tool with an install hint. Upgrade: read the Mach-O header.
- **`addr2line`: shortest name wins** *(noted in source)*, preferring the all-chips toolchain over per-chip ones; there is no way to choose a toolchain per chip, and no override path in Settings.
- **Glob metacharacters in the home path** (`*?[`) make the Arduino / PlatformIO lookups find nothing *(noted in source)*.
- **A `.hex` path containing `:`** fails, because avrdude splits `-U` on colons *(noted in source)*. Upgrade: copy to a temporary file.
- **Offsets are guessed from file names.** The bootloader offset depends on the chip, which the sheet does not know when a file is added, so for `bootloader*.bin` it leaves the offset empty and refuses to flash until the user types one.
- **Progress is per phase**, not per job.
- **ESP8266 stack dumps are not decoded.**
- **AVR support is limited to the listed bootloader-based boards**; no ISP programmers, no Nano Every.

### App

- **Receive pipeline on the main actor** *(noted in source)*. Fine for a few MB/s; upgrade: a background actor.
- **`SerialPort.open()` on the main thread** *(noted in source)*. A driver that blocks in `open` would freeze the window.
- **Long lines are hard-wrapped** at 4096 by inserting a real newline, which also ends up in a timestamped log and in Save Output *(noted in source)*. Upgrade: soft-wrap in the view.
- **At most 16 plot series** *(noted in source)*; further labels are ignored.
- **Send File is one write** *(noted in source)*. The whole file is read into memory and queued at once: no progress, no cancel other than disconnecting, no pacing.
- **Notes re-render the whole view** *(noted in source)* instead of patching it; fine for occasional tool output, not for a stream of notes.
- **Decoded crash frames are appended when `addr2line` returns** *(noted in source)*, so on a busy stream a few later device lines can come before them.
- **The Leonardo / Micro touch takes the first new port** it sees within 5 s *(noted in source)*; with several boards plugged in at that moment it could pick the wrong one. Upgrade: match by USB location.
- **Generic USB product names are recognised by a fixed prefix list** *(noted in source)*; another vendor's placeholder string would be shown as is.
- **HEX view formatting is not optimised** for multi-MB/s streams *(noted in source)*.
- **Scrollback trimming with autoscroll off** shifts the text under the reader *(noted in source)*.
- **Palette and truecolor values are used verbatim** *(noted in source)*, so a colour chosen by the device may have poor contrast in one appearance. Only the 16 standard colours adapt to light and dark.
- **New Tab relies on timing** *(noted in source)*. The new SwiftUI window is attached as a tab on the next main-loop turn; if it is not there yet, the session stays a separate window.
- **One timestamp per received chunk.** Several lines arriving in one read share a timestamp.
- **Auto-reconnect is path-based.** It polls for the same device path every 0.5 s; a device that returns under another name is not picked up.
- **DTR / RTS indicators are assumed, not read back.**
- **Fixed font family.** Only the size of the system monospaced font is configurable.
- **Tool output is not localised**, and neither are `SerialError.errorDescription` strings (the app substitutes localised ones for the latter).
- **Localisation completeness is only checked for keys already in the catalog** (see [Adding a UI language](#adding-a-ui-language)).

### Packaging

- **Releases are not notarized** until a Developer ID certificate and the signing secrets are configured.
- **The release script signs only the app bundle itself**; if a framework or helper is ever embedded, it must be signed inside-out first — the script stops with an error rather than shipping it unsigned.

### Not verifiable without hardware

The automated tests cannot exercise the following:

- USB metadata from IOKit: product name, VID/PID, serial number. A pty and `SERIALDECK_EXTRA_PORTS` entries have none.
- Actual baud rates. On a pty the rate has no effect, and `IOSSIOSPEED` returns `ENOTTY`, which `SerialPort` deliberately ignores; a real driver refusing a non-standard rate is reported as `configurationFailed`.
- Parity, stop bits and hardware flow control on the wire (the tests check only that the termios flags are set).
- DTR / RTS lines, break, and therefore both reset sequences with their timings.
- `EBUSY` from a port held by another program, and the effect of `TIOCEXCL` on real drivers.
- A real unplug. The tests emulate it by closing the pty master (EOF); a USB device going away surfaces as a read error (`ENXIO`/`EIO`) — handled by the same code path.
- The real `esptool`, `avrdude` and `addr2line`: their argument syntax, output formats and behaviour with a chip. The tests use scripts that imitate them.
- Chip- and driver-specific behaviour (CH340, CP210x, FTDI, native USB CDC), including which custom baud rates each accepts.
