// Copyright (c) 2025 Kilian A. Lieret and Carlos E. Jimenez
// Copyright (c) 2026 Jeongcheol Kim
// Licensed under the MIT License (SPDX-License-Identifier: MIT).

import XCTest
@testable import SwiftSWEAgent
@testable import SwiftSWEAgentProviders
import SwiftSWEAgentTools
import SwiftSWEAgentEnvironments
import SwiftSWEAgentRun

final class ModelUtilityTests: XCTestCase {
    func testMultimodalExpansionExtractsImageAndPreservesText() {
        let input = "before<MSWEA_MULTIMODAL_CONTENT><CONTENT_TYPE>image_url</CONTENT_TYPE>https://example.test/image.png</MSWEA_MULTIMODAL_CONTENT>after"
        let expanded = Multimodal.expand(["content": .string(input)], pattern: Multimodal.defaultRegex)
        guard case .array(let content)? = expanded["content"] else { return XCTFail("content was not expanded") }
        XCTAssertEqual(content[0]["type"]?.string, "text")
        XCTAssertEqual(content[0]["text"]?.string, "before")
        XCTAssertEqual(content[1]["type"]?.string, "image_url")
        XCTAssertEqual(content[1]["image_url"]?["url"]?.string, "https://example.test/image.png")
        XCTAssertEqual(content[2]["text"]?.string, "after")
    }

    func testMultimodalExpansionWithoutMatchesUsesSingleTextBlock() {
        let expanded = Multimodal.expand(["content": "plain"], pattern: Multimodal.defaultRegex)
        XCTAssertEqual(expanded["content"]?[0]?["type"]?.string, "text")
        XCTAssertEqual(expanded["content"]?[0]?["text"]?.string, "plain")
    }

    func testAnthropicThinkingBlocksMoveBeforeTextAndGetFallbackText() {
        let thinking: JSONDict = ["type": "thinking", "thinking": "reasoning"]
        let text: JSONDict = ["type": "text", "text": "answer"]
        let reordered = AnthropicCompatibility.reorderThinkingBlocks([["role": "assistant", "content": .array([.object(text), .object(thinking)])]])
        XCTAssertEqual(reordered[0]["content"]?[0]?["type"]?.string, "thinking")
        XCTAssertEqual(reordered[0]["content"]?[1]?["type"]?.string, "text")

        let onlyThinking = AnthropicCompatibility.reorderThinkingBlocks([["role": "assistant", "content": .array([.object(thinking)])]])
        XCTAssertEqual(onlyThinking[0]["content"]?.array?.count, 2)
        XCTAssertEqual(onlyThinking[0]["content"]?[1]?["type"]?.string, "text")
    }

    func testCacheControlOnlyMarksFinalMessageAndClearsEarlierOnes() {
        let messages: [JSONDict] = [
            ["role": "user", "content": .array([["type": "text", "text": "old", "cache_control": ["type": "ephemeral"]]])],
            ["role": "user", "content": "new"],
        ]
        let marked = AnthropicCompatibility.setCacheControl(messages, mode: "default_end")
        XCTAssertNil(marked[0]["content"]?[0]?["cache_control"])
        XCTAssertEqual(marked[1]["content"]?[0]?["cache_control"]?["type"]?.string, "ephemeral")
    }

    func testToolCacheControlUsesMessageLevelWorkaround() {
        let marked = AnthropicCompatibility.setCacheControl([["role": "tool", "content": "result"]], mode: "default_end")
        XCTAssertEqual(marked[0]["cache_control"]?["type"]?.string, "ephemeral")
        XCTAssertNil(marked[0]["content"]?[0]?["cache_control"])
    }

    func testContentStringHandlesTextToolCallsAndObservations() {
        XCTAssertEqual(ContentFormatting.contentString(["content": #"{"returncode":0,"output":"hi"}"#]), "<output>\nhi\n<returncode>\n0")
        let withToolCall: JSONDict = ["tool_calls": .array([["function": .object(["arguments": #"{"command":"echo hi"}"#])]])]
        XCTAssertEqual(ContentFormatting.contentString(withToolCall), "```\necho hi\n```")
    }

    func testHTTPPayloadUsesProvidedCustomToolSchemas() throws {
        let tool = EchoTool()
        let model = LitellmModel(config: ["model_name": "openai/test", "model_kwargs": [:]])
        let payload = try model.payload(messages: [["role": "user", "content": "hello"]], tools: [tool])
        XCTAssertEqual(jsonPath(payload, "tools")?.array?.count, 1)
        XCTAssertEqual(jsonPath(payload, "tools")?.array?[0]["function"]?["name"]?.string, "echo")

        let anthropic = LitellmModel(config: ["model_name": "anthropic/claude-test", "model_kwargs": [:]])
        let anthropicPayload = try anthropic.payload(messages: [["role": "user", "content": "hello"]], tools: [tool])
        XCTAssertEqual(jsonPath(anthropicPayload, "tools")?.array?[0]["name"]?.string, "echo")
        XCTAssertNotNil(jsonPath(anthropicPayload, "tools")?.array?[0]["input_schema"])

        let responseModel = OpenRouterResponseModel(config: ["model_name": "openai/test", "model_kwargs": [:]])
        let responsePayload = try responseModel.payload(messages: [], tools: [tool])
        XCTAssertEqual(jsonPath(responsePayload, "tools")?.array?[0]["name"]?.string, "echo")
    }

    func testDeterministicModelReplaysOutputsAndSkipsControlActions() throws {
        globalModelStats.reset()
        let model = DeterministicModel(config: ["outputs": .array([
            makeOutput(content: "sleep", actions: [["command": "/sleep 0.01"]]),
            makeOutput(content: "answer", actions: [["command": "echo hi"]], cost: 0.25),
        ].map(JSONValue.object)), "cost_per_call": 0.25])
        let output = try model.query(messages: [], tools: [])
        XCTAssertEqual(output["content"]?.string, "answer")
        XCTAssertEqual(model.currentIndex, 1)
        XCTAssertEqual(globalModelStats.cost, 0.25, accuracy: 0.0001)
    }

    func testDeterministicModelExhaustionThrows() {
        let model = DeterministicModel(config: ["outputs": .array([])])
        XCTAssertThrowsError(try model.query(messages: [], tools: []))
    }

    func testResponseAPIModelFormatsInputTextMessages() {
        let model = DeterministicResponseAPIToolcallModel(config: ["outputs": .array([])])
        let message = model.formatMessage(["role": "system", "content": "hello"])
        XCTAssertEqual(message["type"]?.string, "message")
        XCTAssertEqual(message["role"]?.string, "system")
        XCTAssertEqual(message["content"]?[0]?["type"]?.string, "input_text")
        XCTAssertEqual(message["content"]?[0]?["text"]?.string, "hello")
    }

    func testAnthropicPayloadDropsLiteLLMControlParameters() throws {
        let model = LitellmModel(config: [
            "model_name": "anthropic/claude-test",
            "model_kwargs": ["drop_params": true, "parallel_tool_calls": true, "temperature": 0.2, "output_config": ["effort": "high"]],
        ])
        let payload = try model.payload(messages: [["role": "user", "content": "hello"]])
        XCTAssertNil(payload["drop_params"])
        XCTAssertNil(payload["parallel_tool_calls"])
        XCTAssertEqual(payload["temperature"]?.double, 0.2)
        XCTAssertEqual(jsonPath(payload, "output_config", "effort")?.string, "high")
        XCTAssertEqual(payload["model"]?.string, "claude-test")
    }

    func testHTTPModelSerializationAndTemplateVars() {
        let model = OpenRouterModel(config: ["model_name": "test/model", "cost_tracking": "ignore_errors", "model_kwargs": ["temperature": 0.2]])
        XCTAssertEqual(model.modelName, "test/model")
        XCTAssertEqual(model.templateVars()["model_name"]?.string, "test/model")
        XCTAssertEqual(model.templateVars()["model_kwargs"]?["temperature"], 0.2)
        XCTAssertEqual(jsonPath(model.serialize(), "info", "config", "model_type")?.string, "swiftsweagent.models.openrouter_model.OpenRouterModel")
    }
}
