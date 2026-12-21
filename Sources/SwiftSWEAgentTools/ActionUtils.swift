// Copyright (c) 2025 Kilian A. Lieret and Carlos E. Jimenez
// Copyright (c) 2026 Jeongcheol Kim
// Licensed under the MIT License (SPDX-License-Identifier: MIT).

import Foundation
import SwiftSWEAgent

public let bashTool: JSONDict = [
    "type": "function",
    "function": [
        "name": "bash",
        "description": "Execute a bash command",
        "parameters": [
            "type": "object",
            "properties": [
                "command": [
                    "type": "string",
                    "description": "The bash command to execute",
                ],
            ],
            "required": ["command"],
        ],
    ],
]

public let bashToolResponseAPI: JSONDict = [
    "type": "function",
    "name": "bash",
    "description": "Execute a bash command",
    "parameters": [
        "type": "object",
        "properties": [
            "command": [
                "type": "string",
                "description": "The bash command to execute",
            ],
        ],
        "required": ["command"],
    ],
]

public enum ActionParsing {
    public static func parseRegexActions(content: String, actionRegex: String, formatErrorTemplate: String, templateKwargs: JSONDict = [:]) throws -> [JSONDict] {
        let regex = try NSRegularExpression(pattern: actionRegex, options: [.dotMatchesLineSeparators])
        let range = NSRange(content.startIndex..<content.endIndex, in: content)
        let matches = regex.matches(in: content, range: range).map { match -> String in
            let captureRange = match.numberOfRanges > 1 ? match.range(at: 1) : match.range
            guard let swiftRange = Range(captureRange, in: content) else { return "" }
            return String(content[swiftRange]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard matches.count == 1 else {
            let error = "Expected exactly 1 action, found \(matches.count)."
            var variables = recursiveMerge(templateKwargs, [
                "actions": .array(matches.map(JSONValue.string)),
                "error": .string(error),
            ])
            variables["n_actions"] = .int(matches.count)
            let rendered = try renderTemplate(formatErrorTemplate, variables: variables)
            throw AgentInterrupt.formatError([[
                "role": "user",
                "content": .string(rendered),
                "extra": .object([
                    "interrupt_type": "FormatError",
                    "n_actions": .int(matches.count),
                    "model_response": .string(content),
                ]),
            ]])
        }
        return [["command": .string(matches[0])]]
    }

    public static func formatObservationMessages(outputs: [JSONDict], observationTemplate: String, templateVars: JSONDict = [:], multimodalRegex: String = "") throws -> [JSONDict] {
        try outputs.map { output in
            let variables = recursiveMerge(templateVars, ["output": .object(output)])
            var message: JSONDict = [
                "role": "user",
                "content": .string(try renderTemplate(observationTemplate, variables: variables)),
                "extra": .object(observationExtra(output)),
            ]
            if !multimodalRegex.isEmpty { message = Multimodal.expand(message, pattern: multimodalRegex) }
            return message
        }
    }

    public static func parseToolcallActions(toolCalls: [JSONDict], formatErrorTemplate: String, templateKwargs: JSONDict = [:], tools: [Tool] = []) throws -> [JSONDict] {
        func raiseFormatError(_ error: String, hasToolCalls: Bool) throws -> Never {
            let variables = recursiveMerge(templateKwargs, [
                "error": .string(error),
                "actions": .array([]),
                "has_tool_calls": .bool(hasToolCalls),
            ])
            let rendered = try renderTemplate(formatErrorTemplate, variables: variables)
            throw AgentInterrupt.formatError([[
                "role": "user",
                "content": .string(rendered),
                "extra": .object(["interrupt_type": "FormatError"]),
            ]])
        }
        if toolCalls.isEmpty {
            try raiseFormatError("No tool calls found in the response. Every response MUST include at least one tool call.", hasToolCalls: false)
        }
        var toolsByName: [String: Tool] = [:]
        for tool in tools { toolsByName[tool.name] = tool }
        var actions: [JSONDict] = []
        for toolCall in toolCalls {
            var errorMessageText = ""
            var arguments: JSONDict = [:]
            let argumentString = jsonPath(toolCall, "function", "arguments")?.string ?? toolCall["arguments"]?.string ?? "{}"
            do {
                guard case .object(let parsed) = try JSONValue.parse(argumentString) else {
                    throw MiniSWEError.invalidJSON("tool arguments are not an object")
                }
                arguments = parsed
            } catch {
                errorMessageText += "Error parsing tool call arguments: \(error.localizedDescription)."
            }
            let name = jsonPath(toolCall, "function", "name")?.string ?? toolCall["name"]?.string ?? ""
            if tools.isEmpty {
                if name != "bash" { errorMessageText += "Unknown tool '\(name)'." }
                if arguments["command"] == nil { errorMessageText += "Missing 'command' argument in bash tool call." }
            } else if let tool = toolsByName[name] {
                do { try tool.validate(action: arguments) } catch { errorMessageText += "\(String(describing: error))." }
            } else {
                errorMessageText += "Unknown tool '\(name)'."
            }
            if !errorMessageText.isEmpty { try raiseFormatError(errorMessageText.trimmingCharacters(in: .whitespaces), hasToolCalls: true) }
            var action = arguments
            action["_mswea_tool"] = .string(name)
            action["_mswea_tool_call_id"] = toolCall["id"] ?? toolCall["call_id"] ?? .null
            actions.append(action)
        }
        return actions
    }

    public static func formatToolcallObservationMessages(actions: [JSONDict], outputs: [JSONDict], observationTemplate: String, templateVars: JSONDict = [:], multimodalRegex: String = "") throws -> [JSONDict] {
        let notExecuted: JSONDict = ["output": "", "returncode": -1, "exception_info": "action was not executed"]
        var padded = outputs
        while padded.count < actions.count { padded.append(notExecuted) }
        return try zip(actions, padded).map { action, output in
            let variables = recursiveMerge(templateVars, ["output": .object(output)])
            var message: JSONDict = [
                "content": .string(try renderTemplate(observationTemplate, variables: variables)),
                "extra": .object(observationExtra(output)),
            ]
            if let id = action["_mswea_tool_call_id"] ?? action["tool_call_id"], !id.isNullish {
                message["tool_call_id"] = id
                message["role"] = "tool"
            } else {
                message["role"] = "user"
            }
            if !multimodalRegex.isEmpty { message = Multimodal.expand(message, pattern: multimodalRegex) }
            return message
        }
    }

    public static func finishReasonFromResponsesAPI(_ response: JSONDict) -> String? {
        guard response["status"]?.string == "incomplete" else { return response["status"]?.string }
        return jsonPath(response, "incomplete_details", "reason")?.string == "max_output_tokens" ? "length" : response["status"]?.string
    }

    public static func parseToolcallActionsResponse(output: [JSONDict], formatErrorTemplate: String, templateKwargs: JSONDict = [:], tools: [Tool] = []) throws -> [JSONDict] {
        func errorMessage(_ text: String) -> JSONDict {
            [
                "type": "message",
                "role": "user",
                "content": .array([["type": "input_text", "text": .string(text)]]),
                "extra": .object(["interrupt_type": "FormatError"]),
            ]
        }
        func raiseFormatError(_ error: String, hasToolCalls: Bool) throws -> Never {
            let variables = recursiveMerge(templateKwargs, ["error": .string(error), "actions": .array([]), "has_tool_calls": .bool(hasToolCalls)])
            throw AgentInterrupt.formatError([errorMessage(try renderTemplate(formatErrorTemplate, variables: variables))])
        }
        let toolCalls = output.filter { $0["type"]?.string == "function_call" }
        if toolCalls.isEmpty {
            try raiseFormatError("No tool calls found in the response. Every response MUST include at least one tool call.", hasToolCalls: false)
        }
        var toolsByName: [String: Tool] = [:]
        for tool in tools { toolsByName[tool.name] = tool }
        var actions: [JSONDict] = []
        for toolCall in toolCalls {
            var errorMessageText = ""
            var arguments: JSONDict = [:]
            do {
                guard case .object(let parsed) = try JSONValue.parse(toolCall["arguments"]?.string ?? "{}") else {
                    throw MiniSWEError.invalidJSON("tool arguments are not an object")
                }
                arguments = parsed
            } catch {
                errorMessageText += "Error parsing tool call arguments: \(error.localizedDescription)."
            }
            let name = toolCall["name"]?.string ?? ""
            if tools.isEmpty {
                if name != "bash" { errorMessageText += "Unknown tool '\(name)'." }
                if arguments["command"] == nil { errorMessageText += "Missing 'command' argument in bash tool call." }
            } else if let tool = toolsByName[name] {
                do { try tool.validate(action: arguments) } catch { errorMessageText += "\(String(describing: error))." }
            } else {
                errorMessageText += "Unknown tool '\(name)'."
            }
            if !errorMessageText.isEmpty { try raiseFormatError(errorMessageText.trimmingCharacters(in: .whitespaces), hasToolCalls: true) }
            var action = arguments
            action["_mswea_tool"] = .string(name)
            action["_mswea_tool_call_id"] = toolCall["call_id"] ?? toolCall["id"] ?? .null
            actions.append(action)
        }
        return actions
    }

    public static func formatResponseAPIObservationMessages(actions: [JSONDict], outputs: [JSONDict], observationTemplate: String, templateVars: JSONDict = [:]) throws -> [JSONDict] {
        let notExecuted: JSONDict = ["output": "", "returncode": -1, "exception_info": "action was not executed"]
        var padded = outputs
        while padded.count < actions.count { padded.append(notExecuted) }
        return try zip(actions, padded).map { action, output in
            let content = try renderTemplate(observationTemplate, variables: recursiveMerge(templateVars, ["output": .object(output)]))
            var message: JSONDict = ["extra": .object(observationExtra(output))]
            if let id = action["_mswea_tool_call_id"] ?? action["tool_call_id"], !id.isNullish {
                message["type"] = "function_call_output"
                message["call_id"] = id
                message["output"] = .string(content)
            } else {
                message["type"] = "message"
                message["role"] = "user"
                message["content"] = .array([["type": "input_text", "text": .string(content)]])
            }
            return message
        }
    }

    private static func observationExtra(_ output: JSONDict) -> JSONDict {
        var extra = output["extra"]?.object ?? [:]
        extra["raw_output"] = output["output"] ?? ""
        extra["returncode"] = output["returncode"] ?? .null
        extra["timestamp"] = .double(Date().timeIntervalSince1970)
        extra["exception_info"] = output["exception_info"] ?? .null
        return extra
    }
}
