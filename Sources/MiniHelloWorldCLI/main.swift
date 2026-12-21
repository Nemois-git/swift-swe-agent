// Copyright (c) 2025 Kilian A. Lieret and Carlos E. Jimenez
// Copyright (c) 2026 Jeongcheol Kim
// Licensed under the MIT License (SPDX-License-Identifier: MIT).

import Foundation
import SwiftSWEAgent
import SwiftSWEAgentProviders
import SwiftSWEAgentTools
import SwiftSWEAgentEnvironments
import SwiftSWEAgentRun

loadGlobalConfiguration()

do {
    let options = try CLIOptions.parse(
        Array(CommandLine.arguments.dropFirst()),
        valueOptions: ["--task", "--model"],
        boolOptions: ["--help"],
        aliases: ["-t": "--task", "-m": "--model", "-h": "--help"]
    )
    if options.flags.contains("--help") {
        print("Usage: mini-hello-world --task TASK --model MODEL")
        exit(0)
    }
    var task = options.values["--task"] ?? ""
    if task.isEmpty {
        print("Task/problem statement: ", terminator: "")
        task = readLine() ?? ""
    }
    var modelName = options.values["--model"] ?? ProcessInfo.processInfo.environment["MSWEA_MODEL_NAME"] ?? ""
    if modelName.isEmpty {
        print("What model do you want to use? ", terminator: "")
        modelName = readLine() ?? ""
    }
    let config = try getConfigFromSpec(ProcessInfo.processInfo.environment["MSWEA_DEFAULT_CONFIG_PATH"] ?? "default.yaml")
    let model = LitellmModel(config: ["model_name": .string(modelName)])
    let environment = LocalEnvironment()
    let agent = DefaultAgent(model: model, tools: [BashTool(environment: environment)], config: config.dictValue("agent"))
    _ = try agent.run(task: task)
} catch {
    CLIError.fail(error)
}
