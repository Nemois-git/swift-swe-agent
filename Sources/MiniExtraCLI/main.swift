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

func printHelp() {
    print("""
    central entry point for extra swift-swe-agent commands

    Available sub-commands:
      config        Manage the global config file
      plugins       List Vibe plugins, their hooks, and load diagnostics
      inspect       Inspect trajectory JSON files
      swebench      Evaluate on SWE-bench (batch mode)
      swebench-single  Evaluate on one SWE-bench instance
      programbench  Run ProgramBench from a local JSON/JSONL dataset
    """)
}

func pluginsCommand(_ args: [String]) throws {
    let options = try CLIOptions.parse(args, valueOptions: ["--project"], boolOptions: ["--json", "--help"], aliases: [:])
    if options.flags.contains("--help") {
        print("Usage: mini-extra plugins [--project DIR] [--json]")
        return
    }
    let runtime = PluginRuntime(projectDirectory: options.values["--project"])
    if options.flags.contains("--json") {
        let payload: JSONDict = [
            "plugins": .array(runtime.discovery.plugins.map { plugin in
                .object([
                    "name": .string(plugin.name),
                    "display_name": .string(plugin.displayName),
                    "version": plugin.manifest.version.map(JSONValue.string) ?? .null,
                    "scope": .string(plugin.scope.rawValue),
                    "root": .string(plugin.root),
                    "enabled": .bool(plugin.isEnabled),
                    "hooks": .int(plugin.hooks.count),
                    "unsupported_components": .array(plugin.unsupportedComponents.map(JSONValue.string)),
                ])
            }),
            "hooks": .array(runtime.discovery.hooks.map { hook in
                .object([
                    "name": .string(hook.name),
                    "type": .string(hook.event.rawValue),
                    "origin": .string(String(describing: hook.origin)),
                    "match": .string(hook.match),
                    "strict": .bool(hook.strict),
                    "timeout": .double(hook.timeout),
                ])
            }),
            "diagnostics": .array(runtime.diagnosticLines().map(JSONValue.string)),
        ]
        print((try JSONValue.object(payload).jsonString(pretty: true)))
        return
    }
    for line in runtime.lines() { print(line) }
}

func configCommand(_ args: [String]) throws {
    guard let command = args.first else {
        print("Usage: mini-extra config <setup|set|unset|edit> [key] [value]")
        return
    }
    switch command {
    case "setup":
        RuntimeConfiguration.setupWizard()
    case "set":
        guard args.count > 1 else { throw MiniSWEError.missingConfiguration("config set requires a key") }
        let key = args[1]
        var value = args.count > 2 ? args[2] : ""
        if value.isEmpty {
            print("Enter the value for \(key): ", terminator: "")
            value = readLine() ?? ""
        }
        try GlobalConfiguration.setKey(key, value)
    case "unset":
        guard args.count > 1 else { throw MiniSWEError.missingConfiguration("config unset requires a key") }
        try GlobalConfiguration.unsetKey(args[1])
    case "edit":
        let editor = ProcessInfo.processInfo.environment["EDITOR"] ?? "nano"
        _ = try ProcessRunner.run([editor, GlobalConfiguration.file], timeout: 3600)
    default:
        print("Unknown config command: \(command)")
    }
}


func sweBenchEnvironment(config: JSONDict, instance: JSONDict) throws -> ExecutionEnvironment {
    var environmentConfig = config.dictValue("environment")
    let type = environmentConfig["environment_class"]?.string ?? "docker"
    environmentConfig["environment_class"] = .string(type)
    let image = SWEBench.dockerImageName(instance: instance)
    if type == "docker" || type == "swerex_modal" { environmentConfig["image"] = .string(image) }
    if type == "singularity" || type == "contree" { environmentConfig["image"] = .string("docker://" + image) }
    let environment = try EnvironmentFactory.environment(config: environmentConfig)
    if let startup = config.dictValue("run")["env_startup_command"]?.string, !startup.isEmpty {
        let rendered = try renderTemplate(startup, variables: instance)
        let output = try environment.execute(action: ["command": .string(rendered)])
        if output["returncode"]?.int != 0 { throw MiniSWEError.processFailed("Error executing startup command: \(output)") }
    }
    return environment
}

func copyProgramBenchSubmission(environment: ExecutionEnvironment, destination: String, source: String = "/workspace") throws {
    guard let docker = environment as? DockerEnvironment, let containerID = docker.containerID else {
        throw MiniSWEError.unsupported("copySubmission requires a DockerEnvironment")
    }
    try FileManager.default.createDirectory(atPath: URL(fileURLWithPath: destination).deletingLastPathComponent().path, withIntermediateDirectories: true)
    let containerTar = "/tmp/_submission.tar.gz"
    _ = try docker.execute(action: ["command": .string("tar -czf \(containerTar) -C \(source) .")])
    let result = try ProcessRunner.run([docker.config.executable, "cp", "\(containerID):\(containerTar)", destination], timeout: 120)
    guard result.returncode == 0 else { throw MiniSWEError.processFailed(result.output) }
}

func mergedBenchmarkConfig(specs: [String], model: String?, modelClass: String?, environmentClass: String?) throws -> JSONDict {
    try RuntimeConfiguration.mergedConfig(specs: specs, overrides: [
        "environment": .object(["environment_class": environmentClass.map(JSONValue.string) ?? .undefined]),
        "model": .object(["model_name": model.map(JSONValue.string) ?? .undefined, "model_class": modelClass.map(JSONValue.string) ?? .undefined]),
    ])
}

func sweBenchSingle(_ args: [String]) throws {
    let valueOptions: Set<String> = ["--subset", "--split", "--instance", "--model", "--model-class", "--agent-class", "--environment-class", "--cost-limit", "--config", "--output"]
    let boolOptions: Set<String> = ["--yolo", "--exit-immediately", "--help"]
    let options = try CLIOptions.parse(args, valueOptions: valueOptions, boolOptions: boolOptions, aliases: ["-i": "--instance", "-m": "--model", "-y": "--yolo", "-l": "--cost-limit", "-c": "--config", "-o": "--output"])
    if options.flags.contains("--help") { print("Usage: mini-extra swebench-single [--subset lite] [--split dev] [--instance ID_OR_INDEX]"); return }
    let subset = options.values["--subset"] ?? "lite"
    let split = options.values["--split"] ?? "dev"
    let datasetPath = sweBenchDatasetMapping[subset]?.string ?? subset
    var instances = try SWEBench.loadDataset(datasetPath, split: split)
    instances.sort { ($0["instance_id"]?.string ?? "") < ($1["instance_id"]?.string ?? "") }
    var instanceSpec = options.values["--instance"] ?? "0"
    if let index = Int(instanceSpec), instances.indices.contains(index) {
        instanceSpec = instances[index]["instance_id"]?.string ?? instanceSpec
    }
    guard let instance = instances.first(where: { $0["instance_id"]?.string == instanceSpec }) else {
        throw MiniSWEError.missingConfiguration("No SWE-bench instance found for \(instanceSpec)")
    }
    let specs = options.repeated["--config"] ?? ["swebench.yaml"]
    var config = try mergedBenchmarkConfig(specs: specs, model: options.values["--model"], modelClass: options.values["--model-class"], environmentClass: options.values["--environment-class"])
    var agentConfig = config.dictValue("agent")
    if options.flags.contains("--yolo") { agentConfig["mode"] = "yolo" }
    if options.flags.contains("--exit-immediately") { agentConfig["confirm_exit"] = false }
    if let costLimit = options.values["--cost-limit"].flatMap(Double.init) { agentConfig["cost_limit"] = .double(costLimit) }
    agentConfig["output_path"] = .string(options.values["--output"] ?? GlobalConfiguration.directory + "/last_swebench_single_run.traj.json")
    config["agent"] = .object(agentConfig)
    let environment = try sweBenchEnvironment(config: config, instance: instance)
    defer { environment.cleanup() }
    let model = try ModelFactory.model(config: config.dictValue("model"))
    let agent = try AgentFactory.agent(model: model, tools: [BashTool(environment: environment)], config: config.dictValue("agent"), defaultType: "interactive")
    _ = try agent.run(task: instance["problem_statement"]?.string ?? "")
}

func processSWEBenchInstance(instance: JSONDict, outputDirectory: String, config: JSONDict, progress: RunBatchProgressManager) {
    let instanceID = instance["instance_id"]?.string ?? "unknown"
    guard isSafeBenchmarkInstanceID(instanceID) else {
        progress.onInstanceStart(instanceID)
        progress.onInstanceEnd(instanceID, exitStatus: "InvalidInstanceID")
        return
    }
    let instanceDirectory = outputDirectory + "/" + instanceID
    try? FileManager.default.createDirectory(atPath: instanceDirectory, withIntermediateDirectories: true)
    try? SWEBench.removeFromPredictionsFile(path: outputDirectory + "/preds.json", instanceID: instanceID)
    try? FileManager.default.removeItem(atPath: instanceDirectory + "/\(instanceID).traj.json")
    progress.onInstanceStart(instanceID)
    progress.updateInstanceStatus(instanceID, message: "Pulling/starting environment")
    var exitStatus: String?
    var result = ""
    var modelName = config.dictValue("model").stringValue("model_name")
    var agent: ProgressTrackingAgent?
    do {
        let model = try ModelFactory.model(config: config.dictValue("model"))
        modelName = model.modelName
        let environment = try sweBenchEnvironment(config: config, instance: instance)
        defer { environment.cleanup() }
        let trackingAgent = ProgressTrackingAgent(model: model, tools: [BashTool(environment: environment)], progressManager: progress, instanceID: instanceID, config: config.dictValue("agent"))
        agent = trackingAgent
        let info = try trackingAgent.run(task: instance["problem_statement"]?.string ?? "")
        exitStatus = info["exit_status"]?.string
        result = info["submission"]?.string ?? ""
    } catch {
        exitStatus = String(describing: type(of: error))
        result = ""
    }
    if let agent {
        _ = try? agent.save(instanceDirectory + "/\(instanceID).traj.json", extra: [["instance_id": .string(instanceID), "info": .object(["exit_status": exitStatus.map(JSONValue.string) ?? .null, "submission": .string(result)])]])
    }
    try? SWEBench.updatePredictionsFile(path: outputDirectory + "/preds.json", instanceID: instanceID, modelName: modelName, result: result)
    progress.onInstanceEnd(instanceID, exitStatus: exitStatus)
}

func sweBench(_ args: [String]) throws {
    let valueOptions: Set<String> = ["--subset", "--split", "--slice", "--filter", "--output", "--workers", "--model", "--model-class", "--config", "--environment-class"]
    let boolOptions: Set<String> = ["--shuffle", "--redo-existing", "--help"]
    let options = try CLIOptions.parse(args, valueOptions: valueOptions, boolOptions: boolOptions, aliases: ["-o": "--output", "-w": "--workers", "-m": "--model", "-c": "--config"])
    if options.flags.contains("--help") { print("Usage: mini-extra swebench [--subset lite] [--split dev] -o OUTPUT [--workers N]"); return }
    let subset = options.values["--subset"] ?? "lite"
    let split = options.values["--split"] ?? "dev"
    let datasetPath = sweBenchDatasetMapping[subset]?.string ?? subset
    var instances = try SWEBench.loadDataset(datasetPath, split: split)
    instances = SWEBench.filterInstances(instances, filterSpec: options.values["--filter"] ?? "", sliceSpec: options.values["--slice"] ?? "", shuffle: options.flags.contains("--shuffle"))
    let outputDirectory = options.values["--output"] ?? "."
    try FileManager.default.createDirectory(atPath: outputDirectory, withIntermediateDirectories: true)
    logger.addFileHandler(outputDirectory + "/swiftsweagent.log")
    if !options.flags.contains("--redo-existing"), FileManager.default.fileExists(atPath: outputDirectory + "/preds.json"), case .object(let existing)? = try? JSONValue.parse(String(contentsOfFile: outputDirectory + "/preds.json", encoding: .utf8)) {
        instances = instances.filter { existing[$0["instance_id"]?.string ?? ""] == nil }
    }
    let specs = options.repeated["--config"] ?? ["swebench.yaml"]
    let config = try mergedBenchmarkConfig(specs: specs, model: options.values["--model"], modelClass: options.values["--model-class"], environmentClass: options.values["--environment-class"])
    let progress = RunBatchProgressManager(totalInstances: instances.count, yamlReportPath: outputDirectory + "/exit_statuses_\(Int(Date().timeIntervalSince1970)).yaml")
    let workers = max(1, Int(options.values["--workers"] ?? "1") ?? 1)
    let semaphore = DispatchSemaphore(value: workers)
    let group = DispatchGroup()
    for instance in instances {
        semaphore.wait()
        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            processSWEBenchInstance(instance: instance, outputDirectory: outputDirectory, config: config, progress: progress)
            semaphore.signal()
            group.leave()
        }
    }
    group.wait()
    progress.printReport()
}

func processProgramBenchInstance(instance: JSONDict, outputDirectory: String, config: JSONDict, progress: RunBatchProgressManager) {
    let id = instance["instance_id"]?.string ?? "unknown"
    guard isSafeBenchmarkInstanceID(id) else {
        progress.onInstanceStart(id)
        progress.onInstanceEnd(id, exitStatus: "InvalidInstanceID")
        return
    }
    let instanceDirectory = outputDirectory + "/" + id
    try? FileManager.default.createDirectory(atPath: instanceDirectory, withIntermediateDirectories: true)
    try? FileManager.default.removeItem(atPath: instanceDirectory + "/\(id).traj.json")
    progress.onInstanceStart(id)
    progress.updateInstanceStatus(id, message: "Starting environment")

    var exitStatus: String?
    var extraInfo: JSONDict = [:]
    var agent: ProgramBenchAgent?
    var environment: ExecutionEnvironment?
    do {
        var instanceConfig = config
        var environmentConfig = instanceConfig.dictValue("environment")
        environmentConfig["image"] = .string((instance["image_name"]?.string ?? "") + ":task_cleanroom_v6")
        instanceConfig["environment"] = .object(environmentConfig)
        let model = try ModelFactory.model(config: instanceConfig.dictValue("model"))
        let createdEnvironment = try EnvironmentFactory.environment(config: instanceConfig.dictValue("environment"), defaultType: "docker")
        environment = createdEnvironment
        _ = try createdEnvironment.execute(action: ["command": "git config user.name \"swift-swe-agent\" && git config user.email \"swift-swe-agent@proton.me\""])
        var agentConfig = instanceConfig.dictValue("agent")
        agentConfig["output_path"] = .string(instanceDirectory + "/\(id).traj.json")
        let trackingAgent = ProgramBenchAgent(model: model, tools: [BashTool(environment: createdEnvironment)], progressManager: progress, instanceID: id, config: agentConfig)
        trackingAgent.extraTemplateVars = ["instance": .object(instance)]
        agent = trackingAgent
        let info = try trackingAgent.run()
        exitStatus = info["exit_status"]?.string
    } catch {
        exitStatus = String(describing: type(of: error))
        extraInfo["exception_str"] = .string(String(describing: error))
    }
    if let agent, let environment {
        do {
            try copyProgramBenchSubmission(environment: environment, destination: instanceDirectory + "/submission.tar.gz")
        } catch {
            extraInfo["submission_copy_error"] = .string(String(describing: error))
        }
        _ = try? agent.save(instanceDirectory + "/\(id).traj.json", extra: [["instance_id": .string(id), "info": .object(recursiveMerge(["exit_status": exitStatus.map(JSONValue.string) ?? .null], extraInfo))]])
    }
    environment?.cleanup()
    progress.onInstanceEnd(id, exitStatus: exitStatus)
}

func programBench(_ args: [String]) throws {
    let valueOptions: Set<String> = ["--dataset", "--slice", "--filter", "--output", "--workers", "--model", "--model-class", "--config", "--environment-class"]
    let boolOptions: Set<String> = ["--shuffle", "--redo-existing", "--help"]
    let options = try CLIOptions.parse(args, valueOptions: valueOptions, boolOptions: boolOptions, aliases: ["-o": "--output", "-w": "--workers", "-m": "--model", "-c": "--config"])
    if options.flags.contains("--help") { print("Usage: mini-extra programbench --dataset INSTANCES.jsonl -o OUTPUT"); return }
    guard let dataset = options.values["--dataset"] else { throw MiniSWEError.missingConfiguration("programbench requires --dataset pointing to a JSON/JSONL instance file") }
    var instances = try SWEBench.loadDataset(dataset, split: "")
    instances = SWEBench.filterInstances(instances, filterSpec: options.values["--filter"] ?? "", sliceSpec: options.values["--slice"] ?? "", shuffle: options.flags.contains("--shuffle"))
    let outputDirectory = options.values["--output"] ?? "programbench_results_\(Int(Date().timeIntervalSince1970))"
    try FileManager.default.createDirectory(atPath: outputDirectory, withIntermediateDirectories: true)
    logger.addFileHandler(outputDirectory + "/swiftsweagent.log")
    if !options.flags.contains("--redo-existing") {
        instances = instances.filter { instance in
            let id = instance["instance_id"]?.string ?? ""
            return !FileManager.default.fileExists(atPath: outputDirectory + "/" + id + "/submission.tar.gz")
        }
    }
    let specs = options.repeated["--config"] ?? ["programbench.yaml"]
    let config = try mergedBenchmarkConfig(specs: specs, model: options.values["--model"], modelClass: options.values["--model-class"], environmentClass: options.values["--environment-class"])
    let progress = RunBatchProgressManager(totalInstances: instances.count, yamlReportPath: outputDirectory + "/exit_statuses_\(Int(Date().timeIntervalSince1970)).yaml")
    let workers = max(1, Int(options.values["--workers"] ?? "1") ?? 1)
    let semaphore = DispatchSemaphore(value: workers)
    let group = DispatchGroup()
    for instance in instances {
        semaphore.wait()
        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            processProgramBenchInstance(instance: instance, outputDirectory: outputDirectory, config: config, progress: progress)
            semaphore.signal()
            group.leave()
        }
    }
    group.wait()
    progress.printReport()
}

do {
    let args = Array(CommandLine.arguments.dropFirst())
    guard let command = args.first, !["-h", "--help"].contains(command) else {
        printHelp()
        exit(0)
    }
    let rest = Array(args.dropFirst())
    switch command {
    case "config": try configCommand(rest)
    case "plugins": try pluginsCommand(rest)
    case "inspect", "i", "inspector": try TrajectoryInspector.run(paths: rest)
    case "swebench": try sweBench(rest)
    case "swebench-single": try sweBenchSingle(rest)
    case "programbench": try programBench(rest)
    default: printHelp()
    }
} catch {
    CLIError.fail(error)
}
