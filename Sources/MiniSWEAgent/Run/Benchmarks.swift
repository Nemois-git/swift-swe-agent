import Foundation
#if os(Linux)
import FoundationNetworking
#endif

public let sweBenchDatasetMapping: JSONDict = [
    "full": "princeton-nlp/SWE-bench",
    "verified": "princeton-nlp/SWE-bench_Verified",
    "lite": "princeton-nlp/SWE-bench_Lite",
    "multimodal": "princeton-nlp/SWE-bench_Multimodal",
    "multilingual": "SWE-bench/SWE-bench_Multilingual",
    "smith": "SWE-bench/SWE-smith",
    "_test": "klieret/swe-bench-dummy-test-dataset",
    "rebench": "nebius/SWE-rebench",
]

public final class RunBatchProgressManager: @unchecked Sendable {
    public private(set) var instancesByExitStatus: [String: [String]] = [:]
    public private(set) var statuses: [String: String] = [:]
    public let totalInstances: Int
    public let yamlReportPath: String?
    private let lock = NSLock()
    private let startTime = Date()

    public init(totalInstances: Int, yamlReportPath: String? = nil) {
        self.totalInstances = totalInstances
        self.yamlReportPath = yamlReportPath
    }

    public var completedCount: Int { instancesByExitStatus.values.reduce(0) { $0 + $1.count } }

    public func onInstanceStart(_ instanceID: String) {
        lock.lock(); statuses[instanceID] = "Task initialized"; lock.unlock()
    }

    public func updateInstanceStatus(_ instanceID: String, message: String) {
        lock.lock(); statuses[instanceID] = message; lock.unlock()
    }

    public func onInstanceEnd(_ instanceID: String, exitStatus: String?) {
        let status = exitStatus ?? "Unknown"
        lock.lock()
        instancesByExitStatus[status, default: []].append(instanceID)
        statuses.removeValue(forKey: instanceID)
        lock.unlock()
        if let yamlReportPath { try? saveReport(yamlReportPath) }
    }

    public func onUncaughtException(_ instanceID: String, error: Error) {
        onInstanceEnd(instanceID, exitStatus: "Uncaught \(type(of: error))")
    }

    public func printReport() {
        for (status, instances) in instancesByExitStatus.sorted(by: { $0.key < $1.key }) {
            print("\(status): \(instances.count)")
            for instance in instances { print("  \(instance)") }
        }
    }

    public func overviewData() -> JSONDict {
        ["instances_by_exit_status": .object(instancesByExitStatus.mapValues { .array($0.map(JSONValue.string)) })]
    }

    private func saveReport(_ path: String) throws {
        var text = "instances_by_exit_status:\n"
        for (status, instances) in instancesByExitStatus.sorted(by: { $0.key < $1.key }) {
            text += "  \(status):\n"
            for instance in instances { text += "    - \(instance)\n" }
        }
        try text.write(toFile: path, atomically: true, encoding: .utf8)
    }
}

open class ProgressTrackingAgent: DefaultAgent {
    public let progressManager: RunBatchProgressManager
    public let instanceID: String
    public override var typeName: String { "minisweagent.run.benchmarks.utils.common.ProgressTrackingAgent" }

    public init(model: Model, environment: ExecutionEnvironment, progressManager: RunBatchProgressManager, instanceID: String, config: JSONDict = [:]) {
        self.progressManager = progressManager
        self.instanceID = instanceID
        super.init(model: model, environment: environment, config: config)
    }

    open override func step() throws -> [JSONDict] {
        progressManager.updateInstanceStatus(instanceID, message: "Step \(String(format: "%3d", callCount + 1)) ($\(String(format: "%.2f", cost)))")
        return try super.step()
    }
}

private let predictionsFileLock = NSLock()

public func isSafeBenchmarkInstanceID(_ id: String) -> Bool {
    !id.isEmpty && id != "." && id != ".." && !id.contains("/") && !id.contains("\\") && !id.contains("\0")
}


open class ProgramBenchAgent: ProgressTrackingAgent {
    public override var typeName: String { "minisweagent.run.benchmarks.programbench.ProgramBenchAgent" }

    open override func serialize(extra: [JSONDict] = []) -> JSONDict {
        var data = super.serialize(extra: extra)
        guard case .array(let messages)? = data["messages"] else { return data }
        data["messages"] = .array(messages.map { value in
            guard var message = value.object else { return value }
            if var extraObject = message["extra"]?.object {
                extraObject.removeValue(forKey: "raw_output")
                if var observations = extraObject["observations"]?.array {
                    observations = observations.map { observation in
                        guard var object = observation.object else { return observation }
                        object.removeValue(forKey: "raw_output")
                        return .object(object)
                    }
                    extraObject["observations"] = .array(observations)
                }
                message["extra"] = .object(extraObject)
            }
            return .object(message)
        })
        return data
    }
}

public enum SWEBench {
    public static func dockerImageName(instance: JSONDict) -> String {
        if let image = instance["image_name"]?.string ?? instance["docker_image"]?.string, !image.isEmpty { return image }
        let id = instance["instance_id"]?.string ?? ""
        let compatible = id.replacingOccurrences(of: "__", with: "_1776_")
        return "docker.io/swebench/sweb.eval.x86_64.\(compatible):latest".lowercased()
    }

    public static func environment(config: JSONDict, instance: JSONDict) throws -> ExecutionEnvironment {
        var environmentConfig = config.dictValue("environment")
        let type = environmentConfig["environment_class"]?.string ?? "docker"
        environmentConfig["environment_class"] = .string(type)
        let image = dockerImageName(instance: instance)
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

    public static func updatePredictionsFile(path: String, instanceID: String, modelName: String, result: String) throws {
        predictionsFileLock.lock()
        defer { predictionsFileLock.unlock() }
        var data: JSONDict = [:]
        if FileManager.default.fileExists(atPath: path), case .object(let existing)? = try? JSONValue.parse(String(contentsOfFile: path, encoding: .utf8)) { data = existing }
        data[instanceID] = .object(["model_name_or_path": .string(modelName), "instance_id": .string(instanceID), "model_patch": .string(result)])
        try JSONValue.object(data).encodeJSON(pretty: true).write(to: URL(fileURLWithPath: path))
    }

    public static func removeFromPredictionsFile(path: String, instanceID: String) throws {
        predictionsFileLock.lock()
        defer { predictionsFileLock.unlock() }
        guard FileManager.default.fileExists(atPath: path), case .object(var data)? = try? JSONValue.parse(String(contentsOfFile: path, encoding: .utf8)) else { return }
        data.removeValue(forKey: instanceID)
        try JSONValue.object(data).encodeJSON(pretty: true).write(to: URL(fileURLWithPath: path))
    }

    public static func filterInstances(_ input: [JSONDict], filterSpec: String, sliceSpec: String = "", shuffle: Bool = false) -> [JSONDict] {
        var instances = input
        if shuffle {
            instances = instances.sorted { ($0["instance_id"]?.string ?? "") < ($1["instance_id"]?.string ?? "") }
            var generator = SeededGenerator(seed: 42)
            instances.shuffle(using: &generator)
        }
        if !filterSpec.isEmpty, let regex = try? NSRegularExpression(pattern: filterSpec) {
            instances = instances.filter { instance in
                let id = instance["instance_id"]?.string ?? ""
                return regex.firstMatch(in: id, range: NSRange(id.startIndex..<id.endIndex, in: id))?.range.location == 0
            }
        }
        if !sliceSpec.isEmpty {
            let parts = sliceSpec.split(separator: ":", omittingEmptySubsequences: false).map { $0.isEmpty ? nil : Int($0) }
            let count = instances.count
            let step = parts.indices.contains(2) ? (parts[2] ?? 1) : 1
            var sliced: [JSONDict] = []
            if step > 0 {
                var start = parts.indices.contains(0) ? (parts[0] ?? 0) : 0
                var end = parts.indices.contains(1) ? (parts[1] ?? count) : count
                if start < 0 { start += count }
                if end < 0 { end += count }
                start = max(0, min(count, start))
                end = max(0, min(count, end))
                var index = start
                while index < end {
                    sliced.append(instances[index])
                    index += step
                }
            } else if step < 0 {
                var start = parts.indices.contains(0) ? (parts[0] ?? count - 1) : count - 1
                var end = parts.indices.contains(1) ? (parts[1] ?? -1) : -1
                if start < 0 { start += count }
                if end < 0, parts.indices.contains(1), parts[1] != nil { end += count }
                start = max(-1, min(count - 1, start))
                end = max(-1, min(count - 1, end))
                var index = start
                while index > end, index >= 0, index < count {
                    sliced.append(instances[index])
                    index += step
                }
            }
            instances = sliced
        }
        return instances
    }

    public static func loadDataset(_ datasetPath: String, split: String) throws -> [JSONDict] {
        if FileManager.default.fileExists(atPath: datasetPath) {
            let text = try String(contentsOfFile: datasetPath, encoding: .utf8)
            if datasetPath.hasSuffix(".jsonl") {
                return text.split(separator: "\n").compactMap { line in
                    (try? JSONValue.parse(String(line)))?.object
                }
            }
            if case .array(let rows) = try JSONValue.parse(text) { return rows.compactMap(\.object) }
            throw MiniSWEError.invalidJSON("Dataset file must contain a JSON array or JSONL rows")
        }
        return try loadHuggingFaceRows(dataset: datasetPath, split: split)
    }

    private static func loadHuggingFaceRows(dataset: String, split: String) throws -> [JSONDict] {
        var rows: [JSONDict] = []
        var offset = 0
        let length = 100
        while true {
            var components = URLComponents(string: "https://datasets-server.huggingface.co/rows")!
            components.queryItems = [
                URLQueryItem(name: "dataset", value: dataset),
                URLQueryItem(name: "config", value: "default"),
                URLQueryItem(name: "split", value: split),
                URLQueryItem(name: "offset", value: String(offset)),
                URLQueryItem(name: "length", value: String(length)),
            ]
            var request = URLRequest(url: components.url!)
            request.timeoutInterval = 60
            let data = try synchronousDataTask(request)
            guard case .object(let body) = try JSONValue.parse(data), case .array(let rowEntries)? = body["rows"], !rowEntries.isEmpty else { break }
            for entry in rowEntries {
                if let row = entry["row"]?.object { rows.append(row) }
            }
            offset += rowEntries.count
            if rowEntries.count < length { break }
        }
        if rows.isEmpty { throw MiniSWEError.apiError("Could not load dataset \(dataset); use a local JSON/JSONL file if the Hugging Face rows API is unavailable") }
        return rows
    }

    private static func synchronousDataTask(_ request: URLRequest) throws -> Data {
        final class Box: @unchecked Sendable { var data: Data?; var response: URLResponse?; var error: Error? }
        let box = Box()
        let semaphore = DispatchSemaphore(value: 0)
        let task = URLSession.shared.dataTask(with: request) { data, response, error in
            box.data = data; box.response = response; box.error = error; semaphore.signal()
        }
        task.resume()
        if semaphore.wait(timeout: .now() + 65) == .timedOut { task.cancel(); throw MiniSWEError.apiError("request timed out") }
        if let error = box.error { throw error }
        guard let data = box.data else { throw MiniSWEError.apiError("empty response") }
        return data
    }
}

private struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return state
    }
}

public enum ProgramBench {
    public static func copySubmission(environment: ExecutionEnvironment, destination: String, source: String = "/workspace") throws {
        guard let docker = environment as? DockerEnvironment, let containerID = docker.containerID else {
            throw MiniSWEError.unsupported("copySubmission requires a DockerEnvironment")
        }
        try FileManager.default.createDirectory(atPath: URL(fileURLWithPath: destination).deletingLastPathComponent().path, withIntermediateDirectories: true)
        let containerTar = "/tmp/_submission.tar.gz"
        _ = try docker.execute(action: ["command": .string("tar -czf \(containerTar) -C \(source) .")])
        let result = try ProcessRunner.run([docker.config.executable, "cp", "\(containerID):\(containerTar)", destination], timeout: 120)
        guard result.returncode == 0 else { throw MiniSWEError.processFailed(result.output) }
    }
}
