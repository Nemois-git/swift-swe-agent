import XCTest
@testable import MiniSWEAgent

final class EnvironmentTests: XCTestCase {
    func testLocalEnvironmentExecutesInWorkingDirectoryWithEnvironment() throws {
        let directory = NSTemporaryDirectory() + "mswea-env-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        let environment = LocalEnvironment(config: ["cwd": .string(directory), "env": ["MSWEA_TEST_VALUE": "ok"], "timeout": 5])
        let output = try environment.execute(action: ["command": "printf \"$MSWEA_TEST_VALUE:\" && pwd"])
        XCTAssertEqual(output["returncode"]?.int, 0)
        XCTAssertTrue(output["output"]?.string?.hasPrefix("ok:") == true)
        XCTAssertTrue(output["output"]?.string?.contains(directory) == true)
        XCTAssertEqual(output["exception_info"]?.string, "")
    }

    func testLocalEnvironmentCapturesNonzeroExit() throws {
        let output = try LocalEnvironment().execute(action: ["command": "echo err && exit 7"])
        XCTAssertEqual(output["returncode"]?.int, 7)
        XCTAssertTrue(output["output"]?.string?.contains("err") == true)
        XCTAssertEqual(output["exception_info"]?.string, "")
    }

    func testLocalEnvironmentTimeoutIsCapturedAsExecutionError() throws {
        let output = try LocalEnvironment(config: ["timeout": 1]).execute(action: ["command": "sleep 5"])
        XCTAssertEqual(output["returncode"]?.int, -1)
        XCTAssertTrue(output["exception_info"]?.string?.contains("timed out") == true)
        XCTAssertEqual(jsonPath(output, "extra", "exception_type")?.string, "ProcessExecutionError")
    }

    func testSubmissionRaisesSubmittedInterrupt() {
        XCTAssertThrowsError(try LocalEnvironment().execute(action: ["command": "echo COMPLETE_TASK_AND_SUBMIT_FINAL_OUTPUT && echo final answer"])) { error in
            guard case AgentInterrupt.submitted(let messages) = error else { return XCTFail("wrong error \(error)") }
            XCTAssertEqual(jsonPath(messages[0], "extra", "exit_status")?.string, "Submitted")
            XCTAssertEqual(jsonPath(messages[0], "extra", "submission")?.string, "final answer\n")
        }
    }

    func testEnvironmentSerializationAndTemplateVars() {
        let environment = LocalEnvironment(config: ["cwd": "/tmp", "timeout": 12])
        XCTAssertEqual(jsonPath(environment.serialize(), "info", "config", "environment_type")?.string, "minisweagent.environments.local.LocalEnvironment")
        XCTAssertEqual(environment.templateVars()["timeout"]?.int, 12)
        XCTAssertNotNil(environment.templateVars()["system"])
    }

    func testTimeoutCapturesPartialOutputAndKillsProcessGroup() throws {
        let marker = NSTemporaryDirectory() + "mswea-child-\(UUID().uuidString)"
        let output = try LocalEnvironment(config: ["timeout": 1]).execute(action: ["command": .string("printf before; (sleep 3; touch \(marker)) & wait")])
        XCTAssertEqual(output["returncode"]?.int, -1)
        XCTAssertTrue(output["output"]?.string?.contains("before") == true)
        Thread.sleep(forTimeInterval: 2.2)
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker))
    }

    func testShellFeaturesAndMultilineOutput() throws {
        let output = try LocalEnvironment().execute(action: ["command": "printf 'one\\ntwo\\n' | grep two"])
        XCTAssertEqual(output["returncode"]?.int, 0)
        XCTAssertEqual(output["output"]?.string, "two\n")
    }

    func testDockerEnvironmentIfDockerAndAlpineAreAvailable() throws {
        guard (try? ProcessRunner.run(["docker", "info"], timeout: 10))?.returncode == 0,
              (try? ProcessRunner.run(["docker", "image", "inspect", "alpine:3.20"], timeout: 10))?.returncode == 0 else {
            throw XCTSkip("Docker or alpine:3.20 image is unavailable")
        }
        let environment = try DockerEnvironment(config: ["image": "alpine:3.20", "cwd": "/tmp", "env": ["MSWEA_CONTAINER_TEST": "ok"], "timeout": 10, "interpreter": ["sh", "-c"]])
        defer { environment.cleanup() }
        let output = try environment.execute(action: ["command": "printf \"$MSWEA_CONTAINER_TEST:\" && pwd"])
        XCTAssertEqual(output["returncode"]?.int, 0)
        XCTAssertTrue(output["output"]?.string?.contains("ok:/tmp") == true)
        XCTAssertEqual(environment.templateVars()["image"]?.string, "alpine:3.20")
        XCTAssertEqual(jsonPath(environment.serialize(), "info", "config", "environment_type")?.string, "minisweagent.environments.docker.DockerEnvironment")
    }

    func testBubblewrapEnvironmentIfExecutableExists() throws {
        let checker = try? ProcessRunner.runShell("command -v bwrap", cwd: FileManager.default.currentDirectoryPath, timeout: 2)
        guard checker?.returncode == 0 else { throw XCTSkip("bubblewrap is not installed") }
        let environment = try BubblewrapEnvironment(config: ["timeout": 5])
        let output = try environment.execute(action: ["command": "printf sandboxed"])
        XCTAssertEqual(output["output"]?.string, "sandboxed")
    }
}
