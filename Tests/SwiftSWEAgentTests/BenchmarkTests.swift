// Copyright (c) 2025 Kilian A. Lieret and Carlos E. Jimenez
// Copyright (c) 2026 Jeongcheol Kim
// Licensed under the MIT License (SPDX-License-Identifier: MIT).

import XCTest
@testable import SwiftSWEAgent
@testable import SwiftSWEAgentProviders
import SwiftSWEAgentTools
import SwiftSWEAgentEnvironments
import SwiftSWEAgentRun

final class BenchmarkTests: XCTestCase {
    private let instances: [JSONDict] = [
        ["instance_id": "alpha__one", "problem_statement": "a"],
        ["instance_id": "beta__two", "problem_statement": "b"],
        ["instance_id": "gamma__three", "problem_statement": "c"],
        ["instance_id": "delta__four", "problem_statement": "d"],
    ]

    func testDockerImageNameUsesExplicitImageOrCompatibleGeneratedName() {
        XCTAssertEqual(SWEBench.dockerImageName(instance: ["image_name": "custom/image:tag"]), "custom/image:tag")
        XCTAssertEqual(SWEBench.dockerImageName(instance: ["instance_id": "Owner__Repo-123"]), "docker.io/swebench/sweb.eval.x86_64.owner_1776_repo-123:latest")
    }

    func testFilterInstancesAppliesRegexSliceAndDeterministicShuffle() {
        XCTAssertEqual(SWEBench.filterInstances(instances, filterSpec: ".*__t.*").count, 2)
        XCTAssertEqual(SWEBench.filterInstances(instances, filterSpec: "", sliceSpec: "1:3").map { $0["instance_id"]?.string }, ["beta__two", "gamma__three"])
        XCTAssertEqual(SWEBench.filterInstances(instances, filterSpec: "", sliceSpec: "0:4:2").map { $0["instance_id"]?.string }, ["alpha__one", "gamma__three"])
        XCTAssertEqual(SWEBench.filterInstances(instances, filterSpec: "", sliceSpec: "::-1").map { $0["instance_id"]?.string }, ["delta__four", "gamma__three", "beta__two", "alpha__one"])
        XCTAssertEqual(SWEBench.filterInstances(instances, filterSpec: "", sliceSpec: "-2:").map { $0["instance_id"]?.string }, ["gamma__three", "delta__four"])
        XCTAssertEqual(SWEBench.filterInstances(instances, filterSpec: "^beta").map { $0["instance_id"]?.string }, ["beta__two"])
        XCTAssertEqual(SWEBench.filterInstances(instances, filterSpec: "beta").map { $0["instance_id"]?.string }, ["beta__two"])
        XCTAssertEqual(SWEBench.filterInstances(instances, filterSpec: "two").map { $0["instance_id"]?.string }, [])
        let shuffled = SWEBench.filterInstances(instances, filterSpec: "", shuffle: true).map { $0["instance_id"]?.string }
        XCTAssertEqual(shuffled, SWEBench.filterInstances(instances, filterSpec: "", shuffle: true).map { $0["instance_id"]?.string })
        XCTAssertEqual(Set(shuffled), Set(instances.map { $0["instance_id"]?.string }))
    }

    func testPredictionsFileUpdateAndRemoval() throws {
        let path = NSTemporaryDirectory() + "preds-\(UUID().uuidString).json"
        try SWEBench.updatePredictionsFile(path: path, instanceID: "one", modelName: "model", result: "patch")
        var data = try JSONValue.parse(String(contentsOfFile: path, encoding: .utf8))
        XCTAssertEqual(data["one"]?["model_patch"]?.string, "patch")
        try SWEBench.updatePredictionsFile(path: path, instanceID: "two", modelName: "model", result: "other")
        try SWEBench.removeFromPredictionsFile(path: path, instanceID: "one")
        data = try JSONValue.parse(String(contentsOfFile: path, encoding: .utf8))
        XCTAssertNil(data["one"])
        XCTAssertEqual(data["two"]?["model_patch"]?.string, "other")
    }

    func testLoadDatasetFromJSONAndJSONL() throws {
        let jsonPath = NSTemporaryDirectory() + "instances-\(UUID().uuidString).json"
        try JSONValue.array(instances.map(JSONValue.object)).encodeJSON().write(to: URL(fileURLWithPath: jsonPath))
        XCTAssertEqual(try SWEBench.loadDataset(jsonPath, split: "dev").count, 4)

        let jsonlPath = NSTemporaryDirectory() + "instances-\(UUID().uuidString).jsonl"
        let lines = try instances.map { try JSONValue.object($0).jsonString(pretty: false) }.joined(separator: "\n")
        try lines.write(toFile: jsonlPath, atomically: true, encoding: .utf8)
        XCTAssertEqual(try SWEBench.loadDataset(jsonlPath, split: "dev").count, 4)
    }

    func testProgressManagerTracksStatusesAndExitStatuses() throws {
        let reportPath = NSTemporaryDirectory() + "report-\(UUID().uuidString).yaml"
        let progress = RunBatchProgressManager(totalInstances: 2, yamlReportPath: reportPath)
        progress.onInstanceStart("one")
        progress.updateInstanceStatus("one", message: "Step 1")
        XCTAssertEqual(progress.statuses["one"], "Step 1")
        progress.onInstanceEnd("one", exitStatus: "Submitted")
        progress.onInstanceEnd("two", exitStatus: nil)
        XCTAssertEqual(progress.completedCount, 2)
        XCTAssertEqual(progress.instancesByExitStatus["Submitted"], ["one"])
        XCTAssertEqual(progress.instancesByExitStatus["Unknown"], ["two"])
        XCTAssertTrue(try String(contentsOfFile: reportPath, encoding: .utf8).contains("Submitted"))
    }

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
        XCTAssertNil(extra?["raw_output"])
        XCTAssertNil(extra?["observations"]?[0]?["raw_output"])
        XCTAssertEqual(extra?["observations"]?[0]?["output"]?.string, "small")
    }

    func testBenchmarkInstanceIDsRejectPathTraversal() {
        XCTAssertTrue(isSafeBenchmarkInstanceID("django__django-11039"))
        XCTAssertFalse(isSafeBenchmarkInstanceID("../escape"))
        XCTAssertFalse(isSafeBenchmarkInstanceID("nested/id"))
        XCTAssertFalse(isSafeBenchmarkInstanceID(".."))
        XCTAssertFalse(isSafeBenchmarkInstanceID(""))
    }

    func testCLIParserHandlesRepeatedFlagsAliasesAndPositionals() throws {
        let options = try CLIOptions.parse(["-c", "one", "--config", "two", "-y", "positional"], valueOptions: ["--config"], boolOptions: ["--yolo"], aliases: ["-c": "--config", "-y": "--yolo"])
        XCTAssertEqual(options.repeated["--config"], ["one", "two"])
        XCTAssertTrue(options.flags.contains("--yolo"))
        XCTAssertEqual(options.positional, ["positional"])
    }

    func testInspectorSummaryExtractsTrajectoryMetadata() throws {
        let trajectory: JSONDict = [
            "info": ["exit_status": "Submitted", "submission": "patch", "model_stats": ["instance_cost": 0.25, "api_calls": 2]],
            "messages": [["role": "system"]],
        ]
        let summary = TrajectoryInspector.summary(trajectory)
        XCTAssertTrue(summary.contains("exit_status: Submitted"))
        XCTAssertTrue(summary.contains("steps: 2"))
        XCTAssertTrue(summary.contains("cost: $0.2500"))
        XCTAssertTrue(summary.contains("patch"))
    }
}
