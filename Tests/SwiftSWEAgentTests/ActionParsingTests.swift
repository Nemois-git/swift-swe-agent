// Copyright (c) 2025 Kilian A. Lieret and Carlos E. Jimenez
// Copyright (c) 2026 Jeongcheol Kim
// Licensed under the MIT License (SPDX-License-Identifier: MIT).

import Testing
@testable import SwiftSWEAgent
import SwiftSWEAgentRun
import SwiftSWEAgentEnvironments
import SwiftSWEAgentTools

@Suite(.serialized)
struct ActionParsingTests {
    @Test
    func testParseRegexActionExtractsExactlyOneCommand() throws {
        let content = "thoughts\n```mswea_bash_command\necho hello && ls\n```\nmore"
        #expect(try ActionParsing.parseRegexActions(content: content, actionRegex: "```mswea_bash_command\\s*\\n(.*?)\\n```", formatErrorTemplate: "{{ error }}") == [["command": "echo hello && ls"]])
    }

    @Test
    func testParseRegexActionRaisesFormatErrorWithResponseAndCount() {
        let error = #expect(throws: AgentInterrupt.self) {
            try ActionParsing.parseRegexActions(content: "nothing", actionRegex: "```mswea_bash_command\\s*\\n(.*?)\\n```", formatErrorTemplate: "found {{actions|length}}: {{error}}")
        }
        guard case .formatError(let messages)? = error else {
            Issue.record("wrong error")
            return
        }
        #expect(messages.count == 1)
        #expect(messages[0]["role"]?.string == "user")
        #expect(messages[0]["content"]?.string?.contains("found 0") == true)
        #expect(jsonPath(messages[0], "extra", "n_actions")?.int == 0)
        #expect(jsonPath(messages[0], "extra", "model_response")?.string == "nothing")
    }

    @Test
    func testParseToolcallActionsParsesMultipleCommands() throws {
        let toolCalls: [JSONDict] = [
            ["id": "call1", "function": ["name": "bash", "arguments": #"{"command":"echo one"}"#]],
            ["id": "call2", "function": ["name": "bash", "arguments": #"{"command":"echo two"}"#]],
        ]
        #expect(try ActionParsing.parseToolcallActions(toolCalls: toolCalls, formatErrorTemplate: "{{ error }}") == [
            ["command": "echo one", "_mswea_tool": "bash", "_mswea_tool_call_id": "call1"],
            ["command": "echo two", "_mswea_tool": "bash", "_mswea_tool_call_id": "call2"],
        ])
    }

    @Test
    func testBashToolcallArgumentsCannotOverrideToolRouting() throws {
        let parsed = try ActionParsing.parseToolcallActions(
            toolCalls: [["id": "call1", "function": ["name": "bash", "arguments": #"{"command":"echo hi","name":"not-a-tool","tool":"not-a-tool"}"#]]],
            formatErrorTemplate: "{{ error }}"
        )
        #expect(parsed[0]["_mswea_tool"]?.string == "bash")
        #expect(parsed[0]["tool"]?.string == "not-a-tool")
        #expect(parsed[0]["name"]?.string == "not-a-tool")
        #expect(parsed[0]["command"]?.string == "echo hi")
        let agent = DefaultAgent(model: EmptyModel(), tools: [])
        #expect(agent.toolName(for: parsed[0]) == "bash")
    }

    @Test
    func testParseToolcallRejectsMissingUnknownAndMalformedCalls() {
        let cases: [[JSONDict]] = [
            [],
            [["id": "x", "function": ["name": "python", "arguments": #"{"command":"echo x"}"#]]],
            [["id": "x", "function": ["name": "bash", "arguments": "not json"]]],
            [["id": "x", "function": ["name": "bash", "arguments": #"{"cmd":"echo x"}"#]]],
        ]
        for toolCalls in cases {
            let error = #expect(throws: AgentInterrupt.self) {
                try ActionParsing.parseToolcallActions(toolCalls: toolCalls, formatErrorTemplate: "{{ error }}")
            }
            guard case .formatError? = error else {
                Issue.record("wrong error")
                continue
            }
        }
    }

    @Test
    func testParseToolcallActionsSupportsCustomToolSchemas() throws {
        let tool = EchoTool()
        let parsed = try ActionParsing.parseToolcallActions(
            toolCalls: [["id": "call1", "function": ["name": "echo", "arguments": #"{"text":"hello"}"#]]],
            formatErrorTemplate: "{{ error }}",
            tools: [tool]
        )
        #expect(parsed == [["text": "hello", "_mswea_tool": "echo", "_mswea_tool_call_id": "call1"]])
        let error = #expect(throws: AgentInterrupt.self) {
            try ActionParsing.parseToolcallActions(
                toolCalls: [["id": "call1", "function": ["name": "echo", "arguments": #"{"wrong":"hello"}"#]]],
                formatErrorTemplate: "{{ error }}",
                tools: [tool]
            )
        }
        guard case .formatError? = error else {
            Issue.record("wrong error")
            return
        }
    }

    @Test
    func testToolcallObservationPadsMissingOutputsAndUsesToolRole() throws {
        let messages = try ActionParsing.formatToolcallObservationMessages(
            actions: [["command": "echo x", "tool_call_id": "id1"], ["command": "echo y", "tool_call_id": "id2"]],
            outputs: [["output": "x", "returncode": 0, "exception_info": ""]],
            observationTemplate: "<returncode>{{output.returncode}}</returncode><output>{{output.output}}</output>"
        )
        #expect(messages.count == 2)
        #expect(messages[0]["role"]?.string == "tool")
        #expect(messages[0]["tool_call_id"]?.string == "id1")
        #expect(jsonPath(messages[1], "extra", "exception_info")?.string == "action was not executed")
        #expect(jsonPath(messages[1], "extra", "returncode")?.int == -1)
    }

    @Test
    func testResponseAPIActionParsingAndFormatting() throws {
        let output: [JSONDict] = [[
            "type": "function_call", "call_id": "call1", "name": "bash", "arguments": #"{"command":"echo hi"}"#,
        ]]
        #expect(try ActionParsing.parseToolcallActionsResponse(output: output, formatErrorTemplate: "{{ error }}") == [["command": "echo hi", "_mswea_tool": "bash", "_mswea_tool_call_id": "call1"]])
        let observations = try ActionParsing.formatResponseAPIObservationMessages(
            actions: [["command": "echo hi", "tool_call_id": "call1"]],
            outputs: [["output": "hi", "returncode": 0, "exception_info": ""]],
            observationTemplate: "rc={{output.returncode}} out={{output.output}}"
        )
        #expect(observations[0]["type"]?.string == "function_call_output")
        #expect(observations[0]["call_id"]?.string == "call1")
        #expect(observations[0]["output"]?.string == "rc=0 out=hi")
    }

    @Test
    func testResponsesAPIFinishReasonMapsMaxTokensToLength() {
        #expect(ActionParsing.finishReasonFromResponsesAPI(["status": "incomplete", "incomplete_details": ["reason": "max_output_tokens"]]) == "length")
        #expect(ActionParsing.finishReasonFromResponsesAPI(["status": "completed"]) == "completed")
    }

    @Test
    func testTextObservationsContainExecutionMetadata() throws {
        let messages = try ActionParsing.formatObservationMessages(
            outputs: [["output": "hello", "returncode": 3, "exception_info": "bad", "extra": ["custom": "yes"]]],
            observationTemplate: "{{output.returncode}} {{output.output}} {{output.exception_info}}"
        )
        #expect(messages[0]["content"]?.string == "3 hello bad")
        #expect(jsonPath(messages[0], "extra", "raw_output")?.string == "hello")
        #expect(jsonPath(messages[0], "extra", "custom")?.string == "yes")
    }
}

