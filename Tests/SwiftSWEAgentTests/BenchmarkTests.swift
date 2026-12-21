// Copyright (c) 2025 Kilian A. Lieret and Carlos E. Jimenez
// Copyright (c) 2026 Jeongcheol Kim
// Licensed under the MIT License (SPDX-License-Identifier: MIT).

import Testing
import Foundation
@testable import SwiftSWEAgent
@testable import SwiftSWEAgentProviders
import SwiftSWEAgentTools
import SwiftSWEAgentEnvironments
import SwiftSWEAgentRun

@Suite(.serialized)
struct BenchmarkTests {
    private let instances: [JSONDict] = [
        ["instance_id": "alpha__one", "problem_statement": "a"],
        ["instance_id": "beta__two", "problem_statement": "b"],
        ["instance_id": "gamma__three", "problem_statement": "c"],
        ["instance_id": "delta__four", "problem_statement": "d"],
    ]

    @Test
    func testDockerImageNameUsesExplicitImageOrCompatibleGeneratedName() {
        #expect(SWEBench.dockerImageName(instance: ["image_name": "custom/image:tag"]) == "custom/image:tag")
        #expect(SWEBench.dockerImageName(instance: ["instance_id": "Owner__Repo-123"]) == "docker.io/swebench/sweb.eval.x86_64.owner_1776_repo-123:latest")
    }

    @Test
    func testFilterInstancesAppliesRegexSliceAndDeterministicShuffle() {
        #expect(SWEBench.filterInstances(instances, filterSpec: ".*__t.*").count == 2)
        #expect(SWEBench.filterInstances(instances, filterSpec: "", sliceSpec: "1:3").map { $0["instance_id"]?.string } == ["beta__two", "gamma__three"])
        #expect(SWEBench.filterInstances(instances, filterSpec: "", sliceSpec: "0:4:2").map { $0["instance_id"]?.string } == ["alpha__one", "gamma__three"])
        #expect(SWEBench.filterInstances(instances, filterSpec: "", sliceSpec: "::-1").map { $0["instance_id"]?.string } == ["delta__four", "gamma__three", "beta__two", "alpha__one"])
        #expect(SWEBench.filterInstances(instances, filterSpec: "", sliceSpec: "-2:").map { $0["instance_id"]?.string } == ["gamma__three", "delta__four"])
        #expect(SWEBench.filterInstances(instances, filterSpec: "^beta").map { $0["instance_id"]?.string } == ["beta__two"])
        #expect(SWEBench.filterInstances(instances, filterSpec: "beta").map { $0["instance_id"]?.string } == ["beta__two"])
        #expect(SWEBench.filterInstances(instances, filterSpec: "two").map { $0["instance_id"]?.string } == [])
        let shuffled = SWEBench.filterInstances(instances, filterSpec: "", shuffle: true).map { $0["instance_id"]?.string }
        #expect(shuffled == SWEBench.filterInstances(instances, filterSpec: "", shuffle: true).map { $0["instance_id"]?.string })
        #expect(Set(shuffled) == Set(instances.map { $0["instance_id"]?.string }))
    }

    @Test
    func testPredictionsFileUpdateAndRemoval() throws {
        let path = NSTemporaryDirectory() + "preds-\(UUID().uuidString).json"
        try SWEBench.updatePredictionsFile(path: path, instanceID: "one", modelName: "model", result: "patch")
        var data = try JSONValue.parse(String(contentsOfFile: path, encoding: .utf8))
        #expect(data["one"]?["model_patch"]?.string == "patch")
        try SWEBench.updatePredictionsFile(path: path, instanceID: "two", modelName: "model", result: "other")
        try SWEBench.removeFromPredictionsFile(path: path, instanceID: "one")
        data = try JSONValue.parse(String(contentsOfFile: path, encoding: .utf8))
        #expect(data["one"] == nil)
        #expect(data["two"]?["model_patch"]?.string == "other")
    }

    @Test
    func testLoadDatasetFromJSONAndJSONL() throws {
        let jsonPath = NSTemporaryDirectory() + "instances-\(UUID().uuidString).json"
        try JSONValue.array(instances.map(JSONValue.object)).encodeJSON().write(to: URL(fileURLWithPath: jsonPath))
        #expect(try SWEBench.loadDataset(jsonPath, split: "dev").count == 4)

        let jsonlPath = NSTemporaryDirectory() + "instances-\(UUID().uuidString).jsonl"
        let lines = try instances.map { try JSONValue.object($0).jsonString(pretty: false) }.joined(separator: "\n")
        try lines.write(toFile: jsonlPath, atomically: true, encoding: .utf8)
        #expect(try SWEBench.loadDataset(jsonlPath, split: "dev").count == 4)
    }

    @Test
    func testProgressManagerTracksStatusesAndExitStatuses() throws {
        let reportPath = NSTemporaryDirectory() + "report-\(UUID().uuidString).yaml"
        let progress = RunBatchProgressManager(totalInstances: 2, yamlReportPath: reportPath)
        progress.onInstanceStart("one")
        progress.updateInstanceStatus("one", message: "Step 1")
        #expect(progress.statuses["one"] == "Step 1")
        progress.onInstanceEnd("one", exitStatus: "Submitted")
        progress.onInstanceEnd("two", exitStatus: nil)
        #expect(progress.completedCount == 2)
        #expect(progress.instancesByExitStatus["Submitted"] == ["one"])
        #expect(progress.instancesByExitStatus["Unknown"] == ["two"])
        #expect(try String(contentsOfFile: reportPath, encoding: .utf8).contains("Submitted"))
    }

    @Test
    func testProgramBenchAgentDropsRawOutputFromSerializedMessages() {
        let model = DeterministicModel(config: ["outputs": .array([])])
        let progress = RunBatchProgressManager(totalInstances: 1)
        let agent = ProgramBenchAgent(model: model, tools: [BashTool(environment: LocalEnvironment())], progressManager: progress, instanceID: "one")
        agent.messages = [[
            "role": "tool",
            "content": "observation",
            "extra": ["raw_output": "very large", "observations": [["raw_output": "nested", "output": "small"]]],
        ]]
        let serialized = agent.serialize()
        let extra = serialized["messages"]?[0]?["extra"]
        #expect(extra?["raw_output"] == nil)
        #expect(extra?["observations"]?[0]?["raw_output"] == nil)
        #expect(extra?["observations"]?[0]?["output"]?.string == "small")
    }

    @Test
    func testBenchmarkInstanceIDsRejectPathTraversal() {
        #expect(isSafeBenchmarkInstanceID("django__django-11039"))
        #expect(!isSafeBenchmarkInstanceID("../escape"))
        #expect(!isSafeBenchmarkInstanceID("nested/id"))
        #expect(!isSafeBenchmarkInstanceID(".."))
        #expect(!isSafeBenchmarkInstanceID(""))
    }

    @Test
    func testCLIParserHandlesRepeatedFlagsAliasesAndPositionals() throws {
        let options = try CLIOptions.parse(["-c", "one", "--config", "two", "-y", "positional"], valueOptions: ["--config"], boolOptions: ["--yolo"], aliases: ["-c": "--config", "-y": "--yolo"])
        #expect(options.repeated["--config"] == ["one", "two"])
        #expect(options.flags.contains("--yolo"))
        #expect(options.positional == ["positional"])
    }

    @Test
    func testInspectorSummaryExtractsTrajectoryMetadata() throws {
        let trajectory: JSONDict = [
            "info": ["exit_status": "Submitted", "submission": "patch", "model_stats": ["instance_cost": 0.25, "api_calls": 2]],
            "messages": [["role": "system"]],
        ]
        let summary = TrajectoryInspector.summary(trajectory)
        #expect(summary.contains("exit_status: Submitted"))
        #expect(summary.contains("steps: 2"))
        #expect(summary.contains("cost: $0.2500"))
        #expect(summary.contains("patch"))
    }
}
