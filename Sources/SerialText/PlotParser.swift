// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Alexey Pazyuk

public struct PlotValue: Hashable, Sendable {
    public var label: String?
    public var value: Double
    public init(label: String? = nil, value: Double) {
        self.label = label
        self.value = value
    }
}

public enum PlotParser {
    /// Arduino Serial Plotter format: `1,2;3 4` or `temp:21.5,hum:40`. Returns nil for an empty
    /// line or when any field is not numeric, so ordinary log lines are ignored.
    public static func parse(_ line: String) -> [PlotValue]? {
        let fields = line.split(whereSeparator: { $0 == "," || $0 == ";" || $0.isWhitespace })
        guard !fields.isEmpty else { return nil }
        var values: [PlotValue] = []
        for field in fields {
            var label: String?
            var number = field
            if let colon = field.firstIndex(of: ":") {
                guard colon != field.startIndex else { return nil }
                label = String(field[..<colon])
                number = field[field.index(after: colon)...]
            }
            // Double() alone would also accept "nan", "inf" and hex floats.
            guard number.allSatisfy({ "0123456789+-.eE".contains($0) }),
                  let value = Double(number), value.isFinite else { return nil }
            values.append(PlotValue(label: label, value: value))
        }
        return values
    }
}
