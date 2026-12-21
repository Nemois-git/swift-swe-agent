import XCTest
import MiniSWEAgent

final class MiniSWEAgentCoreOnlyTests: XCTestCase {
    func testCoreOnlyCustomModelCanDriveAgentLoop() throws {
        let agent = DefaultAgent(
            model: CustomCoreModel(),
            environment: LocalEnvironment(),
            config: ["system_template": "system", "instance_template": "task {{task}}"]
        )
        let result = try agent.run(task: "demo")
        XCTAssertEqual(result["exit_status"]?.string, "Submitted")
        XCTAssertEqual(result["submission"]?.string, "custom model works\n")
    }
}

private final class CustomCoreModel: Model {
    var modelName: String { "custom-core-model" }

    func query(messages: [JSONDict]) throws -> JSONDict {
        [
            "role": "assistant",
            "content": "finish",
            "extra": ["actions": [["command": "echo COMPLETE_TASK_AND_SUBMIT_FINAL_OUTPUT && echo 'custom model works'"]], "cost": 0.0],
        ]
    }

    func formatMessage(_ fields: JSONDict) -> JSONDict { fields }

    func formatObservationMessages(message: JSONDict, outputs: [JSONDict], templateVars: JSONDict?) throws -> [JSONDict] {
        outputs.map { ["role": "user", "content": $0["output"] ?? ""] }
    }

    func templateVars() -> JSONDict { [:] }
    func serialize() -> JSONDict { [:] }
}
