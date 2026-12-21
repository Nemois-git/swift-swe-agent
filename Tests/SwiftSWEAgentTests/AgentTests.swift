// Copyright (c) 2025 Kilian A. Lieret and Carlos E. Jimenez
// Copyright (c) 2026 Jeongcheol Kim
// Licensed under the MIT License (SPDX-License-Identifier: MIT).

import Testing
import Foundation
@testable import SwiftSWEAgent
@testable import SwiftSWEAgentProviders
import SwiftSWEAgentTools
import SwiftSWEAgentEnvironments
import SwiftSWEAgentRun

@Suite(.serialized)
struct AgentTests {
    private func deterministicOutputs() -> [JSONDict] {
        [
            makeOutput(content: "run first", actions: [["command": "printf hello"]], cost: 0.1),
            makeOutput(content: "finish", actions: [["command": "echo COMPLETE_TASK_AND_SUBMIT_FINAL_OUTPUT && echo done"]], cost: 0.2),
        ]
    }

    private func agentConfig(outputPath: String? = nil, extra: JSONDict = [:]) -> JSONDict {
        var config: JSONDict = [
            "system_template": "system",
            "instance_template": "task {{task}}",
            "step_limit": 0,
            "cost_limit": 0,
        ]
        if let outputPath { config["output_path"] = .string(outputPath) }
        return recursiveMerge(config, extra)
    }

    @Test
    func testDeterministicAgentRunsToSubmissionAndSavesTrajectory() throws {
        let trajectoryPath = NSTemporaryDirectory() + "mswea-traj-\(UUID().uuidString).json"
        let model = DeterministicModel(config: ["outputs": .array(deterministicOutputs().map(JSONValue.object))])
        let agent = DefaultAgent(model: model, tools: [BashTool(environment: LocalEnvironment())], config: agentConfig(outputPath: trajectoryPath))
        let result = try agent.run(task: "demo")
        #expect(result["exit_status"]?.string == "Submitted")
        #expect(result["submission"]?.string == "done\n")
        #expect(agent.callCount == 2)
        #expect(abs(agent.cost - 0.3) <= 0.0001)
        #expect(agent.messages.map { $0["role"]?.string } == ["system", "user", "assistant", "user", "assistant", "exit"])
        #expect(agent.messages[1]["content"]?.string == "task demo")

        let saved = try TrajectoryInspector.load(trajectoryPath)
        #expect(jsonPath(saved, "info", "exit_status")?.string == "Submitted")
        #expect(jsonPath(saved, "info", "submission")?.string == "done\n")
        #expect(jsonPath(saved, "info", "model_stats", "api_calls")?.int == 2)
        #expect(jsonPath(saved, "info", "config", "agent_type")?.string == "swiftsweagent.agents.default.DefaultAgent")
        #expect(saved["trajectory_format"]?.string == "mini-swe-agent-1.1")
    }

    @Test
    func testStepLimitProducesLimitsExceededExit() throws {
        let model = DeterministicModel(config: ["outputs": .array(deterministicOutputs().map(JSONValue.object))])
        let agent = DefaultAgent(model: model, tools: [BashTool(environment: LocalEnvironment())], config: agentConfig(extra: ["step_limit": 1]))
        let result = try agent.run(task: "demo")
        #expect(result["exit_status"]?.string == "LimitsExceeded")
        #expect(agent.callCount == 1)
        #expect(agent.messages.last?["role"]?.string == "exit")
    }

    @Test
    func testCostLimitProducesLimitsExceededBeforeSecondCall() throws {
        let model = DeterministicModel(config: ["outputs": .array(deterministicOutputs().map(JSONValue.object))])
        let agent = DefaultAgent(model: model, tools: [BashTool(environment: LocalEnvironment())], config: agentConfig(extra: ["cost_limit": 0.1]))
        let result = try agent.run(task: "demo")
        #expect(result["exit_status"]?.string == "LimitsExceeded")
        #expect(abs(agent.cost - 0.1) <= 0.0001)
    }

    @Test
    func testFormatErrorIsAddedAsUserMessageAndThenRecovers() throws {
        let failing = FormatOnceModel(outputs: deterministicOutputs())
        let agent = DefaultAgent(model: failing, tools: [BashTool(environment: LocalEnvironment())], config: agentConfig())
        let result = try agent.run(task: "demo")
        #expect(result["exit_status"]?.string == "Submitted")
        #expect(agent.messages.contains { jsonPath($0, "extra", "interrupt_type")?.string == "FormatError" })
    }

    @Test
    func testRepeatedFormatErrorsTerminateAgent() throws {
        let failing = AlwaysFormatErrorModel()
        let agent = DefaultAgent(model: failing, tools: [BashTool(environment: LocalEnvironment())], config: agentConfig(extra: ["max_consecutive_format_errors": 2]))
        let result = try agent.run(task: "demo")
        #expect(result["exit_status"]?.string == "RepeatedFormatError")
        #expect(agent.callCount == 2)
    }

    @Test
    func testWallClockLimitProducesTimeExceeded() throws {
        let model = DeterministicModel(config: ["outputs": .array([
            makeOutput(content: "sleep", actions: [["command": "/sleep 1.1"]]),
            makeOutput(content: "unreached", actions: [["command": "echo no"]]),
        ].map(JSONValue.object))])
        let agent = DefaultAgent(model: model, tools: [BashTool(environment: LocalEnvironment())], config: agentConfig(extra: ["wall_time_limit_seconds": 1]))
        let result = try agent.run(task: "demo")
        #expect(result["exit_status"]?.string == "TimeExceeded")
    }

    @Test
    func testFormatErrorCounterResetsAfterSuccessfulStep() throws {
        let model = RecoveringFormatErrorModel(outputs: deterministicOutputs())
        let agent = DefaultAgent(model: model, tools: [BashTool(environment: LocalEnvironment())], config: agentConfig(extra: ["max_consecutive_format_errors": 2]))
        let result = try agent.run(task: "demo")
        #expect(result["exit_status"]?.string == "Submitted")
        #expect(agent.callCount == 4)
    }

    @Test
    func testFormatErrorCostContributesToCostLimit() throws {
        let model = AlwaysFormatErrorModel()
        let agent = DefaultAgent(model: model, tools: [BashTool(environment: LocalEnvironment())], config: agentConfig(extra: ["cost_limit": 0.01, "max_consecutive_format_errors": 0]))
        let result = try agent.run(task: "demo")
        #expect(result["exit_status"]?.string == "LimitsExceeded")
        #expect(abs(agent.cost - 0.01) <= 0.0001)
    }

    @Test
    func testInteractiveYoloModeExecutesWithoutConfirmation() throws {
        let model = DeterministicModel(config: ["outputs": .array(deterministicOutputs().map(JSONValue.object))])
        let agent = InteractiveAgent(model: model, tools: [BashTool(environment: LocalEnvironment())], config: agentConfig(extra: ["mode": "yolo", "confirm_exit": false]))
        let result = try agent.run(task: "demo")
        #expect(result["exit_status"]?.string == "Submitted")
    }

    @Test
    func testInteractiveWhitelistedActionsSkipConfirmation() throws {
        let model = DeterministicModel(config: ["outputs": .array(deterministicOutputs().map(JSONValue.object))])
        let agent = InteractiveAgent(model: model, tools: [BashTool(environment: LocalEnvironment())], config: agentConfig(extra: ["mode": "confirm", "whitelist_actions": [".*"], "confirm_exit": false]))
        let result = try agent.run(task: "demo")
        #expect(result["exit_status"]?.string == "Submitted")
    }

    @Test
    func testConfirmationWhitelistMatchesOnlyAtCommandStart() {
        let model = DeterministicModel(config: ["outputs": .array([])])
        let agent = InteractiveAgent(model: model, tools: [BashTool(environment: LocalEnvironment())], config: agentConfig(extra: ["mode": "confirm", "whitelist_actions": ["echo"], "confirm_exit": false]))
        #expect(!agent.shouldAskConfirmation("echo hello"))
        #expect(agent.shouldAskConfirmation("printf echo"))
    }

    @Test
    func testAgentAndEnvironmentFactoriesResolveMappedTypes() throws {
        let model = try ModelFactory.model(config: ["model_class": "deterministic", "model_name": "deterministic", "outputs": .array([])])
        #expect(model is DeterministicModel)
        let environment = try EnvironmentFactory.environment(config: ["environment_class": "local"])
        #expect(environment is LocalEnvironment)
        let agent = try AgentFactory.agent(model: model, tools: [BashTool(environment: environment)], config: ["agent_class": "default"], defaultType: "interactive")
        #expect(type(of: agent) == DefaultAgent.self)
    }
}

private final class FormatOnceModel: Model {
    var outputs: [JSONDict]
    var calls = 0
    var modelName: String { "format-once" }
    init(outputs: [JSONDict]) { self.outputs = outputs }
    func query(messages: [JSONDict], tools: [Tool]) throws -> JSONDict {
        calls += 1
        if calls == 1 {
            throw AgentInterrupt.formatError([["role": "user", "content": "format", "extra": ["interrupt_type": "FormatError", "cost": 0.01]]])
        }
        return outputs.removeFirst()
    }
    func formatMessage(_ fields: JSONDict) -> JSONDict { fields }
    func formatObservationMessages(message: JSONDict, outputs: [JSONDict], templateVars: JSONDict?) throws -> [JSONDict] {
        try ActionParsing.formatObservationMessages(outputs: outputs, observationTemplate: "{{output.output}}", templateVars: templateVars ?? [:])
    }
    func templateVars() -> JSONDict { [:] }
    func serialize() -> JSONDict { [:] }
}

private final class RecoveringFormatErrorModel: Model {
    var outputs: [JSONDict]
    var calls = 0
    var modelName: String { "recovering-format-error" }
    init(outputs: [JSONDict]) { self.outputs = outputs }
    func query(messages: [JSONDict], tools: [Tool]) throws -> JSONDict {
        calls += 1
        if calls == 1 || calls == 3 {
            throw AgentInterrupt.formatError([["role": "user", "content": "format", "extra": ["interrupt_type": "FormatError", "cost": 0.01]]])
        }
        if calls == 2 {
            return makeOutput(content: "progress", actions: [["command": "true"]], cost: 0.01)
        }
        return outputs.removeLast()
    }
    func formatMessage(_ fields: JSONDict) -> JSONDict { fields }
    func formatObservationMessages(message: JSONDict, outputs: [JSONDict], templateVars: JSONDict?) throws -> [JSONDict] {
        try ActionParsing.formatObservationMessages(outputs: outputs, observationTemplate: "{{output.output}}", templateVars: templateVars ?? [:])
    }
    func templateVars() -> JSONDict { [:] }
    func serialize() -> JSONDict { [:] }
}

private final class AlwaysFormatErrorModel: Model {
    var calls = 0
    var modelName: String { "always-format-error" }
    func query(messages: [JSONDict], tools: [Tool]) throws -> JSONDict {
        calls += 1
        throw AgentInterrupt.formatError([["role": "user", "content": "format", "extra": ["interrupt_type": "FormatError", "cost": 0.01]]])
    }
    func formatMessage(_ fields: JSONDict) -> JSONDict { fields }
    func formatObservationMessages(message: JSONDict, outputs: [JSONDict], templateVars: JSONDict?) throws -> [JSONDict] { [] }
    func templateVars() -> JSONDict { [:] }
    func serialize() -> JSONDict { [:] }
}
