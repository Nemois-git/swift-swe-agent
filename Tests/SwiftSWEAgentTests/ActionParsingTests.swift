// Copyright (c) 2025 Kilian A. Lieret and Carlos E. Jimenez
// Copyright (c) 2026 Jeongcheol Kim
// Licensed under the MIT License (SPDX-License-Identifier: MIT).

import XCTest
@testable import SwiftSWEAgent
import SwiftSWEAgentRun
import SwiftSWEAgentEnvironments
import SwiftSWEAgentTools

final class ActionParsingTests: XCTestCase {
    func testParseRegexActionExtractsExactlyOneCommand() throws {
        let content = "thoughts\n```mswea_bash_command\necho hello && ls\n```\nmore"
        XCTAssertEqual(try ActionParsing.parseRegexActions(content: content, actionRegex: "```mswea_bash_command\\s*\\n(.*?)\\n```", formatErrorTemplate: "{{ error }}"), [["command": "echo hello && ls"]])
    }

    func testParseRegexActionRaisesFormatErrorWithResponseAndCount() {
        XCTAssertThrowsError(try ActionParsing.parseRegexActions(content: "nothing", actionRegex: "```mswea_bash_command\\s*\\n(.*?)\\n```", formatErrorTemplate: "found {{actions|length}}: {{error}}")) { error in
            guard case AgentInterrupt.formatError(let messages) = error else { return XCTFail("wrong error \(error)") }
            XCTAssertEqual(messages.count, 1)
            XCTAssertEqual(messages[0]["role"]?.string, "user")
            XCTAssertTrue(messages[0]["content"]?.string?.contains("found 0") == true)
            XCTAssertEqual(jsonPath(messages[0], "extra", "n_actions")?.int, 0)
            XCTAssertEqual(jsonPath(messages[0], "extra", "model_response")?.string, "nothing")
        }
    }

    func testParseToolcallActionsParsesMultipleCommands() throws {
        let toolCalls: [JSONDict] = [
            ["id": "call1", "function": ["name": "bash", "arguments": #"{"command":"echo one"}"#]],
            ["id": "call2", "function": ["name": "bash", "arguments": #"{"command":"echo two"}"#]],
        ]
        XCTAssertEqual(try ActionParsing.parseToolcallActions(toolCalls: toolCalls, formatErrorTemplate: "{{ error }}"), [
            ["command": "echo one", "_mswea_tool": "bash", "_mswea_tool_call_id": "call1"],
            ["command": "echo two", "_mswea_tool": "bash", "_mswea_tool_call_id": "call2"],
        ])
    }

    func testBashToolcallArgumentsCannotOverrideToolRouting() throws {
        let parsed = try ActionParsing.parseToolcallActions(
            toolCalls: [["id": "call1", "function": ["name": "bash", "arguments": #"{"command":"echo hi","name":"not-a-tool","tool":"not-a-tool"}"#]]],
            formatErrorTemplate: "{{ error }}"
        )
        XCTAssertEqual(parsed[0]["_mswea_tool"]?.string, "bash")
        XCTAssertEqual(parsed[0]["tool"]?.string, "not-a-tool")
        XCTAssertEqual(parsed[0]["name"]?.string, "not-a-tool")
        XCTAssertEqual(parsed[0]["command"]?.string, "echo hi")
        let agent = DefaultAgent(model: EmptyModel(), tools: [])
        XCTAssertEqual(agent.toolName(for: parsed[0]), "bash")
    }

    func testParseToolcallRejectsMissingUnknownAndMalformedCalls() {
        let cases: [[JSONDict]] = [
            [],
            [["id": "x", "function": ["name": "python", "arguments": #"{"command":"echo x"}"#]]],
            [["id": "x", "function": ["name": "bash", "arguments": "not json"]]],
            [["id": "x", "function": ["name": "bash", "arguments": #"{"cmd":"echo x"}"#]]],
        ]
        for toolCalls in cases {
            XCTAssertThrowsError(try ActionParsing.parseToolcallActions(toolCalls: toolCalls, formatErrorTemplate: "{{ error }}")) { error in
                guard case AgentInterrupt.formatError = error else { return XCTFail("wrong error") }
            }
        }
    }

    func testParseToolcallActionsSupportsCustomToolSchemas() throws {
        let tool = EchoTool()
        let parsed = try ActionParsing.parseToolcallActions(
            toolCalls: [["id": "call1", "function": ["name": "echo", "arguments": #"{"text":"hello"}"#]]],
            formatErrorTemplate: "{{ error }}",
            tools: [tool]
        )
        XCTAssertEqual(parsed, [["text": "hello", "_mswea_tool": "echo", "_mswea_tool_call_id": "call1"]])
        XCTAssertThrowsError(try ActionParsing.parseToolcallActions(
            toolCalls: [["id": "call1", "function": ["name": "echo", "arguments": #"{"wrong":"hello"}"#]]],
            formatErrorTemplate: "{{ error }}",
            tools: [tool]
        )) { error in
            guard case AgentInterrupt.formatError = error else { return XCTFail("wrong error \(error)") }
        }
    }

    func testToolcallObservationPadsMissingOutputsAndUsesToolRole() throws {
        let messages = try ActionParsing.formatToolcallObservationMessages(
            actions: [["command": "echo x", "tool_call_id": "id1"], ["command": "echo y", "tool_call_id": "id2"]],
            outputs: [["output": "x", "returncode": 0, "exception_info": ""]],
            observationTemplate: "<returncode>{{output.returncode}}</returncode><output>{{output.output}}</output>"
        )
        XCTAssertEqual(messages.count, 2)
        XCTAssertEqual(messages[0]["role"]?.string, "tool")
        XCTAssertEqual(messages[0]["tool_call_id"]?.string, "id1")
        XCTAssertEqual(jsonPath(messages[1], "extra", "exception_info")?.string, "action was not executed")
        XCTAssertEqual(jsonPath(messages[1], "extra", "returncode")?.int, -1)
    }

    func testResponseAPIActionParsingAndFormatting() throws {
        let output: [JSONDict] = [[
            "type": "function_call", "call_id": "call1", "name": "bash", "arguments": #"{"command":"echo hi"}"#,
        ]]
        XCTAssertEqual(try ActionParsing.parseToolcallActionsResponse(output: output, formatErrorTemplate: "{{ error }}"), [["command": "echo hi", "_mswea_tool": "bash", "_mswea_tool_call_id": "call1"]])
        let observations = try ActionParsing.formatResponseAPIObservationMessages(
            actions: [["command": "echo hi", "tool_call_id": "call1"]],
            outputs: [["output": "hi", "returncode": 0, "exception_info": ""]],
            observationTemplate: "rc={{output.returncode}} out={{output.output}}"
        )
        XCTAssertEqual(observations[0]["type"]?.string, "function_call_output")
        XCTAssertEqual(observations[0]["call_id"]?.string, "call1")
        XCTAssertEqual(observations[0]["output"]?.string, "rc=0 out=hi")
    }

    func testResponsesAPIFinishReasonMapsMaxTokensToLength() {
        XCTAssertEqual(ActionParsing.finishReasonFromResponsesAPI(["status": "incomplete", "incomplete_details": ["reason": "max_output_tokens"]]), "length")
        XCTAssertEqual(ActionParsing.finishReasonFromResponsesAPI(["status": "completed"]), "completed")
    }

    func testTextObservationsContainExecutionMetadata() throws {
        let messages = try ActionParsing.formatObservationMessages(
            outputs: [["output": "hello", "returncode": 3, "exception_info": "bad", "extra": ["custom": "yes"]]],
            observationTemplate: "{{output.returncode}} {{output.output}} {{output.exception_info}}"
        )
        XCTAssertEqual(messages[0]["content"]?.string, "3 hello bad")
        XCTAssertEqual(jsonPath(messages[0], "extra", "raw_output")?.string, "hello")
        XCTAssertEqual(jsonPath(messages[0], "extra", "custom")?.string, "yes")
    }
}

