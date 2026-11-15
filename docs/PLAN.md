# SerialDeck — план разработки

> **Это исходный план разработки, сохранённый как исторический документ.** С тех пор проект изменился: например, появились прошивка через esptool/avrdude и расшифровка сбоев, а распространение идёт только через GitHub Releases.
> Актуальное состояние описано в [README](../README.ru.md), [руководстве пользователя](USER_GUIDE.ru.md) и [ARCHITECTURE.md](ARCHITECTURE.md).

Нативный macOS serial monitor / terminal для Arduino, ESP32, ESP8266 и любых UART-устройств.
Swift 6, SwiftUI + AppKit (NSTextView), macOS 14+, без сторонних зависимостей.

## 1. Что берём у существующих приложений

| Источник | Что берём |
|---|---|
| Arduino IDE Serial Monitor / Plotter | простота: порт + baud + строка отправки + line ending; timestamps; autoscroll; плоттер по формату `a,b,c` и `label:value` |
| ESP-IDF monitor / PlatformIO monitor | ANSI-цвета логов, авто-переподключение после reset/прошивки, сброс платы через DTR/RTS, вход в bootloader, baud 74880 для ESP8266 |
| CoolTerm | HEX-вид, отправка HEX, запись лога в файл, ручное управление DTR/RTS, произвольный baud, макросы |
| Serial (Decisive Tactics), SerialTools | нативный вид macOS, вкладки/несколько окон, имена USB-устройств (VID/PID), hot-plug |
| tio / minicom / PuTTY | авто-reconnect, send break, escape-последовательности при вводе (`\n`, `\x41`), история команд |
| Serial Studio | живой график нескольких каналов |

Сознательно НЕ делаем в v1 (добавить по запросу): прошивка (esptool/avrdude), декодер ESP exception
(нужен toolchain addr2line), полноценная эмуляция VT100 (курсор, экранные приложения),
сетевые порты (TCP/Telnet/RFC2217), BLE, скрипты, sandbox/App Store, нотаризация.

## 2. Функции v1

**Подключение**
- Список портов через IOKit (`/dev/cu.*`), имя USB-продукта, VID:PID, серийный номер; hot-plug обновление.
- Настройки: baud (стандартные 300…2 000 000 + 74880 + произвольный), data bits 5–8, parity N/E/O, stop bits 1/2, flow control none/RTS-CTS/XON-XOFF.
- Настройки запоминаются для каждого порта (UserDefaults).
- Авто-переподключение, когда устройство исчезло и появилось снова (вкл. по умолчанию).
- DTR / RTS вручную, Send Break, «Reset ESP32» (EN через RTS), «ESP32 Bootloader» (последовательность esptool).
- Эксклюзивное открытие порта (TIOCEXCL), понятные ошибки (занят, нет прав, отключён).

**Приём / отображение**
- Текстовый вид с ANSI SGR цветами (16/256/truecolor, bold, reset), прочие escape-последовательности вырезаются.
- HEX-вид (offset + hex + ASCII).
- Временные метки на начало строки (HH:mm:ss.SSS), переключаемые.
- Autoscroll (сам отключается при прокрутке вверх — через кнопку), пауза, очистка.
- Поиск ⌘F (нативный find bar NSTextView), фильтр-строка (показывать только строки с подстрокой).
- Ограничение scrollback (по умолчанию 10 000 строк), настраиваемый моноширинный шрифт/размер.
- Корректный UTF-8 на границах чанков; невалидные байты → U+FFFD.

**Отправка**
- Строка ввода, Enter — отправить; line ending None/LF/CR/CRLF.
- История команд (↑/↓), режим HEX (`DE AD BE EF`, `0xDE,0xAD`), escape-последовательности в текстовом режиме (`\n \r \t \\ \xNN`).
- Макросы (быстрые кнопки, редактируются в настройках), отправка файла.
- Локальное эхо (опция).

**Плоттер**
- Swift Charts, формат Arduino Serial Plotter: числа через `,` `;` пробел или tab, опционально `label:value`.
- Окно последних N точек (по умолчанию 500), легенда, пауза, очистка.

**Лог и экспорт**
- Запись в файл в реальном времени (сырой текст, с метками времени если включены), сохранение содержимого окна, копирование.

**Приложение**
- Несколько окон/вкладок (каждое — отдельная сессия), меню и горячие клавиши, окно настроек, светлая/тёмная тема системы.
- Локализация: en (базовая), ru, de, es, zh-Hans через String Catalog (`Localizable.xcstrings`).

Горячие клавиши: ⌘K очистить · ⌘D подключить/отключить · ⌘F поиск · ⌘T новая вкладка · ⌘N новое окно ·
⌘S сохранить вывод · ⇧⌘L запись лога · ⇧⌘R Reset ESP32 · ⌘1 терминал · ⌘2 плоттер · ⌘, настройки.

## 3. Архитектура

```
Package.swift            SwiftPM-пакет SerialKit (чистая логика, тестируется `swift test`)
Sources/SerialIO/        порт (termios/POSIX), поиск портов (IOKit)
Sources/SerialText/      ANSI, UTF-8 декодер, HEX, плоттер-парсер, история, line endings
Tests/SerialIOTests/     тесты через pty (openpty) — железо не нужно
Tests/SerialTextTests/
App/                     SwiftUI-приложение SerialDeck (+ Localizable.xcstrings, Assets)
AppTests/                тесты Session через pty
project.yml              XcodeGen → SerialDeck.xcodeproj (не коммитится)
Makefile                 gen / build / test / run
docs/                    PLAN, USER_GUIDE (en, ru), ARCHITECTURE
.github/workflows/ci.yml
```

Поток данных: `SerialPort.bytes (AsyncStream<Data>)` → `Session` (@MainActor @Observable) →
`UTF8StreamDecoder` → `ANSIParser` → `TerminalView` (NSTextView, добавление атрибутных строк пачками ~30 Гц)
и параллельно → `LineAssembler` → `PlotParser` → `PlotterView`; сырые байты → HEX-вид и файл лога.

Отладка без железа: переменная окружения `SERIALDECK_EXTRA_PORTS=/dev/ttys003,/dev/ttys004`
добавляет в список произвольные пути (pty, socat).

## 4. Контракт публичного API (обязателен для агентов)

### SerialIO
```swift
public struct PortInfo: Identifiable, Hashable, Sendable {
    public let path: String            // "/dev/cu.usbserial-0001"
    public let name: String            // usbProduct ?? последний компонент пути без "cu."
    public let vendorID: Int?, productID: Int?
    public let serialNumber: String?
    public var id: String { path }
    public init(path: String, name: String, vendorID: Int? = nil, productID: Int? = nil, serialNumber: String? = nil)
}
public enum PortDiscovery {
    public static func ports() -> [PortInfo]                                    // отсортировано по path
    public static func updates(interval: Duration = .seconds(1)) -> AsyncStream<[PortInfo]> // сразу текущее, затем только изменения
}
public enum Parity: String, CaseIterable, Codable, Sendable { case none, even, odd }
public enum FlowControl: String, CaseIterable, Codable, Sendable { case none, rtscts, xonxoff }
public struct PortSettings: Codable, Hashable, Sendable {
    public var baudRate = 115200, dataBits = 8, stopBits = 1
    public var parity = Parity.none, flowControl = FlowControl.none
    public init(...)                                                             // все параметры с дефолтами
    public static let standardBaudRates: [Int]
}
public enum SerialError: Error, LocalizedError, Equatable {
    case openFailed(path: String, errno: Int32), configurationFailed(errno: Int32)
    case writeFailed(errno: Int32), notOpen
}
public final class SerialPort: @unchecked Sendable {
    public let path: String
    public init(path: String, settings: PortSettings = .init())
    public var isOpen: Bool { get }
    public func open() throws
    public func close()                                 // идемпотентно; завершает bytes
    public let bytes: AsyncStream<Data>                 // один потребитель; завершается при close() или пропаже устройства
    public func write(_ data: Data) throws              // блокирует до полной записи
    public func apply(_ settings: PortSettings) throws  // смена на лету
    public func setDTR(_ on: Bool) throws
    public func setRTS(_ on: Bool) throws
    public func sendBreak() throws
    public func resetESP32() async throws               // DTR=0,RTS=1 → 100 мс → RTS=0
    public func enterESP32Bootloader() async throws     // классическая последовательность esptool
}
```

### SerialText
```swift
public enum ANSIColor: Hashable, Sendable { case standard(UInt8) /*0…15*/, palette(UInt8), rgb(UInt8, UInt8, UInt8) }
public struct TextStyle: Hashable, Sendable { public var foreground: ANSIColor?, background: ANSIColor?; public var bold = false, underline = false, dim = false, italic = false, inverse = false; public init() }
public struct StyledRun: Hashable, Sendable { public var text: String; public var style: TextStyle }
public struct ANSIParser: Sendable {            // состояние сохраняется между чанками (в т.ч. оборванная escape-последовательность)
    public init()
    public mutating func parse(_ text: String) -> [StyledRun]   // SGR → стиль; остальные CSI/OSC вырезаются; \r\n → \n, одиночный \r удаляется
}
public struct UTF8StreamDecoder: Sendable { public init(); public mutating func decode(_ data: Data) -> String }
public struct LineAssembler: Sendable {         // текст → законченные строки без терминатора
    public init()
    public mutating func feed(_ text: String) -> [String]
    public var pending: String { get }
}
public struct LinePrefixer: Sendable {          // вставляет prefix() в начало каждой строки потока (метки времени)
    public init()
    public mutating func apply(_ text: String, prefix: () -> String) -> String
}
public enum HexFormatter {
    public static func dump(_ data: Data, offset: Int = 0, bytesPerRow: Int = 16) -> String  // "00000000  48 65 …  |He…|\n"
    public static func parse(_ text: String) throws -> Data     // "DE AD", "dead", "0xDE,0xAD"; ошибка HexError.invalid(String)
}
public enum LineEnding: String, CaseIterable, Codable, Sendable { case none, lf, cr, crlf; public var data: Data { get } }
public enum EscapeDecoder { public static func decode(_ text: String) -> Data }   // \n \r \t \0 \\ \xNN, остальное как UTF-8
public struct PlotValue: Hashable, Sendable { public var label: String?; public var value: Double }
public enum PlotParser { public static func parse(_ line: String) -> [PlotValue]? }  // nil если в строке есть нечисловые поля или она пуста
public struct SendHistory: Codable, Sendable {
    public init(limit: Int = 100)
    public private(set) var items: [String]
    public mutating func add(_ s: String)       // без пустых и подряд идущих дублей; сбрасывает курсор
    public mutating func previous() -> String?  // ↑
    public mutating func next() -> String?      // ↓ ; после последнего → "" 
}
```

## 5. Тесты

- **SerialTextTests** (Swift Testing): ANSI (цвета, сброс, разрыв escape между чанками, вырезание не-SGR), UTF-8 на границах чанков, LineAssembler (`\n`, `\r\n`, хвост), LinePrefixer, HEX dump/parse (+ошибки), EscapeDecoder, PlotParser (все разделители, метки, мусор), SendHistory.
- **SerialIOTests**: пара pty через `openpty` — open/read/write, close завершает поток, закрытие master завершает поток (эмуляция выдёргивания), apply настроек, ошибка для несуществующего пути, PortDiscovery не падает.
- **AppTests**: `Session` поверх pty — подключение, приём текста в буфер, отправка с line ending, HEX-отправка, авто-reconnect.
- **Локализация**: тест, что в `Localizable.xcstrings` каждый ключ переведён на все 5 языков (state = translated).
- **CI**: GitHub Actions macOS — `swift test`, `xcodegen`, `xcodebuild build test`.
- Ручной чек-лист с реальной платой — в `docs/USER_GUIDE.md` (раздел Troubleshooting) и ниже в п. 8.

## 6. Документация

`README.md` (en) + `README.ru.md`, `docs/USER_GUIDE.md` + `docs/USER_GUIDE.ru.md`, `docs/ARCHITECTURE.md`
(модули, поток данных, как добавить язык, как тестировать без железа), `CHANGELOG.md`.

## 7. Этапы и агенты

| Этап | Агент | Результат |
|---|---|---|
| 0 | главный | план, каркас (Package.swift, project.yml, Makefile), проверка сборки пустого приложения |
| 1 ∥ | **IO** | `Sources/SerialIO`, `Tests/SerialIOTests` |
| 1 ∥ | **Text** | `Sources/SerialText`, `Tests/SerialTextTests` |
| 2 ∥ | **UI** | `App/`, `AppTests/`, локализация на 5 языков |
| 2 ∥ | **Docs** | README, USER_GUIDE, ARCHITECTURE, CHANGELOG, CI |
| 3 | главный | интеграция, `make test`, запуск приложения с pty, сверка документации с фактом |

## 8. Ручная проверка на железе (после сборки)

1. Arduino Uno / ESP32 по USB появляется в списке с именем и VID:PID, при выдёргивании исчезает.
2. 115200: лог загрузки ESP32 читается, цвета ESP-IDF отображаются.
3. Reset ESP32 перезагружает плату; Bootloader даёт `waiting for download`.
4. Выдернуть и вставить кабель — сессия переподключается сама.
5. `Serial.println(analogRead(A0))` рисуется в плоттере.
6. Запись лога в файл совпадает с экраном.
