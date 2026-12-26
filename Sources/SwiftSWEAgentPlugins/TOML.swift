// Copyright (c) 2025 Kilian A. Lieret and Carlos E. Jimenez
// Copyright (c) 2026 Jeongcheol Kim
// Licensed under the MIT License (SPDX-License-Identifier: MIT).

import Foundation
import SwiftSWEAgent

/// Reads the TOML subset Vibe writes: comments, table headers, arrays of tables, and scalar or array values.
public enum TOML {
    public static func parse(_ text: String) throws -> JSONDict {
        var root = JSONValue.object([:])
        var current: [String] = []
        for (index, rawLine) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            let number = index + 1
            let line = strippingComment(String(rawLine)).trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { continue }
            if line.hasPrefix("[[") {
                guard line.hasSuffix("]]") else { throw failure(number, "unterminated array table header") }
                current = try keyPath(String(line.dropFirst(2).dropLast(2)), number: number)
                root = try appendingTable(current[...], to: root, number: number)
            } else if line.hasPrefix("[") {
                guard line.hasSuffix("]") else { throw failure(number, "unterminated table header") }
                current = try keyPath(String(line.dropFirst().dropLast()), number: number)
                root = try makingTable(current[...], in: root, number: number)
            } else {
                guard let equals = firstEquals(in: line) else { throw failure(number, "expected 'key = value'") }
                let key = try keyPath(String(line[..<equals]), number: number)
                let value = try value(from: String(line[line.index(after: equals)...]), number: number)
                root = try assigning(value, at: key[...], inTable: current[...], to: root, number: number)
            }
        }
        guard case .object(let object) = root else { throw MiniSWEError.invalidJSON("TOML document is not a table") }
        return object
    }

    private static func failure(_ line: Int, _ message: String) -> MiniSWEError {
        .invalidJSON("TOML line \(line): \(message)")
    }

    /// Rebuilds `node` so `path` addresses a table, appending the last element when the path crosses an array of tables.
    private static func makingTable(_ path: ArraySlice<String>, in node: JSONValue, number: Int) throws -> JSONValue {
        guard let head = path.first else { return node }
        guard case .object(var object) = node else { throw failure(number, "\(head) is not a table") }
        switch object[head] {
        case .none, .some(.object):
            object[head] = try makingTable(path.dropFirst(), in: object[head] ?? .object([:]), number: number)
        case .some(.array(var items)):
            guard let last = items.last else { throw failure(number, "\(head) is an array, not a table") }
            items[items.count - 1] = try makingTable(path.dropFirst(), in: last, number: number)
            object[head] = .array(items)
        case .some:
            throw failure(number, "\(head) is a value, not a table")
        }
        return .object(object)
    }

    private static func appendingTable(_ path: ArraySlice<String>, to node: JSONValue, number: Int) throws -> JSONValue {
        guard let head = path.first else { return node }
        guard case .object(var object) = node else { throw failure(number, "\(head) is not a table") }
        if path.count == 1 {
            var items: [JSONValue]
            switch object[head] {
            case .none: items = []
            case .array(let existing): items = existing
            default: throw failure(number, "\(head) is already a table")
            }
            items.append(.object([:]))
            object[head] = .array(items)
            return .object(object)
        }
        switch object[head] {
        case .none, .some(.object):
            object[head] = try appendingTable(path.dropFirst(), to: object[head] ?? .object([:]), number: number)
        case .some(.array(var items)):
            guard let last = items.last else { throw failure(number, "\(head) is an array, not a table") }
            items[items.count - 1] = try appendingTable(path.dropFirst(), to: last, number: number)
            object[head] = .array(items)
        case .some:
            throw failure(number, "\(head) is a value, not a table")
        }
        return .object(object)
    }

    private static func assigning(_ value: JSONValue, at key: ArraySlice<String>, inTable table: ArraySlice<String>, to node: JSONValue, number: Int) throws -> JSONValue {
        guard let name = key.first else { throw failure(number, "empty key") }
        guard let head = table.first else {
            guard case .object(var object) = node else { throw failure(number, "current table is not a table") }
            if key.count == 1 {
                object[name] = value
            } else {
                object[name] = try assigning(value, at: key.dropFirst(), inTable: table, to: object[name] ?? .object([:]), number: number)
            }
            return .object(object)
        }
        guard case .object(var object) = node else { throw failure(number, "\(head) is not a table") }
        switch object[head] {
        case .some(.array(var items)):
            guard let last = items.last else { throw failure(number, "\(head) is an empty array") }
            items[items.count - 1] = try assigning(value, at: key, inTable: table.dropFirst(), to: last, number: number)
            object[head] = .array(items)
        case .some(let child):
            object[head] = try assigning(value, at: key, inTable: table.dropFirst(), to: child, number: number)
        case .none:
            throw failure(number, "table \(head) is not defined")
        }
        return .object(object)
    }

    private static func value(from raw: String, number: Int) throws -> JSONValue {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw failure(number, "missing value") }
        if text.hasPrefix("\"\"\"") || text.hasPrefix("'''") { throw failure(number, "multi-line strings are not supported") }
        if text.hasPrefix("\"") { return .string(try basicString(text, number: number)) }
        if text.hasPrefix("'") { return .string(try literalString(text, number: number)) }
        if text.hasPrefix("[") { return try array(text, number: number) }
        if text == "true" { return .bool(true) }
        if text == "false" { return .bool(false) }
        if let integer = Int(text) { return .int(integer) }
        if let double = Double(text) { return .double(double) }
        throw failure(number, "unsupported value '\(text)'")
    }

    private static func basicString(_ text: String, number: Int) throws -> String {
        guard text.count >= 2, text.hasSuffix("\"") else { throw failure(number, "unterminated string") }
        var result = ""
        var escaped = false
        for character in text.dropFirst().dropLast() {
            if escaped {
                switch character {
                case "n": result.append("\n")
                case "t": result.append("\t")
                case "r": result.append("\r")
                case "\\": result.append("\\")
                case "\"": result.append("\"")
                default: result.append(character)
                }
                escaped = false
            } else if character == "\\" {
                escaped = true
            } else {
                result.append(character)
            }
        }
        guard !escaped else { throw failure(number, "trailing escape in string") }
        return result
    }

    private static func literalString(_ text: String, number: Int) throws -> String {
        guard text.count >= 2, text.hasSuffix("'") else { throw failure(number, "unterminated literal string") }
        return String(text.dropFirst().dropLast())
    }

    private static func array(_ text: String, number: Int) throws -> JSONValue {
        guard text.hasSuffix("]") else { throw failure(number, "unterminated array") }
        let inner = text.dropFirst().dropLast()
        let elements = splitTopLevel(String(inner))
        return .array(try elements.filter { !$0.isEmpty }.map { try value(from: $0, number: number) })
    }

    private static func keyPath(_ text: String, number: Int) throws -> [String] {
        let parts = split(text, on: ".")
        let keys = parts.map { part -> String in
            var part = part.trimmingCharacters(in: .whitespaces)
            if part.hasPrefix("\""), part.hasSuffix("\""), part.count >= 2 { part = String(part.dropFirst().dropLast()) }
            if part.hasPrefix("'"), part.hasSuffix("'"), part.count >= 2 { part = String(part.dropFirst().dropLast()) }
            return part
        }
        guard !keys.contains(where: \.isEmpty) else { throw failure(number, "empty key") }
        return keys
    }

    private static func splitTopLevel(_ text: String) -> [String] {
        var parts: [String] = []
        var current = ""
        var depth = 0
        var quote: Character?
        for character in text {
            if let active = quote {
                current.append(character)
                if character == active { quote = nil }
                continue
            }
            switch character {
            case "\"", "'": quote = character; current.append(character)
            case "[": depth += 1; current.append(character)
            case "]": depth -= 1; current.append(character)
            case "," where depth == 0: parts.append(current); current = ""
            default: current.append(character)
            }
        }
        parts.append(current)
        return parts.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    private static func split(_ text: String, on separator: Character) -> [String] {
        var parts: [String] = []
        var current = ""
        var quote: Character?
        for character in text {
            if let active = quote {
                current.append(character)
                if character == active { quote = nil }
                continue
            }
            if character == "\"" || character == "'" { quote = character; current.append(character) }
            else if character == separator { parts.append(current); current = "" }
            else { current.append(character) }
        }
        parts.append(current)
        return parts
    }

    private static func firstEquals(in text: String) -> String.Index? {
        var quote: Character?
        for index in text.indices {
            let character = text[index]
            if let active = quote {
                if character == active { quote = nil }
            } else if character == "\"" || character == "'" {
                quote = character
            } else if character == "=" {
                return index
            }
        }
        return nil
    }

    private static func strippingComment(_ text: String) -> String {
        var quote: Character?
        var result = ""
        for character in text {
            if let active = quote {
                result.append(character)
                if character == active { quote = nil }
                continue
            }
            if character == "#" { break }
            if character == "\"" || character == "'" { quote = character }
            result.append(character)
        }
        return result
    }
}
