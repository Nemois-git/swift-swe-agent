// Copyright (c) 2025 Kilian A. Lieret and Carlos E. Jimenez
// Copyright (c) 2026 Jeongcheol Kim
// Licensed under the MIT License (SPDX-License-Identifier: MIT).

import XCTest
@testable import SwiftSWEAgent
import SwiftSWEAgentRun
import SwiftSWEAgentEnvironments
import SwiftSWEAgentTools

final class CLIIntegrationTests: XCTestCase {
    private var packageRoot: String {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .path
    }

    private func executable(_ name: String) throws -> String {
        let path = packageRoot + "/.build/debug/" + name
        guard FileManager.default.isExecutableFile(atPath: path) else { throw XCTSkip("\(name) executable is not built") }
        return path
    }

    private func writeDeterministicConfig(outputPath: String) throws -> String {
        let path = NSTemporaryDirectory() + "mswea-cli-\(UUID().uuidString).yaml"
        let yaml = """
        agent:
          system_template: system
          instance_template: task {{task}}
          mode: yolo
          confirm_exit: false
          output_path: \(outputPath)
        environment:
          timeout: 5
        model:
          model_class: deterministic
          outputs:
            - role: assistant
              content: run hello
              extra:
                actions:
                  - command: printf hello
                cost: 0.1
            - role: assistant
              content: finish
              extra:
                actions:
                  - command: echo COMPLETE_TASK_AND_SUBMIT_FINAL_OUTPUT && echo done
                cost: 0.1
        """
        try yaml.write(toFile: path, atomically: true, encoding: .utf8)
        return path
    }

    func testMiniRunsDeterministicAgentAndInspectorReadsTrajectory() throws {
        let mini = try executable("mini")
        let miniExtra = try executable("mini-extra")
        let trajectory = NSTemporaryDirectory() + "mswea-cli-\(UUID().uuidString).traj.json"
        let config = try writeDeterministicConfig(outputPath: trajectory)
        var environment = ProcessInfo.processInfo.environment
        environment["MSWEA_CONFIGURED"] = "true"

        let run = try ProcessRunner.run([mini, "-c", config, "-t", "demo", "-y", "-m", "deterministic", "-o", trajectory], environment: environment, timeout: 15)
        XCTAssertEqual(run.returncode, 0, run.output)
        XCTAssertTrue(run.output.contains("Saved trajectory"))

        let inspect = try ProcessRunner.run([miniExtra, "inspect", trajectory], environment: environment, timeout: 10)
        XCTAssertEqual(inspect.returncode, 0, inspect.output)
        XCTAssertTrue(inspect.output.contains("exit_status: Submitted"))
        XCTAssertTrue(inspect.output.contains("steps: 2"))
        XCTAssertTrue(inspect.output.contains("cost: $0.2000"))
    }

    func testConfigSetAndUnsetUseIsolatedGlobalConfigDirectory() throws {
        let miniExtra = try executable("mini-extra")
        let directory = NSTemporaryDirectory() + "mswea-config-\(UUID().uuidString)"
        var environment = ProcessInfo.processInfo.environment
        environment["MSWEA_GLOBAL_CONFIG_DIR"] = directory

        let set = try ProcessRunner.run([miniExtra, "config", "set", "MSWEA_CLI_TEST", "value"], environment: environment, timeout: 10)
        XCTAssertEqual(set.returncode, 0, set.output)
        XCTAssertEqual(GlobalConfiguration.loadDotEnv(path: directory + "/.env")["MSWEA_CLI_TEST"], "value")

        let unset = try ProcessRunner.run([miniExtra, "config", "unset", "MSWEA_CLI_TEST"], environment: environment, timeout: 10)
        XCTAssertEqual(unset.returncode, 0, unset.output)
        XCTAssertNil(GlobalConfiguration.loadDotEnv(path: directory + "/.env")["MSWEA_CLI_TEST"])
    }

    func testCLIRejectsUnknownOptions() throws {
        let mini = try executable("mini")
        let result = try ProcessRunner.run([mini, "--definitely-unknown"], timeout: 10)
        XCTAssertNotEqual(result.returncode, 0)
        XCTAssertTrue(result.output.contains("Unknown option"))
    }
}
