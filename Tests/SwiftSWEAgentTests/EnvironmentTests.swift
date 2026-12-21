// Copyright (c) 2025 Kilian A. Lieret and Carlos E. Jimenez
// Copyright (c) 2026 Jeongcheol Kim
// Licensed under the MIT License (SPDX-License-Identifier: MIT).

import XCTest
@testable import SwiftSWEAgent
import SwiftSWEAgentRun
import SwiftSWEAgentEnvironments
import SwiftSWEAgentTools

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

    func testProcessFailsInsteadOfRunningInWrongDirectory() throws {
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("mswea-missing-\(UUID().uuidString)").path
        let result = try ProcessRunner.runShell("pwd", cwd: missing, timeout: 2)
        XCTAssertEqual(result.returncode, 126)
        XCTAssertFalse(result.output.contains(FileManager.default.currentDirectoryPath))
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
        XCTAssertThrowsError(try BashTool(environment: LocalEnvironment()).execute(action: ["command": "echo COMPLETE_TASK_AND_SUBMIT_FINAL_OUTPUT && echo final answer"])) { error in
            guard case AgentInterrupt.submitted(let messages) = error else { return XCTFail("wrong error \(error)") }
            XCTAssertEqual(jsonPath(messages[0], "extra", "exit_status")?.string, "Submitted")
            XCTAssertEqual(jsonPath(messages[0], "extra", "submission")?.string, "final answer\n")
        }
    }

    func testEnvironmentSerializationAndTemplateVars() {
        let environment = LocalEnvironment(config: ["cwd": "/tmp", "timeout": 12])
        XCTAssertEqual(jsonPath(environment.serialize(), "info", "config", "environment_type")?.string, "swiftsweagent.environments.local.LocalEnvironment")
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

    func testDockerContainerIDExcludesImagePullNoise() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("mswea-fake-docker-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let executable = directory.appendingPathComponent("docker")
        try """
        #!/bin/sh
        if [ "$1" = "run" ]; then
          echo pull noise >&2
          echo container123
          exit 0
        fi
        exit 0
        """.write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        let environment = try DockerEnvironment(config: ["image": "unused", "executable": .string(executable.path)])
        defer { environment.cleanup() }
        XCTAssertEqual(environment.containerID, "container123")
    }

    func testDockerStartupTimeoutRemovesTemporaryErrorFile() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("mswea-slow-docker-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let executable = directory.appendingPathComponent("docker")
        try "#!/bin/sh\nsleep 5\n".write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        let temporary = FileManager.default.temporaryDirectory.path
        let before = try FileManager.default.contentsOfDirectory(atPath: temporary).filter { $0.hasPrefix("swiftsweagent-docker-error-") }
        XCTAssertThrowsError(try DockerEnvironment(config: ["image": "unused", "executable": .string(executable.path), "pull_timeout": 1]))
        let after = try FileManager.default.contentsOfDirectory(atPath: temporary).filter { $0.hasPrefix("swiftsweagent-docker-error-") }
        XCTAssertEqual(after, before)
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
        XCTAssertEqual(jsonPath(environment.serialize(), "info", "config", "environment_type")?.string, "swiftsweagent.environments.docker.DockerEnvironment")
    }

    func testBubblewrapEnvironmentIfExecutableExists() throws {
        let checker = try? ProcessRunner.runShell("command -v bwrap", cwd: FileManager.default.currentDirectoryPath, timeout: 2)
        guard checker?.returncode == 0 else { throw XCTSkip("bubblewrap is not installed") }
        let environment = try BubblewrapEnvironment(config: ["timeout": 5])
        let output = try environment.execute(action: ["command": "printf sandboxed"])
        XCTAssertEqual(output["output"]?.string, "sandboxed")
    }
}
