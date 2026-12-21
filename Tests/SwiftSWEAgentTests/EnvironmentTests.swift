// Copyright (c) 2025 Kilian A. Lieret and Carlos E. Jimenez
// Copyright (c) 2026 Jeongcheol Kim
// Licensed under the MIT License (SPDX-License-Identifier: MIT).

import Testing
import Foundation
@testable import SwiftSWEAgent
import SwiftSWEAgentRun
import SwiftSWEAgentEnvironments
import SwiftSWEAgentTools

private func dockerAlpineIsAvailable() -> Bool {
    (try? ProcessRunner.run(["docker", "info"], timeout: 10))?.returncode == 0
        && (try? ProcessRunner.run(["docker", "image", "inspect", "alpine:3.20"], timeout: 10))?.returncode == 0
}

private func bubblewrapIsAvailable() -> Bool {
    (try? ProcessRunner.runShell("command -v bwrap", cwd: FileManager.default.currentDirectoryPath, timeout: 2))?.returncode == 0
}

@Suite(.serialized)
struct EnvironmentTests {
    @Test
    func testLocalEnvironmentExecutesInWorkingDirectoryWithEnvironment() throws {
        let directory = NSTemporaryDirectory() + "mswea-env-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        let environment = LocalEnvironment(config: ["cwd": .string(directory), "env": ["MSWEA_TEST_VALUE": "ok"], "timeout": 5])
        let output = try environment.execute(action: ["command": "printf \"$MSWEA_TEST_VALUE:\" && pwd"])
        #expect(output["returncode"]?.int == 0)
        #expect(output["output"]?.string?.hasPrefix("ok:") == true)
        #expect(output["output"]?.string?.contains(directory) == true)
        #expect(output["exception_info"]?.string == "")
    }

    @Test
    func testProcessFailsInsteadOfRunningInWrongDirectory() throws {
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("mswea-missing-\(UUID().uuidString)").path
        let result = try ProcessRunner.runShell("pwd", cwd: missing, timeout: 2)
        #expect(result.returncode == 126)
        #expect(!result.output.contains(FileManager.default.currentDirectoryPath))
    }

    @Test
    func testLocalEnvironmentCapturesNonzeroExit() throws {
        let output = try LocalEnvironment().execute(action: ["command": "echo err && exit 7"])
        #expect(output["returncode"]?.int == 7)
        #expect(output["output"]?.string?.contains("err") == true)
        #expect(output["exception_info"]?.string == "")
    }

    @Test
    func testLocalEnvironmentTimeoutIsCapturedAsExecutionError() throws {
        let output = try LocalEnvironment(config: ["timeout": 1]).execute(action: ["command": "sleep 5"])
        #expect(output["returncode"]?.int == -1)
        #expect(output["exception_info"]?.string?.contains("timed out") == true)
        #expect(jsonPath(output, "extra", "exception_type")?.string == "ProcessExecutionError")
    }

    @Test
    func testSubmissionRaisesSubmittedInterrupt() {
        let error = #expect(throws: AgentInterrupt.self) {
            try BashTool(environment: LocalEnvironment()).execute(action: ["command": "echo COMPLETE_TASK_AND_SUBMIT_FINAL_OUTPUT && echo final answer"])
        }
        guard case .submitted(let messages)? = error else {
            Issue.record("wrong error")
            return
        }
        #expect(jsonPath(messages[0], "extra", "exit_status")?.string == "Submitted")
        #expect(jsonPath(messages[0], "extra", "submission")?.string == "final answer\n")
    }

    @Test
    func testEnvironmentSerializationAndTemplateVars() {
        let environment = LocalEnvironment(config: ["cwd": "/tmp", "timeout": 12])
        #expect(jsonPath(environment.serialize(), "info", "config", "environment_type")?.string == "swiftsweagent.environments.local.LocalEnvironment")
        #expect(environment.templateVars()["timeout"]?.int == 12)
        #expect(environment.templateVars()["system"] != nil)
    }

    @Test
    func testTimeoutCapturesPartialOutputAndKillsProcessGroup() throws {
        let marker = NSTemporaryDirectory() + "mswea-child-\(UUID().uuidString)"
        let output = try LocalEnvironment(config: ["timeout": 1]).execute(action: ["command": .string("printf before; (sleep 3; touch \(marker)) & wait")])
        #expect(output["returncode"]?.int == -1)
        #expect(output["output"]?.string?.contains("before") == true)
        Thread.sleep(forTimeInterval: 2.2)
        #expect(!FileManager.default.fileExists(atPath: marker))
    }

    @Test
    func testShellFeaturesAndMultilineOutput() throws {
        let output = try LocalEnvironment().execute(action: ["command": "printf 'one\\ntwo\\n' | grep two"])
        #expect(output["returncode"]?.int == 0)
        #expect(output["output"]?.string == "two\n")
    }

    @Test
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
        #expect(environment.containerID == "container123")
    }

    @Test
    func testDockerStartupTimeoutRemovesTemporaryErrorFile() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("mswea-slow-docker-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let executable = directory.appendingPathComponent("docker")
        try "#!/bin/sh\nsleep 5\n".write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        let temporary = FileManager.default.temporaryDirectory.path
        let before = try FileManager.default.contentsOfDirectory(atPath: temporary).filter { $0.hasPrefix("swiftsweagent-docker-error-") }
        #expect(throws: (any Error).self) { try DockerEnvironment(config: ["image": "unused", "executable": .string(executable.path), "pull_timeout": 1]) }
        let after = try FileManager.default.contentsOfDirectory(atPath: temporary).filter { $0.hasPrefix("swiftsweagent-docker-error-") }
        #expect(after == before)
    }

    @Test(.enabled(if: dockerAlpineIsAvailable(), "Docker or alpine:3.20 image is unavailable"))
    func testDockerEnvironmentIfDockerAndAlpineAreAvailable() throws {
        let environment = try DockerEnvironment(config: ["image": "alpine:3.20", "cwd": "/tmp", "env": ["MSWEA_CONTAINER_TEST": "ok"], "timeout": 10, "interpreter": ["sh", "-c"]])
        defer { environment.cleanup() }
        let output = try environment.execute(action: ["command": "printf \"$MSWEA_CONTAINER_TEST:\" && pwd"])
        #expect(output["returncode"]?.int == 0)
        #expect(output["output"]?.string?.contains("ok:/tmp") == true)
        #expect(environment.templateVars()["image"]?.string == "alpine:3.20")
        #expect(jsonPath(environment.serialize(), "info", "config", "environment_type")?.string == "swiftsweagent.environments.docker.DockerEnvironment")
    }

    @Test(.enabled(if: bubblewrapIsAvailable(), "bubblewrap is not installed"))
    func testBubblewrapEnvironmentIfExecutableExists() throws {
        let environment = try BubblewrapEnvironment(config: ["timeout": 5])
        let output = try environment.execute(action: ["command": "printf sandboxed"])
        #expect(output["output"]?.string == "sandboxed")
    }
}
