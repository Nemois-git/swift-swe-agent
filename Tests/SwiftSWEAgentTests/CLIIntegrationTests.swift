// Copyright (c) 2025 Kilian A. Lieret and Carlos E. Jimenez
// Copyright (c) 2026 Jeongcheol Kim
// Licensed under the MIT License (SPDX-License-Identifier: MIT).

import Testing
import Foundation
@testable import SwiftSWEAgent
import SwiftSWEAgentRun
import SwiftSWEAgentEnvironments
import SwiftSWEAgentTools

private let cliPackageRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .path

private func cliExecutableExists(_ name: String) -> Bool {
    FileManager.default.isExecutableFile(atPath: cliPackageRoot + "/.build/debug/" + name)
}

@Suite(.serialized)
struct CLIIntegrationTests {
    private func executable(_ name: String) -> String {
        cliPackageRoot + "/.build/debug/" + name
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

    @Test(.enabled(if: cliExecutableExists("mini") && cliExecutableExists("mini-extra"), "mini executables are not built"))
    func testMiniRunsDeterministicAgentAndInspectorReadsTrajectory() throws {
        let mini = executable("mini")
        let miniExtra = executable("mini-extra")
        let trajectory = NSTemporaryDirectory() + "mswea-cli-\(UUID().uuidString).traj.json"
        let config = try writeDeterministicConfig(outputPath: trajectory)
        var environment = ProcessInfo.processInfo.environment
        environment["MSWEA_CONFIGURED"] = "true"

        let run = try ProcessRunner.run([mini, "-c", config, "-t", "demo", "-y", "-m", "deterministic", "-o", trajectory], environment: environment, timeout: 15)
        #expect(run.returncode == 0, Comment(rawValue: run.output))
        #expect(run.output.contains("Saved trajectory"))

        let inspect = try ProcessRunner.run([miniExtra, "inspect", trajectory], environment: environment, timeout: 10)
        #expect(inspect.returncode == 0, Comment(rawValue: inspect.output))
        #expect(inspect.output.contains("exit_status: Submitted"))
        #expect(inspect.output.contains("steps: 2"))
        #expect(inspect.output.contains("cost: $0.2000"))
    }

    @Test(.enabled(if: cliExecutableExists("mini-extra"), "mini-extra executable is not built"))
    func testConfigSetAndUnsetUseIsolatedGlobalConfigDirectory() throws {
        let miniExtra = executable("mini-extra")
        let directory = NSTemporaryDirectory() + "mswea-config-\(UUID().uuidString)"
        var environment = ProcessInfo.processInfo.environment
        environment["MSWEA_GLOBAL_CONFIG_DIR"] = directory

        let set = try ProcessRunner.run([miniExtra, "config", "set", "MSWEA_CLI_TEST", "value"], environment: environment, timeout: 10)
        #expect(set.returncode == 0, Comment(rawValue: set.output))
        #expect(GlobalConfiguration.loadDotEnv(path: directory + "/.env")["MSWEA_CLI_TEST"] == "value")

        let unset = try ProcessRunner.run([miniExtra, "config", "unset", "MSWEA_CLI_TEST"], environment: environment, timeout: 10)
        #expect(unset.returncode == 0, Comment(rawValue: unset.output))
        #expect(GlobalConfiguration.loadDotEnv(path: directory + "/.env")["MSWEA_CLI_TEST"] == nil)
    }

    @Test(.enabled(if: cliExecutableExists("mini"), "mini executable is not built"))
    func testCLIRejectsUnknownOptions() throws {
        let mini = executable("mini")
        let result = try ProcessRunner.run([mini, "--definitely-unknown"], timeout: 10)
        #expect(result.returncode != 0)
        #expect(result.output.contains("Unknown option"))
    }
}
