// Copyright (c) 2025 Kilian A. Lieret and Carlos E. Jimenez
// Copyright (c) 2026 Jeongcheol Kim
// Licensed under the MIT License (SPDX-License-Identifier: MIT).

import Testing
@testable import SwiftSWEAgent
@testable import SwiftSWEAgentProviders
import SwiftSWEAgentTools
import SwiftSWEAgentEnvironments
import SwiftSWEAgentRun

@Suite(.serialized)
struct ModelUtilityTests {
    @Test
    func testMultimodalExpansionExtractsImageAndPreservesText() throws {
        let input = "before<MSWEA_MULTIMODAL_CONTENT><CONTENT_TYPE>image_url</CONTENT_TYPE>https://example.test/image.png</MSWEA_MULTIMODAL_CONTENT>after"
        let expanded = Multimodal.expand(["content": .string(input)], pattern: Multimodal.defaultRegex)
        let content = try #require(expanded["content"]?.array)
        #expect(content[0]["type"]?.string == "text")
        #expect(content[0]["text"]?.string == "before")
        #expect(content[1]["type"]?.string == "image_url")
        #expect(content[1]["image_url"]?["url"]?.string == "https://example.test/image.png")
        #expect(content[2]["text"]?.string == "after")
    }

    @Test
    func testMultimodalExpansionWithoutMatchesUsesSingleTextBlock() {
        let expanded = Multimodal.expand(["content": "plain"], pattern: Multimodal.defaultRegex)
        #expect(expanded["content"]?[0]?["type"]?.string == "text")
        #expect(expanded["content"]?[0]?["text"]?.string == "plain")
    }

    @Test
    func testAnthropicThinkingBlocksMoveBeforeTextAndGetFallbackText() {
        let thinking: JSONDict = ["type": "thinking", "thinking": "reasoning"]
        let text: JSONDict = ["type": "text", "text": "answer"]
        let reordered = AnthropicCompatibility.reorderThinkingBlocks([["role": "assistant", "content": .array([.object(text), .object(thinking)])]])
        #expect(reordered[0]["content"]?[0]?["type"]?.string == "thinking")
        #expect(reordered[0]["content"]?[1]?["type"]?.string == "text")

        let onlyThinking = AnthropicCompatibility.reorderThinkingBlocks([["role": "assistant", "content": .array([.object(thinking)])]])
        #expect(onlyThinking[0]["content"]?.array?.count == 2)
        #expect(onlyThinking[0]["content"]?[1]?["type"]?.string == "text")
    }

    @Test
    func testCacheControlOnlyMarksFinalMessageAndClearsEarlierOnes() {
        let messages: [JSONDict] = [
            ["role": "user", "content": .array([["type": "text", "text": "old", "cache_control": ["type": "ephemeral"]]])],
            ["role": "user", "content": "new"],
        ]
        let marked = AnthropicCompatibility.setCacheControl(messages, mode: "default_end")
        #expect(marked[0]["content"]?[0]?["cache_control"] == nil)
        #expect(marked[1]["content"]?[0]?["cache_control"]?["type"]?.string == "ephemeral")
    }

    @Test
    func testToolCacheControlUsesMessageLevelWorkaround() {
        let marked = AnthropicCompatibility.setCacheControl([["role": "tool", "content": "result"]], mode: "default_end")
        #expect(marked[0]["cache_control"]?["type"]?.string == "ephemeral")
        #expect(marked[0]["content"]?[0]?["cache_control"] == nil)
    }

    @Test
    func testContentStringHandlesTextToolCallsAndObservations() {
        #expect(ContentFormatting.contentString(["content": #"{"returncode":0,"output":"hi"}"#]) == "<output>\nhi\n<returncode>\n0")
        let withToolCall: JSONDict = ["tool_calls": .array([["function": .object(["arguments": #"{"command":"echo hi"}"#])]])]
        #expect(ContentFormatting.contentString(withToolCall) == "```\necho hi\n```")
    }

    @Test
    func testHTTPPayloadUsesProvidedCustomToolSchemas() throws {
        let tool = EchoTool()
        let model = LitellmModel(config: ["model_name": "openai/test", "model_kwargs": [:]])
        let payload = try model.payload(messages: [["role": "user", "content": "hello"]], tools: [tool])
        #expect(jsonPath(payload, "tools")?.array?.count == 1)
        #expect(jsonPath(payload, "tools")?.array?[0]["function"]?["name"]?.string == "echo")

        let anthropic = LitellmModel(config: ["model_name": "anthropic/claude-test", "model_kwargs": [:]])
        let anthropicPayload = try anthropic.payload(messages: [["role": "user", "content": "hello"]], tools: [tool])
        #expect(jsonPath(anthropicPayload, "tools")?.array?[0]["name"]?.string == "echo")
        #expect(jsonPath(anthropicPayload, "tools")?.array?[0]["input_schema"] != nil)

        let responseModel = OpenRouterResponseModel(config: ["model_name": "openai/test", "model_kwargs": [:]])
        let responsePayload = try responseModel.payload(messages: [], tools: [tool])
        #expect(jsonPath(responsePayload, "tools")?.array?[0]["name"]?.string == "echo")
    }

    @Test
    func testDeterministicModelReplaysOutputsAndSkipsControlActions() throws {
        let modelStats = GlobalModelStats()
        let model = DeterministicModel(config: ["outputs": .array([
            makeOutput(content: "sleep", actions: [["command": "/sleep 0.01"]]),
            makeOutput(content: "answer", actions: [["command": "echo hi"]], cost: 0.25),
        ].map(JSONValue.object)), "cost_per_call": 0.25], modelStats: modelStats)
        let output = try model.query(messages: [], tools: [])
        #expect(output["content"]?.string == "answer")
        #expect(model.currentIndex == 1)
        #expect(abs(modelStats.cost - 0.25) <= 0.0001)
    }

    @Test
    func testDeterministicModelExhaustionThrows() {
        let model = DeterministicModel(config: ["outputs": .array([])])
        #expect(throws: (any Error).self) { try model.query(messages: [], tools: []) }
    }

    @Test
    func testResponseAPIModelFormatsInputTextMessages() {
        let model = DeterministicResponseAPIToolcallModel(config: ["outputs": .array([])])
        let message = model.formatMessage(["role": "system", "content": "hello"])
        #expect(message["type"]?.string == "message")
        #expect(message["role"]?.string == "system")
        #expect(message["content"]?[0]?["type"]?.string == "input_text")
        #expect(message["content"]?[0]?["text"]?.string == "hello")
    }

    @Test
    func testAnthropicPayloadDropsLiteLLMControlParameters() throws {
        let model = LitellmModel(config: [
            "model_name": "anthropic/claude-test",
            "model_kwargs": ["drop_params": true, "parallel_tool_calls": true, "temperature": 0.2, "output_config": ["effort": "high"]],
        ])
        let payload = try model.payload(messages: [["role": "user", "content": "hello"]])
        #expect(payload["drop_params"] == nil)
        #expect(payload["parallel_tool_calls"] == nil)
        #expect(payload["temperature"]?.double == 0.2)
        #expect(jsonPath(payload, "output_config", "effort")?.string == "high")
        #expect(payload["model"]?.string == "claude-test")
    }

    @Test
    func testHTTPModelSerializationAndTemplateVars() {
        let model = OpenRouterModel(config: ["model_name": "test/model", "cost_tracking": "ignore_errors", "model_kwargs": ["temperature": 0.2]])
        #expect(model.modelName == "test/model")
        #expect(model.templateVars()["model_name"]?.string == "test/model")
        #expect(model.templateVars()["model_kwargs"]?["temperature"] == 0.2)
        #expect(jsonPath(model.serialize(), "info", "config", "model_type")?.string == "swiftsweagent.models.openrouter_model.OpenRouterModel")
    }
}
