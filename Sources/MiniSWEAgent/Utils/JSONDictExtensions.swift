// Copyright (c) 2025 Kilian A. Lieret and Carlos E. Jimenez
// Copyright (c) 2026 Jeongcheol Kim
// Licensed under the MIT License (SPDX-License-Identifier: MIT).

import Foundation

extension JSONDict {
    public func stringValue(_ key: String, default defaultValue: String = "") -> String {
        self[key]?.string ?? defaultValue
    }
    public func intValue(_ key: String, default defaultValue: Int = 0) -> Int {
        self[key]?.int ?? defaultValue
    }
    public func doubleValue(_ key: String, default defaultValue: Double = 0) -> Double {
        self[key]?.double ?? defaultValue
    }
    public func boolValue(_ key: String, default defaultValue: Bool = false) -> Bool {
        self[key]?.bool ?? defaultValue
    }
    public func dictValue(_ key: String) -> JSONDict {
        self[key]?.object ?? [:]
    }
    public func arrayValue(_ key: String) -> [JSONValue] {
        self[key]?.array ?? []
    }
    public func stringArrayValue(_ key: String) -> [String] {
        arrayValue(key).compactMap(\.string)
    }
}
