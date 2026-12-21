// Copyright (c) 2025 Kilian A. Lieret and Carlos E. Jimenez
// Copyright (c) 2026 Jeongcheol Kim
// Licensed under the MIT License (SPDX-License-Identifier: MIT).

import Foundation
import SwiftSWEAgent
import SwiftSWEAgentTools

public func makeOutput(content: String, actions: [JSONDict], cost: Double = 1.0) -> JSONDict {
    ["role": "assistant", "content": .string(content), "extra": .object(["actions": .array(actions.map(JSONValue.object)), "cost": .double(cost), "timestamp": .double(Date().timeIntervalSince1970)])]
}

public func makeToolcallOutput(content: String?, toolCalls: [JSONDict], actions: [JSONDict]) -> JSONDict {
    [
        "role": "assistant",
        "content": content.map(JSONValue.string) ?? .null,
        "tool_calls": .array(toolCalls.map(JSONValue.object)),
        "extra": .object(["actions": .array(actions.map(JSONValue.object)), "cost": 1.0, "timestamp": .double(Date().timeIntervalSince1970)]),
    ]
}

public func makeResponseAPIOutput(content: String?, actions: [JSONDict]) -> JSONDict {
    var output: [JSONValue] = []
    if let content, !content.isEmpty {
        output.append(.object(["type": "message", "role": "assistant", "content": .array([["type": "output_text", "text": .string(content)]])]))
    }
    for action in actions {
        let command = action["command"]?.string ?? ""
        let arguments = (try? JSONValue.object(["command": .string(command)]).jsonString(pretty: false)) ?? "{}"
        output.append(.object([
            "type": "function_call",
            "call_id": action["tool_call_id"] ?? "",
            "name": "bash",
            "arguments": .string(arguments),
        ]))
    }
    return ["object": "response", "output": .array(output), "extra": .object(["actions": .array(actions.map(JSONValue.object)), "cost": 1.0, "timestamp": .double(Date().timeIntervalSince1970)])]
}

public struct DeterministicModelConfig {
    public var outputs: [JSONDict]
    public var modelName = "deterministic"
    public var costPerCall = 1.0
    public var observationTemplate = "{% if output.exception_info -%}<exception>{{output.exception_info}}</exception>\n{% endif -%}<returncode>{{output.returncode}}</returncode>\n<output>\n{{output.output}}</output>"
    public var multimodalRegex = ""

    public init(_ dict: JSONDict) {
        outputs = dict.arrayValue("outputs").compactMap(\.object)
        modelName = dict.stringValue("model_name", default: "deterministic")
        costPerCall = dict.doubleValue("cost_per_call", default: 1.0)
        observationTemplate = dict.stringValue("observation_template", default: observationTemplate)
        multimodalRegex = dict.stringValue("multimodal_regex")
    }

    public var json: JSONDict {
        [
            "outputs": .array(outputs.map(JSONValue.object)), "model_name": .string(modelName), "cost_per_call": .double(costPerCall),
            "observation_template": .string(observationTemplate), "multimodal_regex": .string(multimodalRegex),
        ]
    }
}

public class DeterministicModel: Model {
    public let config: DeterministicModelConfig
    private let modelStats: GlobalModelStats
    public private(set) var currentIndex = -1
    public var modelName: String { config.modelName }

    public init(config: JSONDict, modelStats: GlobalModelStats = .shared) {
        self.config = DeterministicModelConfig(config)
        self.modelStats = modelStats
    }

    public func query(messages: [JSONDict], tools: [Tool]) throws -> JSONDict {
        while true {
            currentIndex += 1
            guard config.outputs.indices.contains(currentIndex) else { throw MiniSWEError.processFailed("DeterministicModel exhausted its outputs") }
            let output = config.outputs[currentIndex]
            if try processTestActions(jsonPath(output, "extra", "actions")?.array?.compactMap(\.object) ?? []) { continue }
            try modelStats.add(config.costPerCall)
            return output
        }
    }

    private func processTestActions(_ actions: [JSONDict]) throws -> Bool {
        for action in actions {
            if let raise = action["raise"]?.string, !raise.isEmpty { throw MiniSWEError.processFailed(raise) }
            let command = action["command"]?.string ?? ""
            if command.hasPrefix("/sleep ") {
                Thread.sleep(forTimeInterval: Double(command.replacingOccurrences(of: "/sleep ", with: "")) ?? 0)
                return true
            }
            if command.hasPrefix("/warning") {
                logger.warning(command.replacingOccurrences(of: "/warning", with: ""))
                return true
            }
        }
        return false
    }

    public func formatMessage(_ fields: JSONDict) -> JSONDict {
        Multimodal.expand(fields, pattern: config.multimodalRegex)
    }

    public func formatObservationMessages(message: JSONDict, outputs: [JSONDict], templateVars: JSONDict?) throws -> [JSONDict] {
        try ActionParsing.formatObservationMessages(outputs: outputs, observationTemplate: config.observationTemplate, templateVars: templateVars ?? [:], multimodalRegex: config.multimodalRegex)
    }

    public func templateVars() -> JSONDict { config.json }

    public func serialize() -> JSONDict {
        ["info": .object(["config": .object(["model": .object(config.json), "model_type": "swiftsweagent.models.test_models.DeterministicModel"])])]
    }
}

public final class DeterministicToolcallModel: DeterministicModel {
    public override func formatObservationMessages(message: JSONDict, outputs: [JSONDict], templateVars: JSONDict?) throws -> [JSONDict] {
        let actions = jsonPath(message, "extra", "actions")?.array?.compactMap(\.object) ?? []
        return try ActionParsing.formatToolcallObservationMessages(actions: actions, outputs: outputs, observationTemplate: config.observationTemplate, templateVars: templateVars ?? [:], multimodalRegex: config.multimodalRegex)
    }

    public override func serialize() -> JSONDict {
        ["info": .object(["config": .object(["model": .object(config.json), "model_type": "swiftsweagent.models.test_models.DeterministicToolcallModel"])])]
    }
}

public final class DeterministicResponseAPIToolcallModel: DeterministicModel {
    public override func formatMessage(_ fields: JSONDict) -> JSONDict {
        let role = fields["role"]?.string ?? "user"
        let content = fields["content"] ?? .string("")
        var message: JSONDict = [
            "type": "message",
            "role": .string(role),
            "content": content.string != nil ? .array([["type": "input_text", "text": content]]) : content,
        ]
        if let extra = fields["extra"] { message["extra"] = extra }
        return message
    }

    public override func formatObservationMessages(message: JSONDict, outputs: [JSONDict], templateVars: JSONDict?) throws -> [JSONDict] {
        let actions = jsonPath(message, "extra", "actions")?.array?.compactMap(\.object) ?? []
        return try ActionParsing.formatResponseAPIObservationMessages(actions: actions, outputs: outputs, observationTemplate: config.observationTemplate, templateVars: templateVars ?? [:])
    }

    public override func serialize() -> JSONDict {
        ["info": .object(["config": .object(["model": .object(config.json), "model_type": "swiftsweagent.models.test_models.DeterministicResponseAPIToolcallModel"])])]
    }
}
