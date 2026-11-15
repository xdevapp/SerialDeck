// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Alexey Pazyuk

import SwiftUI
import SerialText

struct SendBar: View {
    @Bindable var session: Session
    @State private var text = ""
    @FocusState private var focused: Bool
    @AppStorage(Pref.macros) private var macrosJSON = "[]"

    var body: some View {
        let macros = Macro.decode(macrosJSON)
        VStack(alignment: .leading, spacing: 6) {
            if !macros.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(macros) { macro in
                            Button(macro.name.isEmpty ? macro.text : macro.name) { session.sendMacro(macro.text) }
                                .help(macro.text)
                        }
                    }
                }
                .controlSize(.small)
            }
            HStack(spacing: 8) {
                Group {
                    if session.sendMode == .hex {
                        TextField("HEX bytes, e.g. DE AD BE EF", text: $text)
                    } else {
                        TextField("Text to send (\\n, \\t, \\x41 escapes allowed)", text: $text)
                    }
                }
                .textFieldStyle(.roundedBorder)
                .font(.system(.body, design: .monospaced))
                .focused($focused)
                .accessibilityLabel("Text to send")
                .onSubmit(submit)
                .onKeyPress(.upArrow) {
                    if let previous = session.history.previous() { text = previous }
                    return .handled
                }
                .onKeyPress(.downArrow) {
                    if let next = session.history.next() { text = next }
                    return .handled
                }

                Picker("Line ending", selection: $session.lineEnding) {
                    Text("No Line Ending").tag(LineEnding.none)
                    Text(verbatim: "LF").tag(LineEnding.lf)
                    Text(verbatim: "CR").tag(LineEnding.cr)
                    Text(verbatim: "CRLF").tag(LineEnding.crlf)
                }
                .labelsHidden()
                .fixedSize()
                .disabled(session.sendMode == .hex)
                .help("Line ending appended to sent text")

                Picker("Send mode", selection: $session.sendMode) {
                    Text("Text").tag(Session.SendMode.text)
                    Text(verbatim: "HEX").tag(Session.SendMode.hex)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .help("Send as text or as HEX bytes")

                Button("Send", action: submit)
                    .help("Send the line (Return)")

                TextField("Repeat interval in milliseconds", value: $session.repeatInterval, format: .number.grouping(.never))
                    .textFieldStyle(.roundedBorder)
                    .multilineTextAlignment(.trailing)
                    .frame(width: 56)
                    .help("Repeat interval in milliseconds")
                    .accessibilityLabel("Repeat interval in milliseconds")
                Text("ms").foregroundStyle(.secondary)
                Toggle(isOn: Binding(get: { session.isRepeating },
                                     set: { if $0 { session.startRepeat(text) } else { session.stopRepeat() } })) {
                    Label("Repeat", systemImage: "repeat")
                }
                .toggleStyle(.button)
                .labelStyle(.iconOnly)
                .help("Resend the current line at this interval until stopped")
                .accessibilityLabel("Repeat")
                Button { Panels.sendFile(session) } label: { Label("Send File…", systemImage: "arrow.up.doc") }
                    .labelStyle(.iconOnly)
                    .help("Send the contents of a file")
                    .accessibilityLabel("Send File…")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .onAppear { focused = true }
    }

    private func submit() {
        if session.send(text) { text = "" }
        focused = true
    }
}
