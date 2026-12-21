// Copyright (c) 2025 Kilian A. Lieret and Carlos E. Jimenez
// Copyright (c) 2026 Jeongcheol Kim
// Licensed under the MIT License (SPDX-License-Identifier: MIT).

import Testing
import SwiftSWEAgent

@Suite(.serialized)
struct SwiftSWEAgentCoreOnlyTests {
    @Test
    func testCoreOnlyCustomModelAndToolCanDriveAgentLoopWithoutEnvironment() throws {
        let model = CustomCoreModel()
        let agent = DefaultAgent(
            model: model,
            tools: [FinishTool()],
            config: ["system_template": "system", "instance_template": "task {{task}}"]
        )
        let result = try agent.run(task: "demo")
        #expect(result["exit_status"]?.string == "Submitted")
        #expect(result["submission"]?.string == "custom tool works")
        #expect(jsonPath(agent.serialize(), "info", "config", "environment_type") == nil)
        #expect(model.queriedToolNames == [["finish"]])
    }
}

private final class FinishTool: Tool {
    let name = "finish"

    func execute(action: JSONDict) throws -> JSONDict {
        let submission = action["message"]?.string ?? ""
        throw AgentInterrupt.submitted([interruptMessage(content: submission, status: "Submitted", submission: submission)])
    }
}

private final class CustomCoreModel: Model {
    var queriedToolNames: [[String]] = []
    var modelName: String { "custom-core-model" }

    func query(messages: [JSONDict], tools: [Tool]) throws -> JSONDict {
        queriedToolNames.append(tools.map(\.name))
        return [
            "role": "assistant",
            "content": "finish",
            "extra": ["actions": [["tool": "finish", "message": "custom tool works"]], "cost": 0.0],
        ]
    }

    func formatMessage(_ fields: JSONDict) -> JSONDict { fields }

    func formatObservationMessages(message: JSONDict, outputs: [JSONDict], templateVars: JSONDict?) throws -> [JSONDict] {
        outputs.map { ["role": "user", "content": $0["output"] ?? ""] }
    }

    func templateVars() -> JSONDict { [:] }
    func serialize() -> JSONDict { [:] }
}
