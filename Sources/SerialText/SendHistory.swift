// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Alexey Pazyuk

public struct SendHistory: Codable, Sendable {
    public private(set) var items: [String] = []
    private var limit: Int
    private var cursor: Int? = nil  // index into items while browsing; not persisted

    private enum CodingKeys: String, CodingKey { case items, limit }

    public init(limit: Int = 100) {
        self.limit = limit
    }

    /// Ignores empty strings and consecutive duplicates; resets the cursor.
    public mutating func add(_ s: String) {
        cursor = nil
        guard !s.isEmpty, s != items.last else { return }
        items.append(s)
        if items.count > limit { items.removeFirst(items.count - max(limit, 0)) }
    }

    /// ↑ — older entry; stays on the oldest.
    public mutating func previous() -> String? {
        guard !items.isEmpty else { return nil }
        let index = max((cursor ?? items.count) - 1, 0)
        cursor = index
        return items[index]
    }

    /// ↓ — newer entry; "" after the newest; nil when not browsing.
    public mutating func next() -> String? {
        guard let index = cursor else { return nil }
        if index + 1 < items.count {
            cursor = index + 1
            return items[index + 1]
        }
        cursor = nil
        return ""
    }
}
