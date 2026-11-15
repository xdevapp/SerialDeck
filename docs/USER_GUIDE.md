# SerialDeck User Guide

[Русская версия](USER_GUIDE.ru.md) · [README](../README.md)

Contents: [Window layout](#window-layout) · [Connecting](#connecting) · [Port settings](#port-settings) · [Terminal](#terminal) · [Sending](#sending) · [Plotter](#plotter) · [Logging and saving](#logging-and-saving) · [DTR, RTS and Break](#dtr-rts-and-break) · [ESP32 reset and bootloader](#esp32-reset-and-bootloader) · [Flashing firmware](#flashing-firmware) · [Decoding crashes](#decoding-crashes) · [Auto-reconnect](#auto-reconnect) · [Windows and tabs](#windows-and-tabs) · [Settings](#settings) · [Menus and keyboard shortcuts](#menus-and-keyboard-shortcuts) · [Troubleshooting](#troubleshooting) · [Hardware check-list](#hardware-check-list)

Installing the app and the first-launch Gatekeeper prompt are covered in the [README](../README.md#install).

## Window layout

![SerialDeck window: toolbar, display bar, terminal with a coloured log, send bar and status bar](images/terminal.png)

From top to bottom:

| Area | Contents |
|---|---|
| Toolbar | Port picker, baud rate picker, **Connect** / **Disconnect** button, **Port Settings** button, **DTR** and **RTS** toggles, **Device** menu, **Terminal** / **Plotter** switch |
| Display bar | **Filter lines** field, **Text** / **HEX** switch, and icon buttons: **Timestamps**, **Autoscroll**, **Pause**, **Clear**, **Start Logging…** / **Stop Logging** |
| Error banner | Appears only when there is an error or a notice; close it with its ✕ button. It also disappears on the next successful connect |
| Terminal or plotter | The main area |
| Send bar | Macro buttons (if any), the input field, line ending picker, **Text** / **HEX** send mode, **Send**, repeat interval (ms) and **Repeat**, **Send File…** |
| Status bar | Connection state and format (e.g. `Connected to … · 115200 8N1`), the log file name while logging, **RX** / **TX** byte counters |

The icon buttons show their names as tooltips and announce them to VoiceOver. The same actions are in the menus — see [Menus and keyboard shortcuts](#menus-and-keyboard-shortcuts).

## Connecting

1. Plug in the device. It appears in the port picker within about a second; unplugged devices disappear from it the same way.
2. Pick the port. Each entry shows a name and, for USB devices, VID:PID in brackets, e.g. `CP210x (10C4:EA60)`. If two entries would look identical, the device name is appended. The picker's tooltip shows the full device path and the USB serial number.
3. Choose the baud rate and press **Connect** (**⌘D**). The same button and shortcut disconnect.

How the name is chosen: the USB product name if the device reports a meaningful one; for common chips that report nothing or a placeholder such as "USB Serial", a name from a built-in table by VID:PID (CH340/CH341, CH9102, CP210x, CP2105, FTDI FT232 / FT2232 / FT232H / FT231X, PL2303, Espressif USB JTAG/serial, Arduino Uno / Mega / Leonardo / Micro / Nano Every); otherwise the device name such as `usbserial-0001`.

Things to know:

- On start the app preselects the port used last time; failing that, the first USB port.
- Selecting a different port disconnects the current one.
- The dot on the Connect button and in the status bar is green when connected, orange while waiting for a lost device to return, grey when disconnected.
- Only callout devices (`/dev/cu.*`) are listed — see [`/dev/cu.*` vs `/dev/tty.*`](#devcu-vs-devtty).
- The port is opened exclusively. While SerialDeck is connected, other programs (Arduino IDE, PlatformIO, a separately started esptool) cannot open it, and vice versa. Disconnect before uploading from another program. Flashing from within SerialDeck handles this by itself.
- If the port cannot be opened, the banner says why: the port is in use by another application, permission denied, or no such device.

## Port settings

| Setting | Where | Values | Default |
|---|---|---|---|
| Baud rate | Baud picker in the toolbar | 300, 1200, 2400, 4800, 9600, 19200, 38400, 57600, 74880, 115200, 230400, 250000, 460800, 500000, 921600, 1000000, 1500000, 2000000, or **Custom…** | 115200 |
| Data bits | **Port Settings** popover | 5, 6, 7, 8 | 8 |
| Parity | **Port Settings** popover | None, Even, Odd | None |
| Stop bits | **Port Settings** popover | 1, 2 | 1 |
| Flow control | **Port Settings** popover | None, RTS/CTS, XON/XOFF | None |

- The baud rate must match the device: `Serial.begin(115200)` in the sketch means 115200 here. (A chip's built-in USB port, such as USB-Serial/JTAG on an ESP32-C3/S3, ignores the baud rate.)
- **Custom…** asks for any positive number. Whether it actually works depends on the USB-serial chip and its driver; if the driver refuses the rate you get a configuration error.
- **74880** is the rate at which the ESP8266 boot ROM prints its boot log. Select it to read the lines an ESP8266 prints right after reset (they look like garbage at 115200), then switch back to the rate your sketch uses.
- Settings can be changed while connected; they are applied on the fly.
- Settings are remembered separately for each port.

## Terminal

The terminal (**⌘1**) shows what the device sends as text.

- **ANSI colours and styles.** SGR sequences are rendered: the 16 standard colours (adapted to the light and dark appearance so they stay readable), the 256-colour palette, 24-bit colour, bold, dim, italic, underline, inverse, and reset. This covers ESP-IDF and ESPHome logs. All other escape sequences (cursor movement, screen clearing, window titles) are removed from the text — SerialDeck is a log viewer, not a full VT100 emulator.
- **Line breaks.** `\r\n` and `\n` both start a new line. A lone `\r` is dropped, so progress indicators that redraw one line using `\r` appear as consecutive text instead of being overwritten in place.
- **Long lines.** A line longer than 4096 characters is split: a line break is inserted.
- **Encoding.** Input is decoded as UTF-8. Multi-byte characters split between two reads are joined correctly; invalid bytes are shown as `�` (U+FFFD). A screen full of `�` usually means a wrong baud rate.
- **Timestamps.** When on, every new line is prefixed with the time (`HH:mm:ss.SSS`) at which the data that starts it was received. The timestamp is drawn in a neutral grey whatever colour the device has set. Lines already on screen are not changed. Whether new windows start with timestamps on is a setting.
- **Autoscroll.** The view follows new output. Scrolling up turns autoscroll off so you can read; scrolling back to the bottom, or the **Autoscroll** button, turns it on again.
- **Pause.** Freezes the terminal and the plot without disconnecting. Data is still received (and logged); on resume the terminal shows everything that arrived meanwhile.
- **Clear** (**⌘K**) empties the terminal, the HEX view and the plot together. The RX / TX counters keep running.
- **HEX view.** The **Text** / **HEX** switch in the display bar (or **View → Show as HEX**) shows the raw received bytes as a dump: offset, hex bytes, ASCII column (non-printable bytes as `.`):
  ```
  00000000  48 65 6C 6C 6F 0D 0A                             |Hello..|
  ```
  It holds about the last *scrollback × 16* bytes (160 000 with the default scrollback). The filter does not apply in HEX view.
- **Search.** **⌘F** opens the standard macOS find bar for the terminal text; **⌘G** / **⇧⌘G** jump to the next / previous match.
- **Filter.** Type into **Filter lines** to show only lines that contain the text. Matching ignores case. The unfinished last line (no line break received yet) is hidden while a filter is active.
- **Scrollback.** The terminal keeps the last 10 000 lines by default; older lines are discarded. The limit and the font size are in Settings. The font itself is the system monospaced font.
- **Lines added by SerialDeck.** Output of the flashing tools is shown dimmed, decoded crash frames in magenta. These lines are not written to the log file and do not appear in the HEX view.

## Sending

Type into the input field and press **Return** or **Send**. The field is cleared after a successful send; if nothing could be sent (not connected, invalid HEX), the text stays and the banner explains why.

### Line ending

In text mode the selected line ending is appended to what you type:

| Option | Bytes |
|---|---|
| No Line Ending | — |
| LF (default) | `0A` |
| CR | `0D` |
| CRLF | `0D 0A` |

Arduino sketches that use `Serial.readStringUntil('\n')` want LF; AT-command modems usually want CR or CRLF. The line ending new windows start with is a setting.

### History

**↑** recalls older commands, **↓** newer ones; going past the newest clears the field. Empty lines and immediate repeats of the previous command are not stored. The history (up to 100 entries) is shared by all windows and kept between launches.

### Escape sequences (text mode)

| Sequence | Byte |
|---|---|
| `\n` | `0A` (LF) |
| `\r` | `0D` (CR) |
| `\t` | `09` (Tab) |
| `\0` | `00` (NUL) |
| `\\` | `5C` (a backslash) |
| `\xNN` | the byte with hex value `NN` — exactly two hex digits, e.g. `\x41` = `A`, `\xff` |

Everything else is sent as UTF-8. Unknown or malformed sequences (`\q`, `\x4`, `\xZZ`, a trailing `\`) are sent literally, as typed. To send the two characters `\n` rather than a line feed, type `\\n`.

Example: `AT\r\n` with **No Line Ending** sends `41 54 0D 0A`.

### HEX mode

Switch the send mode to **HEX** and the input is parsed as bytes. **No line ending is appended in HEX mode** (the line ending picker is disabled) — type the terminator bytes yourself if you need them, e.g. `41 54 0D 0A`.

| Input | Sent bytes |
|---|---|
| `DE AD BE EF` | `DE AD BE EF` |
| `deadbeef` | `DE AD BE EF` |
| `0xDE,0xAD` | `DE AD` |
| `0XDE; ad, 0xBEEF 01` | `DE AD BE EF 01` |

Rules: bytes may be separated by spaces, tabs, `,` or `;`; a `0x` / `0X` prefix is optional; upper and lower case are both fine; each group must contain an even number of hex digits. `DE A`, `abc`, `0x` or `0xG1` are rejected: nothing is sent and the banner names the bad group.

### Repeat send

To send the same line periodically — polling a sensor, keeping a device awake — type the line, set the interval in the **ms** field of the send bar (1000 by default, 10 at least) and switch **Repeat** on.

- The line is sent at once and then again at every interval, in the current send mode and with the current line ending.
- What is sent is fixed when Repeat is switched on; editing the field afterwards changes nothing until you restart it.
- Only the first send is added to the history.
- Repeat stops when you switch it off, when the session disconnects (including a lost device) or when a send fails. It does not start with an empty line or invalid HEX.

### Macros

Macros are quick-send buttons shown above the input field. Create them in **Settings → Macros**: each has a name (the button title; the text is used if the name is empty) and the text to send. A macro is always sent as text — escape sequences work and the current line ending is appended — even when the send mode is HEX. Macros are not added to the history.

### Send file

**Send File…** (button at the right of the send bar, or the File menu) sends a file to the port byte for byte; no line ending is added. The whole file is queued as one write with no progress indicator; disconnecting aborts it. This is not firmware flashing — for that see [Flashing firmware](#flashing-firmware).

### Local echo

Off by default; turn it on in **Settings → General**. When on, what you send is also shown in the terminal — useful when the device does not echo input itself. The echo is not written to the log file and does not appear in the HEX view.

## Plotter

![Plotter with several labelled series and the legend below the chart](images/plotter.png)

The plotter (**⌘2**) charts numeric lines in the Arduino Serial Plotter format. The X axis is the sample number; each series keeps its last 500 points by default (**Settings → General**). The legend is under the chart.

- Data is collected whether the terminal or the plotter is showing.
- **The Y axis fits the data**: it spans from the smallest to the largest visible value plus 5 % padding and does not have to include zero. A flat signal gets a small band around its value.
- **Pause** and **Clear** in the display bar act on the plot as well; there are no separate plot buttons. Samples that arrive while paused are skipped, not plotted later.
- At most 16 series are plotted; further ones are ignored.
- Timestamps in the terminal do not interfere: the plotter parses lines as the device sent them.

### Accepted line format

A line is plotted when **every** field in it is a number. Otherwise the whole line is ignored by the plotter (it still appears in the terminal), so ordinary log output can be mixed with data.

- **Separators:** comma, semicolon, space, tab — in any mix; repeated separators and leading/trailing whitespace are fine.
- **Numbers:** decimal, with optional sign, fraction and exponent: `42`, `-1.5`, `+2`, `.5`, `1e3`, `2.5E-1`.
- **Labels:** `label:value`, with no space around the colon. Labelled and unlabelled fields can be mixed in one line.
- Each field is one series. A labelled field is named by its label; an unlabelled one by its position in the line: **Channel 1**, **Channel 2**, …

| Line | Result |
|---|---|
| `512` | one value (Channel 1) |
| `1,2,3` · `1;2;3` · `1 2 3` (spaces or tabs) | three values (Channel 1…3) |
| `temp:21.5,hum:40` | `temp` = 21.5, `hum` = 40 |
| `temp:21.5 hum:40 7` | `temp`, `hum`, and Channel 3 |
| `Temp: 21.5` | ignored — space after the colon |
| `temp:` · `:5` · `a:b` | ignored — empty label or value, non-numeric value |
| `12:30:45` | ignored — so do not print a clock time in data lines |
| `nan` · `inf` · `0x10` · `1.2.3` · `1e999` | ignored — NaN, infinity, hex and out-of-range numbers are not accepted |
| `I (123) tag: msg` · `1,abc,3` | ignored — not all fields are numeric |

### Arduino examples

One channel:

```cpp
void setup() { Serial.begin(115200); }

void loop() {
  Serial.println(analogRead(A0));
  delay(20);
}
```

Several channels (`1,2,3`):

```cpp
void loop() {
  Serial.print(analogRead(A0)); Serial.print(',');
  Serial.print(analogRead(A1)); Serial.print(',');
  Serial.println(analogRead(A2));
  delay(20);
}
```

Named channels (`temp:21.50,hum:40.00`):

```cpp
void loop() {
  Serial.print("temp:"); Serial.print(temperature);
  Serial.print(",hum:"); Serial.println(humidity);
  delay(500);
}
```

ESP32 with `printf`:

```cpp
Serial.printf("x:%d,y:%d,z:%d\n", x, y, z);
```

Tip: a float that is NaN prints as `nan`, which makes the plotter skip that line.

### Exporting the plot

**File → Export Plot as CSV…**, or the export button in the top right corner of the chart, saves the points currently in the plot window (suggested name `serial-plot.csv`). The menu item is disabled while there is no plot data.

```csv
sample,temp,hum
101,21.5,40.0
102,21.6,
103,21.6,41.0
```

The first column is the sample number, then one column per series. A series with no value for a sample leaves its cell empty. Series names containing a comma, quote or line break are quoted.

## Logging and saving

- **Start Logging…** (**⇧⌘L**, or the record button in the display bar) asks for a file and writes received data to it in real time. The suggested name is `serial-YYYYMMDD-HHmmss.log`; an existing file is overwritten. **Stop Logging** (same shortcut and button) ends it. While logging, the status bar shows the file name.
  - **Timestamps off:** the log is the exact bytes received, including ANSI colour sequences.
  - **Timestamps on:** the log is the received text decoded as UTF-8 with the same timestamps as on screen at the start of every line. ANSI colour sequences are still included; very long lines are split as in the terminal.
  - Only received data is logged — not what you send, not the local echo, not flashing-tool output or decoded crash frames. Logging continues while the display is paused and is not affected by the filter or the HEX switch.
  - If writing fails (disk full, volume removed), logging stops and the banner says so.
- **Save Output…** (**⌘S**) saves what the terminal currently shows, as plain text without colours: with the filter applied if one is set, or the HEX dump when the HEX view is on.
- **Export Plot as CSV…** — see [Exporting the plot](#exporting-the-plot).
- **Copy** — select text in the terminal and copy it as usual.

## DTR, RTS and Break

- **DTR** and **RTS** are toggle buttons in the toolbar (also in the Port menu), available while connected. What they do depends on the board: on Arduino Uno-class boards DTR is wired to reset; on ESP32/ESP8266 dev boards DTR and RTS drive the auto-reset circuit (see below); on plain USB-UART adapters they are free outputs.
- Right after connecting both are shown as on, because the driver raises both lines when the port is opened. The exception is a chip's built-in USB-Serial/JTAG port, where SerialDeck releases both immediately — see below.
- The toggles show what SerialDeck last set; the actual line state is not read back from the adapter.
- **Send Break** (Device menu in the toolbar, or the Port menu) holds the TX line low for a fraction of a second. Some devices and bootloaders use a break as an "attention" signal.

## ESP32 reset and bootloader

**Reset ESP32** (**⇧⌘R**) and **ESP32 Bootloader** are in the **Device** menu of the toolbar and in the Port menu. SerialDeck does the right thing for two kinds of boards.

### Boards with a USB-UART chip (CP210x, CH340, FTDI)

Most ESP32 and ESP8266 development boards have an auto-reset circuit: two transistors between the USB-UART chip and the module, so that the PC can press the "EN" and "BOOT" buttons for you.

| Line asserted | Effect on the chip |
|---|---|
| RTS (with DTR off) | EN pulled low — the chip is held in reset |
| DTR (with RTS off) | GPIO0 pulled low — the "boot into bootloader" strap |
| both or neither | nothing — the transistors cancel each other |

- **Reset ESP32** — restarts the chip into your firmware: DTR off, RTS on for 100 ms, RTS off. You see the boot log again.
- **ESP32 Bootloader** — puts the chip into serial download mode using the classic esptool sequence: hold EN low for 100 ms, pull GPIO0 low, release EN, release GPIO0 after 50 ms. At 115200 the chip prints `waiting for download`.

The same is meant to work on ESP8266 boards with this circuit (NodeMCU, Wemos D1 mini). Nothing happens on boards without the circuit, e.g. a bare module on a plain USB-UART adapter — use the board's buttons there.

### Chips with built-in USB-Serial/JTAG (ESP32-C3, S3, C6, H2)

When the board is connected through the chip's own USB port — it shows up as **Espressif USB JTAG/serial (303A:1001)** — there are no transistors: the chip itself interprets DTR and RTS as boot and reset signals.

- **On connect SerialDeck releases RTS and DTR at once** (the toggles show them off). Left raised, they could push the chip into download mode the next time the port is closed or reopened.
- **ESP32 Bootloader** uses a separate sequence for this port (the one esptool calls "USB-JTAG-Serial reset").
- **Reset ESP32** uses the same RTS pulse as above.
- If the chip was put into download mode **with the BOOT button**, a software reset does not leave it — see [Troubleshooting](#esp32-stays-in-download-mode-after-flashing).

After either action both DTR and RTS are off. SerialDeck itself only enters the bootloader here; to write firmware use [Flashing firmware](#flashing-firmware), which does its own reset. To leave download mode, use Reset ESP32 or press the EN / RESET button.

## Flashing firmware

![Flash Firmware sheet: tool switch, tool status line, firmware file with its offset, options and the progress bar](images/flash.png)

SerialDeck flashes boards by running the standard command-line tools for you: **esptool** for ESP32 / ESP8266 and **avrdude** for AVR-based Arduino boards. It builds the command line, shows the output and progress, and takes care of the serial connection. It does not build firmware — you need the `.bin` or `.hex` produced by the Arduino IDE, PlatformIO, ESP-IDF or ESPHome.

### Installing the tools

The tools are not part of SerialDeck:

```sh
brew install esptool avrdude
```

SerialDeck looks for each tool in this order and uses the first copy that can run:

| | esptool | avrdude |
|---|---|---|
| 1 | The custom path from **Settings → Tools**, if set | The custom path from **Settings → Tools**, if set |
| 2 | `esptool` or `esptool.py` on your `PATH`, then in `/opt/homebrew/bin` and `/usr/local/bin` | `avrdude` on your `PATH`, then in `/opt/homebrew/bin` and `/usr/local/bin` |
| 3 | The Arduino IDE's ESP32 / ESP8266 package (`~/Library/Arduino15/…`, newest version) | The Arduino IDE's copy (`~/Library/Arduino15/…`, newest version), with its own `avrdude.conf` |
| 4 | PlatformIO (`~/.platformio/…`) | PlatformIO (`~/.platformio/…`), with its own `avrdude.conf` |

**Settings → Tools** shows which copy was found and its version, or what is wrong, and lets you enter a path or pick the file with **Choose…**. The flash sheet shows the same status line for the tool in use, with an **Open Settings…** button when the tool is missing. A custom path that does not point to a runnable file is ignored. esptool 4.x and 5.x are both supported.

### Opening the sheet and choosing the tool

Select the port, then **Port → Flash Firmware…** or **Device → Flash Firmware…** in the toolbar. You do not need to be connected. The sheet names the port it will use.

| Mode | What it does |
|---|---|
| **Auto** | Picks the tool from the USB ID when that is unambiguous: Espressif's own USB ID (vendor `303A`) means ESP; a genuine Arduino Uno, Mega 2560, Leonardo or Micro means AVR, with that board preselected. The sheet then says "Detected by USB ID". |
| **ESP (esptool)** | Forces the ESP form. |
| **AVR (avrdude)** | Forces the AVR form. |

Generic adapters (CH340, CP210x, FTDI…) can sit in front of anything, so in Auto mode the sheet offers **Detect** for them. Detect asks the device itself: first esptool reads the chip information; if no ESP answers, avrdude tries to read the signature of an ATmega328P bootloader at 115200 baud (Uno, Nano) and then at 57600 (Nano with the old bootloader). The result is shown as "Detected by probing: …" and the matching form is selected. **Detect resets the board**, possibly more than once. If nothing answers, choose ESP or AVR yourself.

### ESP32 / ESP8266

1. **Add File…** — choose one or more `.bin` files. Each gets a row with its flash **offset**, which you can edit (`0x10000` or decimal `65536`). Remove a row with its ⊖ button.
2. Check the offsets. They are suggested from the file name only:

   | File name | Suggested offset |
   |---|---|
   | `*.factory.bin`, or a name containing `merged` (a complete image) | `0x0` |
   | `bootloader*.bin` | left empty — it depends on the chip, so type it yourself: `0x1000` for ESP32 and ESP32-S2, `0x2000` for ESP32-P4 and C5, `0x0` for ESP32-S3, C3, C6 and H2. Flash refuses to start while an offset is missing |
   | `partitions*.bin` | `0x8000` |
   | `boot_app0.bin` | `0xe000` |
   | anything else (the application) | `0x10000` |

   A wrong offset leaves the board unable to boot. If in doubt, flash the single complete image your build system produces (`firmware.factory.bin`, "merged" binary) at `0x0`.
3. **Baud rate** for the transfer: 115200, 230400, 460800 (default) or 921600. Lower it if flashing fails halfway.
4. **Erase all flash before writing** — also wipes saved settings (NVS), Wi-Fi credentials and file systems. Leave it off to keep them.
5. Press **Flash**.

The image's own flash mode, frequency and size settings are kept, the chip type is detected automatically, and the chip is reset into the new firmware when the job ends.

Other actions in the ESP form:

- **Chip Info** — reads the chip type, MAC address and flash size and shows them at the bottom of the sheet.
- **Erase Flash…** — erases the entire chip after a confirmation. The firmware and all stored data are gone.
- **Back Up Flash…** — reads the whole flash into a file (suggested name `flash-backup.bin`). The size is taken from the detected flash size; expect this to take minutes for large chips. The backup can be written back later as a single file at offset `0x0`.

### Arduino AVR boards

1. **Choose…** — pick the `.hex` file (in the Arduino IDE: *Sketch → Export Compiled Binary*).
2. **Board** — pick the board. This sets the chip, the bootloader protocol and its speed:

   | Board | Chip | Protocol | Baud |
   |---|---|---|---|
   | Arduino Uno | ATmega328P | arduino | 115200 |
   | Arduino Nano | ATmega328P | arduino | 115200 |
   | Arduino Nano (old bootloader) | ATmega328P | arduino | 57600 |
   | Arduino Mega 2560 | ATmega2560 | wiring | 115200 |
   | Arduino Leonardo | ATmega32U4 | avr109 | 57600 |
   | Arduino Micro | ATmega32U4 | avr109 | 57600 |
   | Arduino Pro Mini (5V, 16 MHz) | ATmega328P | arduino | 57600 |

3. Press **Flash**.

For **Leonardo and Micro** SerialDeck first opens the port at 1200 baud and closes it, which restarts the board into its bootloader. The board then reappears, usually under a different port name; SerialDeck waits up to five seconds for the new port and flashes that one. Keep other boards from being plugged in during those seconds.

Boards that do not use these bootloaders — the Nano Every, boards programmed through an ISP programmer — are not supported.

### While the tool runs

- **The session disconnects** from the port so that the tool can use it, and **reconnects when the job ends** if it was connected before. If the board is still rebooting at that moment, SerialDeck keeps trying, as with auto-reconnect.
- The command line (starting with `$`) and the tool's output appear **dimmed in the terminal**. Progress redraws are collapsed, so a progress bar ends up as one line.
- The sheet shows a **progress bar** and the tool's latest line. Progress restarts for each file and each phase (write, verify).
- **Cancel** stops the tool. A cancelled write leaves the flash half-written; flash again.
- The sheet cannot be closed while a job is running.
- The result is shown in the sheet: "Finished successfully", or the failure with the tool's exit status — the reason is in the terminal output. If esptool could not reach the chip at all, the sheet adds how to enter download mode by hand.
- The files, offsets, baud rate, board and mode you chose are **remembered for each port**.

## Decoding crashes

![Terminal with an ESP32 backtrace and the decoded frames below it](images/crash-decoder.png)

When ESP32 firmware crashes it prints addresses instead of function names:

```
Backtrace: 0x400d1234:0x3ffb1f20 0x400d5678:0x3ffb1f40
```

SerialDeck can translate them on the spot:

1. Select the port, then **Port → Decode Crashes with ELF…** (also in the **Device** menu of the toolbar).
2. Choose the `.elf` file **of the firmware that is running on the device** — it sits next to the `.bin` in the build folder (PlatformIO: `.pio/build/<env>/firmware.elf`; the Arduino IDE and ESP-IDF put it in their build directory). An ELF from a different build gives wrong names.
3. From now on, every crash line is followed by the decoded frames in magenta — function, file and line, including inlined calls:

   ```
     0x400d1234: readSensor() at src/sensor.cpp:42
     0x400d5678: loop() at src/main.cpp:17
   ```

What is recognised:

- **Xtensa chips** (ESP32, S2, S3): lines containing `Backtrace:` — the program-counter address of each `PC:SP` pair.
- **RISC-V chips** (C3, C6, H2): the register dump — the `MEPC` and `RA` values.
- ESP8266 `>>>stack>>>` dumps are not decoded.

Good to know:

- Decoding uses `addr2line` from an ESP32 toolchain installed by PlatformIO or the Arduino IDE; it is found automatically and listed under **Settings → Tools**. If none is installed, the banner says so once.
- Frames that cannot be resolved (typically code in the chip's ROM) are left out.
- The ELF is remembered for each port, also between launches. The menu shows **Stop Decoding Crashes (file name)** while one is set; choose it to turn decoding off. After rebuilding the firmware to the same path nothing needs to be re-selected.
- The decoded lines are added a moment after the crash line, so on a busy stream a few device lines may come in between. They are not written to the log file.

## Auto-reconnect

On by default (**Settings → General**). If the device disappears while connected — cable unplugged, board re-enumerated after a reset — the banner reports it, the state changes to "Waiting for …", and the app checks twice a second whether the same device path is back. When it is, the session reconnects with the same settings.

- **Disconnect** (**⌘D**) while waiting stops the waiting.
- With auto-reconnect off, the session simply becomes disconnected and the banner says "Device disconnected".
- The device must come back under the same `/dev/cu.*` name. If macOS gives it a different name (some adapters are named after the USB port they are plugged into), pick the new entry and connect manually.
- Auto-reconnect does not help against another program taking the port: disconnect manually before flashing from another program.

## Windows and tabs

- **⌘N** opens a new window, **⌘T** a new tab in the current window.
- Every tab or window is an independent session with its own port, settings, terminal and plotter — handy for watching two boards talk to each other. The window title is the name of the selected port.
- One port can be open in only one session at a time.
- Shared by all windows: the Settings, the macros and the send history.

## Settings

**⌘,** opens the Settings window.

**General**

| Setting | Default | Notes |
|---|---|---|
| Font size | 12 pt | 8–32 pt; the font is the system monospaced font |
| Scrollback lines | 10 000 | minimum 100 |
| Plot window (points) | 500 | minimum 10 |
| Reconnect automatically when the device comes back | on | |
| Local echo of sent data | off | |
| Default line ending | LF | applies to new windows |
| Show timestamps | off | applies to new windows |

**Macros** — the list of macros (name and text to send), with add and delete.

**Tools** — for [flashing](#installing-the-tools) and [crash decoding](#decoding-crashes):

| Section | Contents |
|---|---|
| esptool | Optional custom path (type it or **Choose…**), and the copy in use with its version — or why none can be used |
| avrdude | The same for avrdude |
| addr2line | The toolchain copies found for Xtensa and RISC-V; there is nothing to configure |

The app follows the system light/dark appearance and the system language (English, Russian, German, Spanish, Simplified Chinese).

## Menus and keyboard shortcuts

| Menu | Item | Shortcut |
|---|---|---|
| File | New Window | ⌘N |
| File | New Tab | ⌘T |
| File | Save Output… | ⌘S |
| File | Export Plot as CSV… | |
| File | Start Logging… / Stop Logging | ⇧⌘L |
| File | Send File… | |
| Edit | Find… | ⌘F |
| Edit | Find Next | ⌘G |
| Edit | Find Previous | ⇧⌘G |
| Edit | Clear Output | ⌘K |
| View | Terminal | ⌘1 |
| View | Plotter | ⌘2 |
| View | Show as HEX | |
| View | Timestamps | |
| View | Autoscroll | |
| View | Pause | |
| Port | Connect / Disconnect | ⌘D |
| Port | DTR | |
| Port | RTS | |
| Port | Send Break | |
| Port | Reset ESP32 | ⇧⌘R |
| Port | ESP32 Bootloader | |
| Port | Flash Firmware… | |
| Port | Decode Crashes with ELF… | |
| Port | Stop Decoding Crashes (file) — only while an ELF is set | |
| SerialDeck | Settings… | ⌘, |

The **Device** menu in the toolbar repeats Reset ESP32, ESP32 Bootloader, Send Break, Flash Firmware… and the crash-decoding items.

In the input field: **Return** sends, **↑** / **↓** browse the history.

## Troubleshooting

### "The port is in use by another application"

Another program holds the port: the Arduino IDE Serial Monitor or Plotter, PlatformIO / ESP-IDF monitor, `screen`, a running upload, or another SerialDeck tab. Close it or disconnect there, then connect again. The reverse also applies: uploads from the Arduino IDE fail while SerialDeck is connected to the board.

### The board does not appear in the port list

- **Charge-only cable.** Many USB cables have no data wires. Try a cable that is known to transfer data.
- **Missing driver.** Boards with CH340/CH341 or CP210x USB-UART chips need a driver on some macOS versions. Recent macOS releases include drivers for the common chips; if the board still does not show up, install the chip vendor's driver (WCH for CH34x, Silicon Labs for CP210x).
- **Check whether macOS sees the device at all:** run `ls /dev/cu.*` in Terminal before and after plugging in. If nothing new appears, the problem is the cable, the driver or the board — not SerialDeck.
- On Mac laptops, macOS may ask whether to allow a new USB accessory to connect; the device stays invisible until you allow it.

### Garbage or `�` characters instead of text

The baud rate does not match. Set the rate used in `Serial.begin(...)`. Common cases:

- ESP8266 boot messages are at **74880**, the sketch output usually at 115200 — either one looks like garbage at the other rate.
- ESP32 boot log and ESP-IDF default: 115200. Older Arduino examples: 9600.
- If the rate is right, check data bits / parity / stop bits in Port Settings (almost always 8-N-1).
- Binary protocols are not text — use the HEX view.

### ESP32 is stuck in the bootloader or does not start

- **`waiting for download` and nothing else** — the chip is in download mode. Use Reset ESP32 (**⇧⌘R**) or press the EN / RESET button. If that does not help, see the next entry.
- **No output at all after connecting (board with a USB-UART chip)** — the chip may be held in reset by the control lines: RTS on with DTR off keeps EN low. Set DTR and RTS to the same state, or use Reset ESP32.
- **It enters the bootloader on every reset** — GPIO0 is being held low: DTR on with RTS off, a pressed BOOT button, or something wired to GPIO0.
- **Reset ESP32 does nothing** — the board has no auto-reset circuit, or its EN capacitor is unusually large for the 100 ms pulse. Use the EN button.

### ESP32 stays in download mode after flashing

Seen on boards connected through the built-in USB-Serial/JTAG port (ESP32-C3 / S3): if download mode was entered **by hand with the BOOT button**, the reset that esptool performs after flashing — and Reset ESP32 — leaves the chip in download mode. The boot log shows `boot:0x20 (DOWNLOAD…)` followed by `waiting for download`.

With esptool 5 or newer SerialDeck avoids this by itself: on these ports it asks esptool to finish with a watchdog reset, which does start the firmware. With an older esptool, or after **Reset ESP32** / a manual RTS pulse, press the board's **RESET (EN)** button once, without holding BOOT.

### Flashing fails: "Failed to connect" / "No serial data received"

esptool could not get the chip into download mode by itself. This happens when the firmware on the chip is crash-looping or has reconfigured the USB port, and on boards without an auto-reset circuit.

Enter download mode by hand: **hold BOOT, press and release RESET (EN), release BOOT**, then press **Flash** again. (SerialDeck shows this hint in the sheet when it recognises the failure.) After a flash done this way, press RESET once — see the previous entry.

Other things to check: the right port is selected, no other program holds it, and the cable carries data. Try a lower baud rate in the sheet if the connection succeeds but the transfer breaks off.

### The board boot-loops after flashing: "Detected size(4096k) smaller than the size in the binary image header(8192k)"

The firmware was built for a larger flash chip than the board has (here: built for 8 MB, the board has 4 MB). Flashing succeeds, but the bootloader refuses to continue and restarts over and over.

Use **Chip Info** to see the board's real flash size, then rebuild the firmware with that size (the board or flash-size setting in your build system) and flash again.

### ESPHome device ends up in safe mode

ESPHome counts boots that end too early. Several quick resets in a row — repeated Reset ESP32, Detect, reconnect cycles, flashing attempts — can add up to its limit, after which the device starts in safe mode with most of your configuration inactive. Let it run undisturbed for a minute (the counter is cleared after a successful boot) and reset it once more.

### "avrdude cannot be run: Bad CPU type in executable"

On a Mac with Apple silicon and without Rosetta, an Intel-only copy of avrdude does not start. The avrdude that comes with the Arduino IDE can be such a copy. Install a native one and SerialDeck will prefer it:

```sh
brew install avrdude
```

Or point **Settings → Tools** at a native copy.

### esptool or avrdude "not found" although it is installed

Apps started from Finder do not see the `PATH` from your shell profile. SerialDeck adds `/opt/homebrew/bin` and `/usr/local/bin` itself; a tool installed anywhere else (a Python virtual environment, `pipx`, a custom prefix) must be entered in **Settings → Tools**. A script whose Python interpreter no longer exists is treated as not runnable.

### Crashes are not decoded

- No ELF is set for this port — check for **Stop Decoding Crashes (…)** in the Port menu.
- The banner says addr2line was not found — install the ESP32 platform in PlatformIO or the ESP32 core in the Arduino IDE; **Settings → Tools** shows what was found.
- The ELF does not belong to the running firmware — the frames are missing or name the wrong functions.
- The crash is from an ESP8266, or the firmware prints the backtrace in a different format.

### The board restarts when I connect

Normal for Arduino Uno-class boards: opening the port toggles DTR, which is wired to the reset pin so that uploads work without pressing a button.

### The session keeps "Waiting for …" although the board is plugged in again

The device came back under a different `/dev/cu.*` name, or another program grabbed the port first. Pick the port in the picker and connect manually.

### `/dev/cu.*` vs `/dev/tty.*`

macOS creates two device nodes per serial port. `/dev/tty.*` is the "dial-in" node: opening it waits for the carrier-detect signal, which most boards never raise, so programs can hang on it. `/dev/cu.*` is the "callout" node and opens immediately. SerialDeck lists only `/dev/cu.*`; if another tool's instructions mention `/dev/tty.usbserial-0001`, the port to pick here is the one whose path is `/dev/cu.usbserial-0001`.

### Permission and security prompts

- **First launch is blocked by Gatekeeper** — releases are not notarized yet; see [First launch](../README.md#first-launch-the-gatekeeper-prompt) in the README.
- Serial ports need no special permission on macOS, and SerialDeck is not sandboxed. A "permission denied" error on a port means the device node's file permissions do not allow your user to open it — unusual for USB adapters.
- When you save a log or output to Desktop, Documents or Downloads for the first time, or pick firmware from there, macOS may ask whether SerialDeck may access that folder. Allow it, or use another location.

## Hardware check-list

A manual check with real boards, for after building or changing the app. The last column records what was done for version 0.1.0 on 2026-11-15; everything else is covered by automated tests only.

| # | Check | Status for 0.1.0 |
|---|---|---|
| 1 | A board or adapter plugged in over USB appears in the list with its name and VID:PID, and disappears when unplugged | Done: FT232R adapter, ESP32-C3, ESP32-S3. Not yet: an Arduino board |
| 2 | At 115200 the ESP32 boot log is readable and log colours are displayed | Done: ESP32-S3 (coloured ESPHome logs), ESP32-C3 (log stream) |
| 3 | Reset ESP32 restarts the board; ESP32 Bootloader produces `waiting for download` | Done over built-in USB-Serial/JTAG (ESP32-C3, ESP32-S3). Not yet: a classic auto-reset board (CP210x / CH340) |
| 4 | Unplug and re-plug the cable — the session reconnects by itself | Done: ESP32-S3 |
| 5 | Numeric output is drawn in the plotter | Done with an FT232R in loopback (TX wired to RX). Not yet: `Serial.println(analogRead(A0))` from a real sketch |
| 6 | A recorded log file matches what was on screen | Not yet |
| 7 | Send and receive, UTF-8 text, RX / TX counters | Done: FT232R in loopback |
| 8 | Timestamps, filter, HEX view, Pause, Clear, manual RTS | Done: ESP32-S3 (Pause and Clear on ESP32-C3) |
| 9 | Flash Firmware: tool found, Chip Info, full flash with progress, failure reporting, reconnect | Done: ESP32-S3 with esptool 5.6 |
| 10 | Erase Flash, Back Up Flash, Detect | Not yet |
| 11 | AVR flashing with avrdude, including the Leonardo / Micro 1200-baud reset | Not yet |
| 12 | Crash decoding with the firmware's ELF | Done: ESP32-S3, a real backtrace |
| 13 | Non-standard baud rates (74880, a custom value), Send Break | Not yet |
