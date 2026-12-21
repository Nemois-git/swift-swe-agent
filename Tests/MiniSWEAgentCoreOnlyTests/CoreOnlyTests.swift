import XCTest
import MiniSWEAgent

final class MiniSWEAgentCoreOnlyTests: XCTestCase {
    func testCoreOnlyCustomModelAndToolCanDriveAgentLoopWithoutEnvironment() throws {
        let agent = DefaultAgent(
            model: CustomCoreModel(),
            tools: [FinishTool()],
            config: ["system_template": "system", "instance_template": "task {{task}}"]
        )
        let result = try agent.run(task: "demo")
        XCTAssertEqual(result["exit_status"]?.string, "Submitted")
        XCTAssertEqual(result["submission"]?.string, "custom tool works")
        XCTAssertNil(jsonPath(agent.serialize(), "info", "config", "environment_type"))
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
    var modelName: String { "custom-core-model" }

    func query(messages: [JSONDict], tools: [Tool]) throws -> JSONDict {
        [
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
