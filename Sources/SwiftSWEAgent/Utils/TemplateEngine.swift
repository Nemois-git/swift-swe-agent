// Copyright (c) 2025 Kilian A. Lieret and Carlos E. Jimenez
// Copyright (c) 2026 Jeongcheol Kim
// Licensed under the MIT License (SPDX-License-Identifier: MIT).

import Foundation

private enum TemplateTokenKind { case text, expression, statement }
private struct TemplateToken {
    var kind: TemplateTokenKind
    var text: String
    var trimLeft = false
    var trimRight = false
}

private enum TemplateNode {
    case text(String)
    case expression(String)
    case set(name: String, expression: String)
    indirect case conditional(branches: [(condition: String?, nodes: [TemplateNode])])
}

private indirect enum TemplateExpression {
    case literal(JSONValue)
    case variable(String)
    case access(TemplateExpression, String)
    case index(TemplateExpression, TemplateExpression)
    case slice(TemplateExpression, TemplateExpression?, TemplateExpression?)
    case filter(TemplateExpression, String)
    case array([TemplateExpression])
    case unary(String, TemplateExpression)
    case binary(TemplateExpression, String, TemplateExpression)
    case isDefined(TemplateExpression, negated: Bool)
}

public struct TemplateRenderer {
    public init() {}

    public func render(_ template: String, variables: JSONDict) throws -> String {
        var context = variables
        let tokens = tokenize(template)
        var index = 0
        let parsed = parseBlock(tokens: tokens, index: &index, stopAt: []).nodes
        return try renderNodes(parsed, context: &context)
    }

    private func tokenize(_ template: String) -> [TemplateToken] {
        var tokens: [TemplateToken] = []
        var position = template.startIndex
        var trimNextLeading = false

        func trimLeading(_ text: String) -> String {
            var copy = text
            while let first = copy.first, first == " " || first == "\t" || first == "\r" || first == "\n" { copy.removeFirst() }
            return copy
        }
        func trimTrailingLastText() {
            guard let lastIndex = tokens.indices.last, tokens[lastIndex].kind == .text else { return }
            var text = tokens[lastIndex].text
            while let lastChar = text.last, lastChar == " " || lastChar == "\t" || lastChar == "\r" || lastChar == "\n" { text.removeLast() }
            tokens[lastIndex].text = text
        }

        while position < template.endIndex {
            let rest = template[position...]
            let exprRange = rest.range(of: "{{")
            let stmtRange = rest.range(of: "{%")
            var selected: Range<String.Index>?
            var marker = ""
            if let exprRange, stmtRange == nil || exprRange.lowerBound < stmtRange!.lowerBound {
                selected = exprRange; marker = "{{"
            } else if let stmtRange {
                selected = stmtRange; marker = "{%"
            }
            guard let startRange = selected else {
                var text = String(rest)
                if trimNextLeading { text = trimLeading(text); trimNextLeading = false }
                if !text.isEmpty { tokens.append(TemplateToken(kind: .text, text: text)) }
                break
            }
            var plain = String(template[position..<startRange.lowerBound])
            if trimNextLeading { plain = trimLeading(plain); trimNextLeading = false }
            if !plain.isEmpty { tokens.append(TemplateToken(kind: .text, text: plain)) }

            let closeMarker = marker == "{{" ? "}}" : "%}"
            guard let closeRange = template[startRange.upperBound...].range(of: closeMarker) else {
                tokens.append(TemplateToken(kind: .text, text: String(template[startRange.lowerBound...])) )
                break
            }
            var body = String(template[startRange.upperBound..<closeRange.lowerBound])
            var trimLeft = false
            var trimRight = false
            if body.hasPrefix("-") { trimLeft = true; body.removeFirst() }
            if body.hasSuffix("-") { trimRight = true; body.removeLast() }
            if trimLeft { trimTrailingLastText() }
            tokens.append(TemplateToken(
                kind: marker == "{{" ? .expression : .statement,
                text: body.trimmingCharacters(in: .whitespacesAndNewlines),
                trimLeft: trimLeft,
                trimRight: trimRight
            ))
            if trimRight { trimNextLeading = true }
            position = closeRange.upperBound
        }
        return tokens
    }

    private func parseBlock(tokens: [TemplateToken], index: inout Int, stopAt: Set<String>) -> (nodes: [TemplateNode], terminator: TemplateToken?) {
        var nodes: [TemplateNode] = []
        while index < tokens.count {
            let token = tokens[index]
            if token.kind == .statement {
                let head = token.text.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\n" }).first.map(String.init) ?? ""
                if stopAt.contains(head) { return (nodes, token) }
            }
            index += 1
            switch token.kind {
            case .text:
                nodes.append(.text(token.text))
            case .expression:
                nodes.append(.expression(token.text))
            case .statement:
                let parts = token.text.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\n" }).map(String.init)
                guard let head = parts.first else { continue }
                if head == "set" {
                    let body = token.text.dropFirst(3).trimmingCharacters(in: .whitespaces)
                    if let equals = body.firstIndex(of: "=") {
                        let name = String(body[..<equals]).trimmingCharacters(in: .whitespaces)
                        let expression = String(body[body.index(after: equals)...]).trimmingCharacters(in: .whitespaces)
                        nodes.append(.set(name: name, expression: expression))
                    }
                } else if head == "if" {
                    var branches: [(String?, [TemplateNode])] = []
                    var condition: String? = token.text.dropFirst(2).trimmingCharacters(in: .whitespaces)
                    while true {
                        let result = parseBlock(tokens: tokens, index: &index, stopAt: ["else", "elif", "endif"])
                        branches.append((condition, result.nodes))
                        guard let terminator = result.terminator else { break }
                        let termHead = terminator.text.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\n" }).first.map(String.init) ?? ""
                        index += 1
                        if termHead == "endif" { break }
                        if termHead == "else" { condition = nil; continue }
                        if termHead == "elif" { condition = terminator.text.dropFirst(4).trimmingCharacters(in: .whitespaces); continue }
                    }
                    nodes.append(.conditional(branches: branches))
                }
            }
        }
        return (nodes, nil)
    }

    private func renderNodes(_ nodes: [TemplateNode], context: inout JSONDict) throws -> String {
        var result = ""
        for node in nodes {
            switch node {
            case .text(let text):
                result += text
            case .expression(let source):
                let value = try evaluateExpression(source, context: context)
                if value == .undefined { throw MiniSWEError.templateError("'\(source)' is undefined") }
                result += value.swiftDescription
            case .set(let name, let source):
                context[name] = try evaluateExpression(source, context: context)
            case .conditional(let branches):
                for branch in branches {
                    let matches: Bool
                    if let condition = branch.condition {
                        matches = try evaluateExpression(condition, context: context).truthy
                    } else {
                        matches = true
                    }
                    if matches {
                        result += try renderNodes(branch.nodes, context: &context)
                        break
                    }
                }
            }
        }
        return result
    }

    private func evaluateExpression(_ source: String, context: JSONDict) throws -> JSONValue {
        var parser = TemplateExpressionParser(source)
        let expression = try parser.parse()
        return try evaluate(expression, context: context)
    }

    private func evaluate(_ expression: TemplateExpression, context: JSONDict) throws -> JSONValue {
        switch expression {
        case .literal(let value): return value
        case .variable(let name): return context[name] ?? .undefined
        case .access(let base, let key):
            let value = try evaluate(base, context: context)
            guard case .object(let object) = value else { return .undefined }
            return object[key] ?? .undefined
        case .index(let base, let indexExpression):
            let baseValue = try evaluate(base, context: context)
            let indexValue = try evaluate(indexExpression, context: context)
            if case .object(let object) = baseValue, let key = indexValue.string { return object[key] ?? .undefined }
            if case .array(let array) = baseValue, let rawIndex = indexValue.int {
                let index = rawIndex < 0 ? array.count + rawIndex : rawIndex
                return array.indices.contains(index) ? array[index] : .undefined
            }
            if case .string(let string) = baseValue, let rawIndex = indexValue.int {
                let chars = Array(string)
                let index = rawIndex < 0 ? chars.count + rawIndex : rawIndex
                return chars.indices.contains(index) ? .string(String(chars[index])) : .undefined
            }
            return .undefined
        case .slice(let base, let startExpression, let endExpression):
            let baseValue = try evaluate(base, context: context)
            let start = try startExpression.flatMap { try evaluate($0, context: context).int }
            let end = try endExpression.flatMap { try evaluate($0, context: context).int }
            if case .string(let string) = baseValue {
                return .string(sliceCharacters(Array(string), start: start, end: end).map(String.init).joined())
            }
            if case .array(let array) = baseValue {
                return .array(sliceElements(array, start: start, end: end))
            }
            return .undefined
        case .filter(let base, let name):
            let value = try evaluate(base, context: context)
            switch name {
            case "length":
                if case .string(let string) = value { return .int(string.count) }
                if case .array(let array) = value { return .int(array.count) }
                if case .object(let object) = value { return .int(object.count) }
                if value == .undefined { throw MiniSWEError.templateError("length of undefined value") }
                return .int(0)
            case "tojson":
                return .string((try? value.jsonString(pretty: false)) ?? "null")
            case "int":
                return .int(value.int ?? 0)
            case "string":
                return .string(value.swiftDescription)
            default:
                throw MiniSWEError.templateError("Unsupported template filter '\(name)'")
            }
        case .array(let elements):
            return .array(try elements.map { try evaluate($0, context: context) })
        case .unary(let op, let operand):
            let value = try evaluate(operand, context: context)
            if op == "not" { return .bool(!value.truthy) }
            if op == "-" { return value.double != nil && value.int == nil ? .double(-(value.double ?? 0)) : .int(-(value.int ?? 0)) }
            throw MiniSWEError.templateError("Unsupported unary operator '\(op)'")
        case .binary(let left, let op, let right):
            if op == "and" {
                let lhs = try evaluate(left, context: context)
                if !lhs.truthy { return .bool(false) }
                return .bool((try evaluate(right, context: context)).truthy)
            }
            if op == "or" {
                let lhs = try evaluate(left, context: context)
                if lhs.truthy { return .bool(true) }
                return .bool((try evaluate(right, context: context)).truthy)
            }
            let lhs = try evaluate(left, context: context)
            let rhs = try evaluate(right, context: context)
            switch op {
            case "+":
                if let a = lhs.int, let b = rhs.int { return .int(a + b) }
                if let a = lhs.double, let b = rhs.double { return .double(a + b) }
                if let a = lhs.string, let b = rhs.string { return .string(a + b) }
                if case .array(let a) = lhs, case .array(let b) = rhs { return .array(a + b) }
                throw MiniSWEError.templateError("Cannot add \(lhs) and \(rhs)")
            case "-":
                if let a = lhs.int, let b = rhs.int { return .int(a - b) }
                return .double((lhs.double ?? 0) - (rhs.double ?? 0))
            case "*":
                if let a = lhs.int, let b = rhs.int { return .int(a * b) }
                return .double((lhs.double ?? 0) * (rhs.double ?? 0))
            case "/":
                return .double((lhs.double ?? 0) / (rhs.double ?? 1))
            case "==": return .bool(lhs == rhs)
            case "!=": return .bool(lhs != rhs)
            case "<": return .bool(compare(lhs, rhs) < 0)
            case "<=": return .bool(compare(lhs, rhs) <= 0)
            case ">": return .bool(compare(lhs, rhs) > 0)
            case ">=": return .bool(compare(lhs, rhs) >= 0)
            case "in":
                if case .array(let array) = rhs { return .bool(array.contains(lhs)) }
                if case .string(let haystack) = rhs, case .string(let needle) = lhs { return .bool(haystack.contains(needle)) }
                return .bool(false)
            default:
                throw MiniSWEError.templateError("Unsupported operator '\(op)'")
            }
        case .isDefined(let inner, let negated):
            let defined = try evaluate(inner, context: context) != .undefined
            return .bool(negated ? !defined : defined)
        }
    }

    private func compare(_ lhs: JSONValue, _ rhs: JSONValue) -> Int {
        if let a = lhs.double, let b = rhs.double { return a < b ? -1 : a > b ? 1 : 0 }
        if let a = lhs.string, let b = rhs.string { return a < b ? -1 : a > b ? 1 : 0 }
        return lhs.swiftDescription < rhs.swiftDescription ? -1 : lhs.swiftDescription > rhs.swiftDescription ? 1 : 0
    }

    private func sliceRange(length: Int, start: Int?, end: Int?) -> Range<Int> {
        func normalize(_ value: Int?, default defaultValue: Int) -> Int {
            guard var value else { return defaultValue }
            if value < 0 { value += length }
            return max(0, min(length, value))
        }
        let lower = normalize(start, default: 0)
        let upper = normalize(end, default: length)
        return lower..<max(lower, upper)
    }

    private func sliceElements<T>(_ array: [T], start: Int?, end: Int?) -> [T] {
        Array(array[sliceRange(length: array.count, start: start, end: end)])
    }

    private func sliceCharacters(_ array: [Character], start: Int?, end: Int?) -> [Character] {
        Array(array[sliceRange(length: array.count, start: start, end: end)])
    }
}

private struct TemplateExpressionParser {
    private var tokens: [String] = []
    private var index = 0

    init(_ source: String) {
        tokens = Self.lex(source)
    }

    static func lex(_ source: String) -> [String] {
        var result: [String] = []
        var index = source.startIndex
        while index < source.endIndex {
            let char = source[index]
            if char == " " || char == "\t" || char == "\n" || char == "\r" { index = source.index(after: index); continue }
            if char == "\"" || char == "'" {
                let quote = char
                var value = String(char)
                index = source.index(after: index)
                while index < source.endIndex {
                    let current = source[index]
                    value.append(current)
                    index = source.index(after: index)
                    if current == "\\", index < source.endIndex {
                        value.append(source[index]); index = source.index(after: index); continue
                    }
                    if current == quote { break }
                }
                result.append(value)
                continue
            }
            if char.isNumber {
                var value = ""
                var seenDot = false
                while index < source.endIndex {
                    let current = source[index]
                    if current.isNumber { value.append(current); index = source.index(after: index) }
                    else if current == "." && !seenDot { seenDot = true; value.append(current); index = source.index(after: index) }
                    else { break }
                }
                result.append(value)
                continue
            }
            if char.isLetter || char == "_" {
                var value = ""
                while index < source.endIndex, source[index].isLetter || source[index].isNumber || source[index] == "_" {
                    value.append(source[index]); index = source.index(after: index)
                }
                result.append(value)
                continue
            }
            let two = index < source.endIndex ? String(source[index...].prefix(2)) : ""
            if ["==", "!=", "<=", ">="].contains(two) {
                result.append(two); index = source.index(index, offsetBy: 2); continue
            }
            if "()+-*/<>[]|:,.=".contains(char) {
                result.append(String(char)); index = source.index(after: index); continue
            }
            index = source.index(after: index)
        }
        return result
    }

    mutating func parse() throws -> TemplateExpression {
        let expression = try parseOr()
        return expression
    }

    private func peek() -> String? { index < tokens.count ? tokens[index] : nil }
    private mutating func consume() -> String? {
        guard index < tokens.count else { return nil }
        defer { index += 1 }
        return tokens[index]
    }
    private mutating func accept(_ token: String) -> Bool {
        if peek() == token { index += 1; return true }
        return false
    }

    private mutating func parseOr() throws -> TemplateExpression {
        var left = try parseAnd()
        while accept("or") { left = .binary(left, "or", try parseAnd()) }
        return left
    }
    private mutating func parseAnd() throws -> TemplateExpression {
        var left = try parseNot()
        while accept("and") { left = .binary(left, "and", try parseNot()) }
        return left
    }
    private mutating func parseNot() throws -> TemplateExpression {
        if accept("not") { return .unary("not", try parseNot()) }
        return try parseComparison()
    }
    private mutating func parseComparison() throws -> TemplateExpression {
        var left = try parseAdditive()
        while let op = peek(), ["==", "!=", "<", "<=", ">", ">=", "in", "is"].contains(op) {
            _ = consume()
            if op == "is" {
                var negated = false
                if accept("not") { negated = true }
                guard accept("defined") else { throw MiniSWEError.templateError("Expected 'defined' after 'is'") }
                left = .isDefined(left, negated: negated)
            } else {
                left = .binary(left, op, try parseAdditive())
            }
        }
        return left
    }
    private mutating func parseAdditive() throws -> TemplateExpression {
        var left = try parseMultiplicative()
        while let op = peek(), op == "+" || op == "-" {
            _ = consume()
            left = .binary(left, op, try parseMultiplicative())
        }
        return left
    }
    private mutating func parseMultiplicative() throws -> TemplateExpression {
        var left = try parseUnary()
        while let op = peek(), op == "*" || op == "/" {
            _ = consume()
            left = .binary(left, op, try parseUnary())
        }
        return left
    }
    private mutating func parseUnary() throws -> TemplateExpression {
        if accept("-") { return .unary("-", try parseUnary()) }
        return try parsePostfix()
    }
    private mutating func parsePostfix() throws -> TemplateExpression {
        var expression = try parsePrimary()
        while peek() != nil {
            if accept(".") {
                guard let key = consume() else { throw MiniSWEError.templateError("Expected key after '.'") }
                expression = .access(expression, key)
            } else if accept("[") {
                var start: TemplateExpression?
                var end: TemplateExpression?
                if peek() != ":" && peek() != "]" { start = try parseOr() }
                if accept(":") {
                    if peek() != "]" { end = try parseOr() }
                    guard accept("]") else { throw MiniSWEError.templateError("Expected ']'") }
                    expression = .slice(expression, start, end)
                } else {
                    guard accept("]"), let start else { throw MiniSWEError.templateError("Expected ']'") }
                    expression = .index(expression, start)
                }
            } else if accept("|") {
                guard let filter = consume() else { throw MiniSWEError.templateError("Expected filter after '|'") }
                expression = .filter(expression, filter)
            } else {
                break
            }
        }
        return expression
    }
    private mutating func parsePrimary() throws -> TemplateExpression {
        guard let token = consume() else { throw MiniSWEError.templateError("Unexpected end of expression") }
        if token == "(" {
            let expression = try parseOr()
            guard accept(")") else { throw MiniSWEError.templateError("Expected ')'") }
            return expression
        }
        if token == "[" {
            var elements: [TemplateExpression] = []
            if !accept("]") {
                while true {
                    elements.append(try parseOr())
                    if accept("]") { break }
                    guard accept(",") else { throw MiniSWEError.templateError("Expected ',' or ']' in array") }
                }
            }
            return .array(elements)
        }
        if (token.hasPrefix("\"") && token.hasSuffix("\"")) || (token.hasPrefix("'") && token.hasSuffix("'")) {
            var string = String(token.dropFirst().dropLast())
            string = string.replacingOccurrences(of: "\\n", with: "\n").replacingOccurrences(of: "\\t", with: "\t").replacingOccurrences(of: "\\\"", with: "\"").replacingOccurrences(of: "\\'", with: "'").replacingOccurrences(of: "\\\\", with: "\\")
            return .literal(.string(string))
        }
        if let integer = Int(token) { return .literal(.int(integer)) }
        if let double = Double(token), token.contains(".") { return .literal(.double(double)) }
        switch token {
        case "true", "True": return .literal(.bool(true))
        case "false", "False": return .literal(.bool(false))
        case "none", "None", "null": return .literal(.null)
        default: return .variable(token)
        }
    }
}

public func renderTemplate(_ template: String, variables: JSONDict) throws -> String {
    try TemplateRenderer().render(template, variables: variables)
}
