// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Alexey Pazyuk

import SwiftUI
import SerialText

struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralSettings().tabItem { Label("General", systemImage: "gearshape") }
            MacroSettings().tabItem { Label("Macros", systemImage: "keyboard") }
            ToolSettings().tabItem { Label("Tools", systemImage: "wrench.and.screwdriver") }
        }
        .frame(width: 500)
    }
}

private struct GeneralSettings: View {
    @AppStorage(Pref.fontSize) private var fontSize = 12.0
    @AppStorage(Pref.scrollback) private var scrollback = 10_000
    @AppStorage(Pref.lineEnding) private var lineEnding = LineEnding.lf.rawValue
    @AppStorage(Pref.timestamps) private var timestamps = false
    @AppStorage(Pref.autoReconnect) private var autoReconnect = true
    @AppStorage(Pref.localEcho) private var localEcho = false
    @AppStorage(Pref.plotWindow) private var plotWindow = 500

    var body: some View {
        Form {
            Section("Display") {
                Stepper("Font size: \(Int(fontSize)) pt", value: $fontSize, in: 8...32)
                TextField("Scrollback lines", value: $scrollback, format: .number.grouping(.never))
                TextField("Plot window (points)", value: $plotWindow, format: .number.grouping(.never))
            }
            Section("Connection") {
                Toggle("Reconnect automatically when the device comes back", isOn: $autoReconnect)
                Toggle("Local echo of sent data", isOn: $localEcho)
            }
            Section("New Windows") {
                Picker("Default line ending", selection: $lineEnding) {
                    Text("No Line Ending").tag(LineEnding.none.rawValue)
                    Text(verbatim: "LF").tag(LineEnding.lf.rawValue)
                    Text(verbatim: "CR").tag(LineEnding.cr.rawValue)
                    Text(verbatim: "CRLF").tag(LineEnding.crlf.rawValue)
                }
                Toggle("Show timestamps", isOn: $timestamps)
            }
        }
        .formStyle(.grouped)
    }
}

private struct MacroSettings: View {
    @AppStorage(Pref.macros) private var macrosJSON = "[]"

    var body: some View {
        // The JSON string in UserDefaults is the single source of truth; edits rewrite it.
        let macros = Binding(get: { Macro.decode(macrosJSON) }, set: { macrosJSON = Macro.encode($0) })
        Form {
            Section {
                ForEach(macros) { $macro in
                    HStack {
                        TextField("Name", text: $macro.name).frame(width: 130).accessibilityLabel("Name")
                        TextField("Text to send", text: $macro.text).font(.system(.body, design: .monospaced))
                            .accessibilityLabel("Text to send")
                        Button(role: .destructive) {
                            macros.wrappedValue.removeAll { $0.id == macro.id }
                        } label: {
                            Label("Delete", systemImage: "minus.circle")
                        }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .help("Delete")
                        .accessibilityLabel("Delete")
                    }
                    .labelsHidden()
                }
                Button { macros.wrappedValue.append(Macro()) } label: { Label("Add Macro", systemImage: "plus") }
            } footer: {
                Text("Macros appear as buttons above the send field. Escapes such as \\n and \\x41 work, and the current line ending is appended.")
            }
        }
        .formStyle(.grouped)
    }
}
