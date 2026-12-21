// Copyright (c) 2025 Kilian A. Lieret and Carlos E. Jimenez
// Copyright (c) 2026 Jeongcheol Kim
// Licensed under the MIT License (SPDX-License-Identifier: MIT).

import Foundation
import SwiftSWEAgent
import SwiftSWEAgentTools
#if os(Linux)
import FoundationNetworking
#endif

public enum HTTPProvider: String, Sendable {
    case litellm
    case openrouter
    case requesty
    case portkey
}

public enum HTTPAPIStyle: Sendable {
    case chatCompletions
    case responses
}

public enum ActionParsingStyle: Sendable {
    case toolcalls
    case text
}

public struct HTTPModelConfig {
    public var modelName: String
    public var modelKwargs: JSONDict
    public var setCacheControl: String?
    public var costTracking = ProcessInfo.processInfo.environment["MSWEA_COST_TRACKING"] ?? "default"
    public var formatErrorTemplate = "{{ error }}"
    public var observationTemplate = "{% if output.exception_info %}<exception>{{output.exception_info}}</exception>\n{% endif %}<returncode>{{output.returncode}}</returncode>\n<output>\n{{output.output}}</output>"
    public var multimodalRegex = ""
    public var actionRegex = "```mswea_bash_command\\s*\\n(.*?)\\n```"
    public var provider = ""
    public var litellmModelNameOverride = ""
    public var costPerCall: Double?

    public init(_ dict: JSONDict) {
        modelName = dict.stringValue("model_name")
        modelKwargs = dict.dictValue("model_kwargs")
        setCacheControl = dict["set_cache_control"]?.string
        costTracking = dict.stringValue("cost_tracking", default: ProcessInfo.processInfo.environment["MSWEA_COST_TRACKING"] ?? "default")
        formatErrorTemplate = dict.stringValue("format_error_template", default: "{{ error }}")
        observationTemplate = dict.stringValue("observation_template", default: observationTemplate)
        multimodalRegex = dict.stringValue("multimodal_regex")
        actionRegex = dict.stringValue("action_regex", default: "```mswea_bash_command\\s*\\n(.*?)\\n```")
        provider = dict.stringValue("provider")
        litellmModelNameOverride = dict.stringValue("litellm_model_name_override")
        costPerCall = dict["cost_per_call"]?.double
    }

    public var json: JSONDict {
        var object: JSONDict = [
            "model_name": .string(modelName), "model_kwargs": .object(modelKwargs), "cost_tracking": .string(costTracking),
            "format_error_template": .string(formatErrorTemplate), "observation_template": .string(observationTemplate),
            "multimodal_regex": .string(multimodalRegex), "action_regex": .string(actionRegex), "provider": .string(provider),
            "litellm_model_name_override": .string(litellmModelNameOverride),
        ]
        object["set_cache_control"] = setCacheControl.map(JSONValue.string) ?? .null
        object["cost_per_call"] = costPerCall.map(JSONValue.double) ?? .null
        return object
    }
}

public enum HTTPClient {
    public static func postJSON(url: String, payload: JSONDict, headers: [String: String], timeout: TimeInterval = 60) throws -> (status: Int, body: JSONDict, text: String) {
        guard let endpoint = URL(string: url) else { throw MiniSWEError.apiError("Invalid API URL: \(url)") }
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        request.httpBody = try JSONValue.object(payload).encodeJSON()

        final class ResponseBox: @unchecked Sendable {
            var data: Data?
            var response: URLResponse?
            var error: Error?
        }
        let box = ResponseBox()
        let semaphore = DispatchSemaphore(value: 0)
        let task = URLSession.shared.dataTask(with: request) { data, urlResponse, error in
            box.data = data
            box.response = urlResponse
            box.error = error
            semaphore.signal()
        }
        task.resume()
        if semaphore.wait(timeout: .now() + timeout + 5) == .timedOut {
            task.cancel()
            throw MiniSWEError.apiError("Request timed out")
        }
        if let requestError = box.error { throw MiniSWEError.apiError("Request failed: \(requestError.localizedDescription)") }
        let status = (box.response as? HTTPURLResponse)?.statusCode ?? -1
        let text = box.data.map { String(decoding: $0, as: UTF8.self) } ?? ""
        var body: JSONDict = [:]
        if let data = box.data, case .object(let object)? = try? JSONValue.parse(data) { body = object }
        return (status, body, text)
    }
}

open class HTTPModel: Model {
    public let config: HTTPModelConfig
    public let provider: HTTPProvider
    public let apiStyle: HTTPAPIStyle
    public let parsingStyle: ActionParsingStyle
    public var modelName: String { config.modelName }
    public let typeName: String

    public init(config rawConfig: JSONDict, provider: HTTPProvider, apiStyle: HTTPAPIStyle = .chatCompletions, parsingStyle: ActionParsingStyle = .toolcalls, typeName: String = "HTTPModel") {
        config = HTTPModelConfig(rawConfig)
        self.provider = provider
        self.apiStyle = apiStyle
        self.parsingStyle = parsingStyle
        self.typeName = typeName
    }

    private var apiKey: String {
        let environment = ProcessInfo.processInfo.environment
        switch provider {
        case .openrouter: return environment["OPENROUTER_API_KEY"] ?? ""
        case .requesty: return environment["REQUESTY_API_KEY"] ?? ""
        case .portkey: return environment["PORTKEY_API_KEY"] ?? ""
        case .litellm:
            let lower = config.modelName.lowercased()
            if lower.hasPrefix("anthropic/") || lower.contains("claude") { return environment["ANTHROPIC_API_KEY"] ?? "" }
            if lower.hasPrefix("gemini/") || lower.contains("gemini") { return environment["GEMINI_API_KEY"] ?? environment["GOOGLE_API_KEY"] ?? "" }
            return environment["OPENAI_API_KEY"] ?? environment["LITELLM_API_KEY"] ?? ""
        }
    }

    private var endpoint: String {
        switch provider {
        case .openrouter:
            return apiStyle == .responses ? "https://openrouter.ai/api/v1/responses" : "https://openrouter.ai/api/v1/chat/completions"
        case .requesty:
            return "https://router.requesty.ai/v1/chat/completions"
        case .portkey:
            return apiStyle == .responses ? "https://api.portkey.ai/v1/responses" : "https://api.portkey.ai/v1/chat/completions"
        case .litellm:
            let lower = config.modelName.lowercased()
            if lower.hasPrefix("anthropic/") || lower.contains("claude") { return "https://api.anthropic.com/v1/messages" }
            if lower.hasPrefix("gemini/") || lower.contains("gemini") { return "https://generativelanguage.googleapis.com/v1beta/openai/chat/completions" }
            if let base = ProcessInfo.processInfo.environment["MSWEA_LITELLM_API_BASE"] ?? ProcessInfo.processInfo.environment["OPENAI_BASE_URL"], !base.isEmpty {
                return base.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + (apiStyle == .responses ? "/responses" : "/chat/completions")
            }
            return "https://api.openai.com/v1/chat/completions"
        }
    }


    private var wireModelName: String {
        guard provider == .litellm else { return config.modelName }
        let parts = config.modelName.split(separator: "/", maxSplits: 1)
        guard parts.count == 2 else { return config.modelName }
        if ["anthropic", "openai", "gemini"].contains(parts[0].lowercased()) { return String(parts[1]) }
        return config.modelName
    }

    private var usesAnthropicMessagesAPI: Bool {
        provider == .litellm && endpoint == "https://api.anthropic.com/v1/messages"
    }

    private func headers() -> [String: String] {
        var result: [String: String] = [:]
        if usesAnthropicMessagesAPI {
            result["x-api-key"] = apiKey
            result["anthropic-version"] = "2023-06-01"
            return result
        }
        result["Authorization"] = "Bearer \(apiKey)"
        if provider == .requesty {
            result["HTTP-Referer"] = "https://github.com/SWE-agent/mini-swe-agent"
            result["X-Title"] = "swift-swe-agent"
        }
        if provider == .portkey, let virtualKey = ProcessInfo.processInfo.environment["PORTKEY_VIRTUAL_KEY"], !virtualKey.isEmpty {
            result["x-portkey-virtual-key"] = virtualKey
        } else if provider == .portkey, !config.provider.isEmpty {
            result["x-portkey-provider"] = config.provider
        }
        return result
    }

    public func prepareMessagesForAPI(_ messages: [JSONDict]) -> [JSONDict] {
        var prepared: [JSONDict]
        if apiStyle == .responses {
            prepared = messages.flatMap { message -> [JSONDict] in
                if message["object"]?.string == "response", case .array(let output)? = message["output"] {
                    return output.compactMap(\.object).map { item in item.filter { $0.key != "extra" } }
                }
                return [message.filter { $0.key != "extra" }]
            }
        } else {
            prepared = messages.map { $0.filter { $0.key != "extra" } }
            prepared = AnthropicCompatibility.reorderThinkingBlocks(prepared)
            prepared = AnthropicCompatibility.setCacheControl(prepared, mode: config.setCacheControl)
        }
        return prepared
    }

    func payload(messages: [JSONDict], tools: [Tool] = []) throws -> JSONDict {
        var base = recursiveMerge(config.modelKwargs, [
            "model": .string(wireModelName),
        ])
        base.removeValue(forKey: "drop_params")
        if usesAnthropicMessagesAPI {
            var systemTexts: [String] = []
            var anthropicMessages: [JSONValue] = []
            for message in messages {
                let role = message["role"]?.string ?? "user"
                if role == "system" {
                    systemTexts.append(ContentFormatting.contentString(message))
                    continue
                }
                if role == "tool" {
                    anthropicMessages.append(.object([
                        "role": "user",
                        "content": .array([["type": "tool_result", "tool_use_id": message["tool_call_id"] ?? "", "content": message["content"] ?? ""]]),
                    ]))
                    continue
                }
                if role == "assistant", case .array(let toolCalls)? = message["tool_calls"], !toolCalls.isEmpty {
                    var blocks: [JSONValue] = []
                    if let text = message["content"]?.string, !text.isEmpty { blocks.append(["type": "text", "text": .string(text)]) }
                    for call in toolCalls.compactMap(\.object) {
                        let arguments = jsonPath(call, "function", "arguments")?.string ?? "{}"
                        let input = (try? JSONValue.parse(arguments)) ?? .object([:])
                        blocks.append(.object([
                            "type": "tool_use", "id": call["id"] ?? .string(UUID().uuidString),
                            "name": jsonPath(call, "function", "name") ?? "bash", "input": input,
                        ]))
                    }
                    anthropicMessages.append(.object(["role": "assistant", "content": .array(blocks)]))
                    continue
                }
                anthropicMessages.append(.object(["role": .string(role == "assistant" ? "assistant" : "user"), "content": message["content"] ?? ""]))
            }
            base["messages"] = .array(anthropicMessages)
            if !systemTexts.isEmpty { base["system"] = .string(systemTexts.joined(separator: "\n\n")) }
            base["max_tokens"] = base["max_tokens"] ?? 4096
            let anthropicTools = tools.compactMap { tool -> JSONValue? in
                guard let schema = tool.chatCompletionSchema, let function = schema["function"]?.object else { return nil }
                return .object([
                    "name": function["name"] ?? .string(tool.name),
                    "description": function["description"] ?? "",
                    "input_schema": function["parameters"] ?? .object([:]),
                ])
            }
            if !anthropicTools.isEmpty { base["tools"] = .array(anthropicTools) }
            let allowedKeys: Set<String> = ["model", "messages", "system", "max_tokens", "metadata", "stop_sequences", "temperature", "top_p", "top_k", "tools", "tool_choice", "thinking", "output_config", "service_tier"]
            return base.filter { allowedKeys.contains($0.key) }
        }
        if apiStyle == .responses {
            base["input"] = .array(messages.map(JSONValue.object))
            let responseTools = tools.compactMap { $0.responseAPISchema.map(JSONValue.object) }
            if !responseTools.isEmpty { base["tools"] = .array(responseTools) }
        } else {
            base["messages"] = .array(messages.map(JSONValue.object))
            let chatTools = tools.compactMap { $0.chatCompletionSchema.map(JSONValue.object) }
            if parsingStyle == .toolcalls, !chatTools.isEmpty { base["tools"] = .array(chatTools) }
            if provider == .openrouter { base["usage"] = .object(["include": true]) }
        }
        return base
    }

    private func performQuery(messages: [JSONDict], tools: [Tool]) throws -> JSONDict {
        if apiKey.isEmpty {
            throw MiniSWEError.authenticationError("API key is missing. You can permanently set it with `mini-extra config set KEY VALUE`.")
        }
        let result = try HTTPClient.postJSON(url: endpoint, payload: try payload(messages: messages, tools: tools), headers: headers())
        if result.status == 401 || result.status == 403 {
            throw MiniSWEError.authenticationError("Authentication failed. You can permanently set your API key with `mini-extra config set KEY VALUE`.")
        }
        guard (200..<300).contains(result.status) else {
            throw MiniSWEError.apiError("HTTP \(result.status): \(result.text)")
        }
        if usesAnthropicMessagesAPI { return try anthropicToOpenAIResponse(result.body) }
        return result.body
    }

    private func anthropicToOpenAIResponse(_ response: JSONDict) throws -> JSONDict {
        var text = ""
        var toolCalls: [JSONValue] = []
        if case .array(let blocks)? = response["content"] {
            for block in blocks.compactMap(\.object) {
                if block["type"]?.string == "text" { text += block["text"]?.string ?? "" }
                if block["type"]?.string == "tool_use" {
                    let arguments = (try? (block["input"] ?? .object([:])).jsonString(pretty: false)) ?? "{}"
                    toolCalls.append(.object([
                        "id": block["id"] ?? .string(UUID().uuidString), "type": "function",
                        "function": .object(["name": block["name"] ?? "bash", "arguments": .string(arguments)]),
                    ]))
                }
            }
        }
        let finishReason = response["stop_reason"]?.string == "max_tokens" ? "length" : "stop"
        return [
            "object": "chat.completion",
            "model": response["model"] ?? .string(config.modelName),
            "choices": .array([[
                "index": 0,
                "finish_reason": .string(finishReason),
                "message": .object(["role": "assistant", "content": .string(text), "tool_calls": .array(toolCalls)]),
            ]]),
            "usage": response["usage"] ?? .object([:]),
            "anthropic_response": .object(response),
        ]
    }

    open func query(messages: [JSONDict], tools: [Tool]) throws -> JSONDict {
        let prepared = prepareMessagesForAPI(messages)
        let response = try Retry.run(abortOn: { error in
            if case MiniSWEError.authenticationError = error { return true }
            return false
        }) {
            try self.performQuery(messages: prepared, tools: tools)
        }
        let costOutput = try calculateCost(response)
        try globalModelStats.add(costOutput["cost"]?.double ?? 0)
        var actions: [JSONDict]
        do {
            actions = try parseActions(response, tools: tools)
        } catch AgentInterrupt.formatError(let errorMessages) {
            var updated = errorMessages
            if !updated.isEmpty {
                var extra = updated[0]["extra"]?.object ?? [:]
                extra.merge(costOutput) { _, new in new }
                extra["response"] = .object(response)
                updated[0]["extra"] = .object(extra)
            }
            throw AgentInterrupt.formatError(updated)
        }
        var message: JSONDict
        if apiStyle == .responses {
            message = response
        } else {
            message = response["choices"]?[0]?["message"]?.object ?? [:]
        }
        var extra = message["extra"]?.object ?? [:]
        extra["actions"] = .array(actions.map(JSONValue.object))
        extra["response"] = .object(response)
        extra.merge(costOutput) { _, new in new }
        extra["timestamp"] = .double(Date().timeIntervalSince1970)
        message["extra"] = .object(extra)
        return message
    }

    private func calculateCost(_ response: JSONDict) throws -> JSONDict {
        if let costPerCall = config.costPerCall { return ["cost": .double(costPerCall)] }
        let cost = jsonPath(response, "usage", "cost")?.double ?? response["cost"]?.double ?? 0
        if cost <= 0 && config.costTracking != "ignore_errors" {
            throw MiniSWEError.processFailed("No valid cost information available for model \(config.modelName). Set cost_tracking: 'ignore_errors' or MSWEA_COST_TRACKING='ignore_errors' to ignore this error.")
        }
        return ["cost": .double(cost)]
    }

    private func parseActions(_ response: JSONDict, tools: [Tool]) throws -> [JSONDict] {
        if apiStyle == .responses {
            let output = response["output"]?.array?.compactMap(\.object) ?? []
            return try ActionParsing.parseToolcallActionsResponse(output: output, formatErrorTemplate: config.formatErrorTemplate, templateKwargs: ["finish_reason": .string(ActionParsing.finishReasonFromResponsesAPI(response) ?? "")], tools: tools)
        }
        let choice = response["choices"]?[0]?.object ?? [:]
        if parsingStyle == .text {
            return try ActionParsing.parseRegexActions(
                content: jsonPath(choice, "message", "content")?.string ?? "",
                actionRegex: config.actionRegex,
                formatErrorTemplate: config.formatErrorTemplate,
                templateKwargs: ["finish_reason": choice["finish_reason"] ?? .null]
            )
        }
        let toolCalls = jsonPath(choice, "message", "tool_calls")?.array?.compactMap(\.object) ?? []
        return try ActionParsing.parseToolcallActions(toolCalls: toolCalls, formatErrorTemplate: config.formatErrorTemplate, templateKwargs: ["finish_reason": choice["finish_reason"] ?? .null], tools: tools)
    }

    open func formatMessage(_ fields: JSONDict) -> JSONDict {
        if apiStyle == .responses {
            let role = fields["role"]?.string ?? "user"
            let content = fields["content"] ?? .string("")
            var message: JSONDict = [
                "type": "message", "role": .string(role),
                "content": content.string != nil ? .array([["type": "input_text", "text": content]]) : content,
            ]
            if let extra = fields["extra"] { message["extra"] = extra }
            return message
        }
        return Multimodal.expand(fields, pattern: config.multimodalRegex)
    }

    open func formatObservationMessages(message: JSONDict, outputs: [JSONDict], templateVars: JSONDict?) throws -> [JSONDict] {
        let actions = jsonPath(message, "extra", "actions")?.array?.compactMap(\.object) ?? []
        if apiStyle == .responses {
            return try ActionParsing.formatResponseAPIObservationMessages(actions: actions, outputs: outputs, observationTemplate: config.observationTemplate, templateVars: templateVars ?? [:])
        }
        if parsingStyle == .text {
            return try ActionParsing.formatObservationMessages(outputs: outputs, observationTemplate: config.observationTemplate, templateVars: templateVars ?? [:], multimodalRegex: config.multimodalRegex)
        }
        return try ActionParsing.formatToolcallObservationMessages(actions: actions, outputs: outputs, observationTemplate: config.observationTemplate, templateVars: templateVars ?? [:], multimodalRegex: config.multimodalRegex)
    }

    open func templateVars() -> JSONDict { config.json }

    open func serialize() -> JSONDict {
        ["info": .object(["config": .object(["model": .object(config.json), "model_type": .string(typeName)])])]
    }
}

public final class LitellmModel: HTTPModel {
    public init(config: JSONDict) { super.init(config: config, provider: .litellm, typeName: "swiftsweagent.models.litellm_model.LitellmModel") }
}
public final class LitellmTextbasedModel: HTTPModel {
    public init(config: JSONDict) { super.init(config: config, provider: .litellm, parsingStyle: .text, typeName: "swiftsweagent.models.litellm_textbased_model.LitellmTextbasedModel") }
}
public final class LitellmResponseModel: HTTPModel {
    public init(config: JSONDict) { super.init(config: config, provider: .litellm, apiStyle: .responses, typeName: "swiftsweagent.models.litellm_response_model.LitellmResponseModel") }
}
public final class OpenRouterModel: HTTPModel {
    public init(config: JSONDict) { super.init(config: config, provider: .openrouter, typeName: "swiftsweagent.models.openrouter_model.OpenRouterModel") }
}
public final class OpenRouterTextbasedModel: HTTPModel {
    public init(config: JSONDict) { super.init(config: config, provider: .openrouter, parsingStyle: .text, typeName: "swiftsweagent.models.openrouter_textbased_model.OpenRouterTextbasedModel") }
}
public final class OpenRouterResponseModel: HTTPModel {
    public init(config: JSONDict) { super.init(config: config, provider: .openrouter, apiStyle: .responses, typeName: "swiftsweagent.models.openrouter_response_model.OpenRouterResponseModel") }
}
public final class RequestyModel: HTTPModel {
    public init(config: JSONDict) { super.init(config: config, provider: .requesty, typeName: "swiftsweagent.models.requesty_model.RequestyModel") }
}
public final class PortkeyModel: HTTPModel {
    public init(config: JSONDict) { super.init(config: config, provider: .portkey, typeName: "swiftsweagent.models.portkey_model.PortkeyModel") }
}
public final class PortkeyResponseAPIModel: HTTPModel {
    public init(config: JSONDict) { super.init(config: config, provider: .portkey, apiStyle: .responses, typeName: "swiftsweagent.models.portkey_response_model.PortkeyResponseAPIModel") }
}

public enum ModelFactory {
    public static func model(config input: JSONDict) throws -> Model {
        var config = input
        let modelName = config["model_name"]?.string ?? ProcessInfo.processInfo.environment["MSWEA_MODEL_NAME"] ?? ""
        guard !modelName.isEmpty else { throw MiniSWEError.missingConfiguration("No default model set. Please run `mini-extra config setup` to set one.") }
        config["model_name"] = .string(modelName)
        if config["set_cache_control"] == nil && ["anthropic", "sonnet", "opus", "claude"].contains(where: { modelName.lowercased().contains($0) }) {
            config["set_cache_control"] = "default_end"
        }
        let kind = config["model_class"]?.string ?? "litellm"
        switch canonicalName(kind) {
        case "litellm": return LitellmModel(config: config)
        case "litellm_textbased": return LitellmTextbasedModel(config: config)
        case "litellm_response": return LitellmResponseModel(config: config)
        case "openrouter": return OpenRouterModel(config: config)
        case "openrouter_textbased": return OpenRouterTextbasedModel(config: config)
        case "openrouter_response": return OpenRouterResponseModel(config: config)
        case "portkey": return PortkeyModel(config: config)
        case "portkey_response": return PortkeyResponseAPIModel(config: config)
        case "requesty": return RequestyModel(config: config)
        case "deterministic": return DeterministicModel(config: config)
        case "roulette": return try RouletteModel(config: config)
        case "interleaving": return try InterleavingModel(config: config)
        default: throw MiniSWEError.unknownModelClass(kind)
        }
    }

    private static func canonicalName(_ spec: String) -> String {
        if spec.contains(".") {
            for name in ["litellm_textbased", "litellm_response", "openrouter_textbased", "openrouter_response", "portkey_response", "litellm", "openrouter", "portkey", "requesty", "deterministic", "interleaving", "roulette"] where spec.lowercased().contains(name) { return name }
        }
        return spec
    }
}
