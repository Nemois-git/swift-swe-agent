// Copyright (c) 2025 Kilian A. Lieret and Carlos E. Jimenez
// Copyright (c) 2026 Jeongcheol Kim
// Licensed under the MIT License (SPDX-License-Identifier: MIT).

import Foundation

public enum Multimodal {
    public static let defaultRegex = "(?s)<MSWEA_MULTIMODAL_CONTENT><CONTENT_TYPE>(.+?)</CONTENT_TYPE>(.+?)</MSWEA_MULTIMODAL_CONTENT>"

    public static func expand(_ input: JSONValue, pattern: String) -> JSONValue {
        guard !pattern.isEmpty else { return input }
        switch input {
        case .string(let content):
            return .array(expandContentString(content, pattern: pattern).map(JSONValue.object))
        case .array(let values):
            return .array(values.map { expand($0, pattern: pattern) })
        case .object(let object):
            guard let content = object["content"] else { return input }
            var copy = object
            copy["content"] = expand(content, pattern: pattern)
            return .object(copy)
        default:
            return .string(input.swiftDescription)
        }
    }

    public static func expand(_ input: JSONDict, pattern: String) -> JSONDict {
        guard case .object(let expanded) = expand(JSONValue.object(input), pattern: pattern) else { return input }
        return expanded
    }

    private static func expandContentString(_ content: String, pattern: String) -> [JSONDict] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]) else {
            return [["type": "text", "text": .string(content)]]
        }
        let range = NSRange(content.startIndex..<content.endIndex, in: content)
        let matches = regex.matches(in: content, range: range)
        guard !matches.isEmpty else { return [["type": "text", "text": .string(content)]] }
        var result: [JSONDict] = []
        var lastEnd = content.startIndex
        for match in matches {
            guard let matchRange = Range(match.range, in: content), let typeRange = Range(match.range(at: 1), in: content), let contentRange = Range(match.range(at: 2), in: content) else { continue }
            let before = String(content[lastEnd..<matchRange.lowerBound])
            if !before.isEmpty { result.append(["type": "text", "text": .string(before)]) }
            let contentType = String(content[typeRange]).trimmingCharacters(in: .whitespacesAndNewlines)
            let extracted = String(content[contentRange]).trimmingCharacters(in: .whitespacesAndNewlines)
            if contentType == "image_url" {
                result.append(["type": "image_url", "image_url": .object(["url": .string(extracted)])])
            }
            lastEnd = matchRange.upperBound
        }
        let after = String(content[lastEnd...])
        if !after.isEmpty { result.append(["type": "text", "text": .string(after)]) }
        return result
    }
}

public enum AnthropicCompatibility {
    public static func reorderThinkingBlocks(_ messages: [JSONDict]) -> [JSONDict] {
        messages.map { message in
            guard message["role"]?.string == "assistant", case .array(let content)? = message["content"] else { return message }
            let thinking = content.filter { $0["type"]?.string == "thinking" || $0["type"]?.string == "redacted_thinking" }
            guard !thinking.isEmpty else { return message }
            var copy = message
            var others = content.filter { !($0["type"]?.string == "thinking" || $0["type"]?.string == "redacted_thinking") }
            if others.isEmpty { others = [["type": "text", "text": ""]] }
            copy["content"] = .array(thinking + others)
            return copy
        }
    }

    public static func setCacheControl(_ messages: [JSONDict], mode: String?) -> [JSONDict] {
        guard mode == "default_end", let lastIndex = messages.indices.last else { return messages }
        var copy = messages
        for index in copy.indices { clearCacheControl(&copy[index]) }
        setCacheControl(&copy[lastIndex])
        return copy
    }

    private static func clearCacheControl(_ entry: inout JSONDict) {
        if case .array(var content)? = entry["content"], !content.isEmpty {
            if case .object(var first)? = content.first {
                first.removeValue(forKey: "cache_control")
                content[0] = .object(first)
                entry["content"] = .array(content)
            }
        }
        entry.removeValue(forKey: "cache_control")
    }

    private static func setCacheControl(_ entry: inout JSONDict) {
        if entry["content"] == .null || entry["content"] == nil {
            entry["cache_control"] = .object(["type": "ephemeral"])
            return
        }
        if case .string(let text)? = entry["content"] {
            entry["content"] = .array([["type": "text", "text": .string(text), "cache_control": .object(["type": "ephemeral"])]])
        } else if case .array(var content)? = entry["content"], case .object(var first)? = content.first {
            first["cache_control"] = .object(["type": "ephemeral"])
            content[0] = .object(first)
            entry["content"] = .array(content)
        }
        if entry["role"]?.string == "tool", case .array(var content)? = entry["content"], case .object(var first)? = content.first {
            first.removeValue(forKey: "cache_control")
            content[0] = .object(first)
            entry["content"] = .array(content)
            entry["cache_control"] = .object(["type": "ephemeral"])
        }
    }
}

public enum ContentFormatting {
    public static func contentString(_ message: JSONDict) -> String {
        var texts: [String] = []
        if let content = message["content"] {
            if case .string(let text) = content { texts.append(formatObservation(text) ?? text) }
            if case .array(let items) = content {
                for item in items {
                    guard case .object(let object) = item else { continue }
                    if object["type"]?.string == "tool_use" {
                        let encodedInput = (try? (object["input"] ?? .object([:])).jsonString(pretty: false)) ?? "{}"
                        texts.append(formatToolCall(encodedInput))
                    } else if object["type"]?.string == "tool_result", let result = object["content"]?.string {
                        texts.append(formatObservation(result) ?? result)
                    } else if let text = object["text"]?.string {
                        texts.append(text)
                    }
                }
            }
        }
        if case .array(let toolCalls)? = message["tool_calls"] {
            for toolCall in toolCalls {
                let arguments = jsonPath(toolCall, "function", "arguments")?.string ?? "{}"
                texts.append(formatToolCall(arguments))
            }
        }
        if let output = message["output"] {
            if case .string(let text) = output { texts.append(formatObservation(text) ?? text) }
            if case .array(let items) = output {
                for item in items {
                    guard case .object(let object) = item else { continue }
                    if object["type"]?.string == "message", case .array(let contents)? = object["content"] {
                        texts += contents.compactMap { $0["text"]?.string }
                    } else if object["type"]?.string == "function_call" {
                        texts.append(formatToolCall(object["arguments"]?.string ?? "{}"))
                    }
                }
            }
        }
        return texts.filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    private static func formatToolCall(_ argumentsString: String) -> String {
        if let parsed = try? JSONValue.parse(argumentsString), let command = parsed["command"]?.string {
            return "```\n\(command)\n```"
        }
        return "```\n\(argumentsString)\n```"
    }

    private static func formatObservation(_ content: String) -> String? {
        guard let parsed = try? JSONValue.parse(content), case .object(let object) = parsed, object["returncode"] != nil else { return nil }
        return object.keys.sorted().map { "<\($0)>\n\(object[$0]!.swiftDescription)" }.joined(separator: "\n")
    }
}

public enum Retry {
    public static func run<T>(attempts: Int = Int(ProcessInfo.processInfo.environment["MSWEA_MODEL_RETRY_STOP_AFTER_ATTEMPT"] ?? "10") ?? 10, abortOn: (Error) -> Bool = { _ in false }, operation: () throws -> T) throws -> T {
        var attempt = 0
        var delay = 4.0
        while true {
            do { return try operation() }
            catch {
                attempt += 1
                if abortOn(error) || attempt >= max(1, attempts) { throw error }
                logger.warning("Retrying after error: \(error)")
                Thread.sleep(forTimeInterval: min(60, delay))
                delay *= 2
            }
        }
    }
}

public final class GlobalModelStats: @unchecked Sendable {
    public private(set) var cost = 0.0
    public private(set) var callCount = 0
    private let lock = NSLock()
    public var costLimit = Double(ProcessInfo.processInfo.environment["MSWEA_GLOBAL_COST_LIMIT"] ?? "0") ?? 0
    public var callLimit = Int(ProcessInfo.processInfo.environment["MSWEA_GLOBAL_CALL_LIMIT"] ?? "0") ?? 0

    public static let shared = GlobalModelStats()

    public init() {}

    public func add(_ cost: Double) throws {
        lock.lock()
        self.cost += cost
        callCount += 1
        let currentCost = self.cost
        let currentCalls = callCount
        lock.unlock()
        if (costLimit > 0 && costLimit < currentCost) || (callLimit > 0 && callLimit < currentCalls + 1) {
            throw MiniSWEError.processFailed("Global cost/call limit exceeded: $\(String(format: "%.4f", currentCost)) / \(currentCalls)")
        }
    }

    public func reset() {
        lock.lock(); cost = 0; callCount = 0; lock.unlock()
    }
}

public let globalModelStats = GlobalModelStats.shared
