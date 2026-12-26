// Copyright (c) 2025 Kilian A. Lieret and Carlos E. Jimenez
// Copyright (c) 2026 Jeongcheol Kim
// Licensed under the MIT License (SPDX-License-Identifier: MIT).

import Foundation
import SwiftSWEAgent
import SwiftSWEAgentProviders
import SwiftSWEAgentTools
import SwiftSWEAgentEnvironments
import SwiftSWEAgentPlugins
import SwiftSWEAgentRun

loadGlobalConfiguration()

let valueOptions: Set<String> = ["--model", "--model-class", "--agent-class", "--environment-class", "--task", "--cost-limit", "--config", "--output"]
let boolOptions: Set<String> = ["--yolo", "--exit-immediately", "--no-plugins", "--help"]
let aliases = ["-m": "--model", "-t": "--task", "-y": "--yolo", "-l": "--cost-limit", "-c": "--config", "-o": "--output", "-h": "--help"]

do {
    let options = try CLIOptions.parse(Array(CommandLine.arguments.dropFirst()), valueOptions: valueOptions, boolOptions: boolOptions, aliases: aliases)
    if options.flags.contains("--help") {
        print("""
        Run mini-SWE-agent in your local environment.

        Options:
          -m, --model NAME              Model to use
          -t, --task TEXT               Task/problem statement
          -y, --yolo                    Run without confirmation
          -l, --cost-limit N            Cost limit; 0 disables it
          -c, --config SPEC             Config file or key=value spec (repeatable)
          -o, --output PATH             Output trajectory file
              --model-class CLASS       Model implementation
              --agent-class CLASS       Agent implementation
              --environment-class CLASS Environment implementation
              --exit-immediately        Do not prompt when agent submits
              --no-plugins              Ignore Vibe plugins and their hooks
        """)
        exit(0)
    }

    RuntimeConfiguration.configureIfFirstTime()
    let defaultConfig = ProcessInfo.processInfo.environment["MSWEA_MINI_CONFIG_PATH"] ?? "mini.yaml"
    let configSpecs = options.repeated["--config"] ?? [defaultConfig]
    print("Building agent config from specs: \(configSpecs)")

    let output = options.values["--output"] ?? (GlobalConfiguration.directory + "/last_mini_run.traj.json")
    let overrides: JSONDict = [
        "run": .object(["task": options.values["--task"].map(JSONValue.string) ?? .undefined]),
        "agent": .object([
            "agent_class": options.values["--agent-class"].map(JSONValue.string) ?? .undefined,
            "mode": options.flags.contains("--yolo") ? "yolo" : .undefined,
            "cost_limit": options.values["--cost-limit"].flatMap(Double.init).map(JSONValue.double) ?? .undefined,
            "confirm_exit": options.flags.contains("--exit-immediately") ? false : .undefined,
            "output_path": .string(output),
        ]),
        "model": .object([
            "model_class": options.values["--model-class"].map(JSONValue.string) ?? .undefined,
            "model_name": options.values["--model"].map(JSONValue.string) ?? .undefined,
        ]),
        "environment": .object(["environment_class": options.values["--environment-class"].map(JSONValue.string) ?? .undefined]),
    ]
    let config = try RuntimeConfiguration.mergedConfig(specs: configSpecs, overrides: overrides)

    var task = config.dictValue("run")["task"]?.string ?? ""
    if task.isEmpty {
        print("What do you want to do? Finish multiline input with a single '.' on a line.")
        var lines: [String] = []
        while let line = readLine(), line != "." { lines.append(line) }
        task = lines.joined(separator: "\n")
    }

    let model = try ModelFactory.model(config: config.dictValue("model"))
    let plugins = PluginRuntime(enabled: !options.flags.contains("--no-plugins"))
    for line in plugins.diagnosticLines() { print(line) }
    if let dispatcher = plugins.dispatcher {
        print("Loaded \(dispatcher.hooks.count) hook(s) from \(plugins.discovery.enabledPlugins.count) plugin(s) and hooks.toml files")
    }
    let environment = try EnvironmentFactory.environment(config: config.dictValue("environment"), defaultType: "local")
    defer { environment.cleanup() }
    let agent = try AgentFactory.agent(model: model, tools: [BashTool(environment: environment)], config: config.dictValue("agent"), defaultType: "interactive", hooks: plugins.dispatcher)
    _ = try agent.run(task: task)
    print("Saved trajectory to '\(output)'")
} catch {
    CLIError.fail(error)
}
