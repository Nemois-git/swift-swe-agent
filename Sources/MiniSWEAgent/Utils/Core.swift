import Foundation

public let miniSWEAgentVersion = "2.4.6"

public enum MiniSWEError: Error, Equatable, CustomStringConvertible {
    case invalidJSON(String)
    case missingConfiguration(String)
    case unknownModelClass(String)
    case unknownEnvironmentClass(String)
    case unknownAgentClass(String)
    case templateError(String)
    case processFailed(String)
    case apiError(String)
    case authenticationError(String)
    case unsupported(String)

    public var description: String {
        switch self {
        case .invalidJSON(let message), .missingConfiguration(let message), .templateError(let message),
             .processFailed(let message), .apiError(let message), .authenticationError(let message), .unsupported(let message):
            return message
        case .unknownModelClass(let name): return "Unknown model class: \(name)"
        case .unknownEnvironmentClass(let name): return "Unknown environment type: \(name)"
        case .unknownAgentClass(let name): return "Unknown agent type: \(name)"
        }
    }
}

public enum AgentInterrupt: Error, Equatable, CustomStringConvertible {
    case submitted([JSONDict])
    case limitsExceeded([JSONDict])
    case timeExceeded([JSONDict])
    case userInterruption([JSONDict])
    case formatError([JSONDict])

    public var messages: [JSONDict] {
        switch self {
        case .submitted(let messages), .limitsExceeded(let messages), .timeExceeded(let messages),
             .userInterruption(let messages), .formatError(let messages):
            return messages
        }
    }

    public var description: String {
        jsonPath(messages.first, "extra", "exit_status")?.string ?? jsonPath(messages.first, "extra", "interrupt_type")?.string ?? String(describing: type(of: self))
    }
}

public func jsonPath(_ value: JSONValue?, _ path: String...) -> JSONValue? {
    var current = value
    for key in path {
        guard case .object(let object)? = current else { return nil }
        current = object[key]
    }
    return current
}

public func jsonPath(_ dictionary: JSONDict?, _ path: String...) -> JSONValue? {
    var current: JSONValue? = dictionary.map(JSONValue.object)
    for key in path {
        guard case .object(let object)? = current else { return nil }
        current = object[key]
    }
    return current
}

public func interruptMessage(role: String = "exit", content: String, status: String, submission: String = "") -> JSONDict {
    [
        "role": .string(role),
        "content": .string(content),
        "extra": .object(["exit_status": .string(status), "submission": .string(submission)]),
    ]
}

public func checkSubmission(output: JSONDict) throws {
    let raw = output["output"]?.string ?? ""
    let lines = raw.drop(while: { $0 == " " || $0 == "\t" || $0 == "\r" || $0 == "\n" }).split(separator: "\n", omittingEmptySubsequences: false)
    if let first = lines.first, first.trimmingCharacters(in: .whitespacesAndNewlines) == "COMPLETE_TASK_AND_SUBMIT_FINAL_OUTPUT", output["returncode"]?.int == 0 {
        let submission = lines.dropFirst().joined(separator: "\n")
        throw AgentInterrupt.submitted([interruptMessage(content: submission, status: "Submitted", submission: submission)])
    }
}

public enum Serializer {
    public static func recursiveMerge(_ dictionaries: JSONDict?...) -> JSONDict {
        recursiveMerge(dictionaries)
    }

    public static func recursiveMerge(_ dictionaries: [JSONDict?]) -> JSONDict {
        var result: JSONDict = [:]
        for dictionary in dictionaries {
            guard let dictionary else { continue }
            merge(into: &result, from: dictionary)
        }
        return result
    }

    private static func merge(into result: inout JSONDict, from source: JSONDict) {
        for (key, value) in source {
            if value == .undefined { continue }
            if case .object(let incoming) = value {
                if case .object(let existing) = result[key] {
                    var merged = existing
                    merge(into: &merged, from: incoming)
                    result[key] = .object(merged)
                } else {
                    var nested: JSONDict = [:]
                    merge(into: &nested, from: incoming)
                    result[key] = .object(nested)
                }
            } else {
                result[key] = value
            }
        }
    }
}

public func recursiveMerge(_ dictionaries: JSONDict?...) -> JSONDict {
    Serializer.recursiveMerge(dictionaries)
}

public final class Logger: @unchecked Sendable {
    public enum Level: Int { case debug = 10, info = 20, warning = 30, error = 40, critical = 50 }
    public var level: Level = .warning
    private var fileHandle: FileHandle?
    private let lock = NSLock()
    public static let shared = Logger()

    public func addFileHandler(_ path: String, printPath: Bool = true) {
        _ = FileManager.default.createFile(atPath: path, contents: nil)
        fileHandle = FileHandle(forWritingAtPath: path)
        if printPath { print("Logging to '\(path)'") }
    }

    public func log(_ level: Level, _ message: @autoclosure () -> String, name: String = "minisweagent") {
        guard level.rawValue >= self.level.rawValue else { return }
        let line = "\(name): \(level): \(message())"
        lock.lock()
        print(line)
        if let data = (line + "\n").data(using: .utf8) {
            try? fileHandle?.write(contentsOf: data)
        }
        lock.unlock()
    }

    public func debug(_ message: @autoclosure () -> String) { log(.debug, message()) }
    public func info(_ message: @autoclosure () -> String) { log(.info, message()) }
    public func warning(_ message: @autoclosure () -> String) { log(.warning, message()) }
    public func error(_ message: @autoclosure () -> String) { log(.error, message()) }
}

public let logger = Logger.shared

public enum PlatformInfo {
    public static var values: JSONDict {
        let process = ProcessInfo.processInfo
        #if os(macOS)
        let system = "Darwin"
        #elseif os(Linux)
        let system = "Linux"
        #elseif os(Windows)
        let system = "Windows"
        #else
        let system = "Unknown"
        #endif
        return [
            "system": .string(system),
            "release": .string(process.operatingSystemVersionString),
            "version": .string(process.operatingSystemVersionString),
            "machine": .string(machineName()),
            "node": .string(process.hostName),
        ]
    }

    private static func machineName() -> String {
        #if arch(arm64)
        return "arm64"
        #elseif arch(x86_64)
        return "x86_64"
        #else
        return "unknown"
        #endif
    }
}

public enum GlobalConfiguration {
    public static var directory: String {
        if let configured = ProcessInfo.processInfo.environment["MSWEA_GLOBAL_CONFIG_DIR"], !configured.isEmpty { return configured }
        #if os(macOS)
        return NSHomeDirectory() + "/Library/Application Support/mini-swe-agent"
        #else
        let base = ProcessInfo.processInfo.environment["XDG_CONFIG_HOME"] ?? (NSHomeDirectory() + "/.config")
        return base + "/mini-swe-agent"
        #endif
    }

    public static var file: String { directory + "/.env" }

    public static func ensureDirectory() {
        try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
    }

    public static func loadDotEnv(path: String = file) -> [String: String] {
        ensureDirectory()
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return [:] }
        var values: [String: String] = [:]
        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("#"), let split = line.firstIndex(of: "=") else { continue }
            let key = String(line[..<split]).trimmingCharacters(in: .whitespaces)
            var value = String(line[line.index(after: split)...]).trimmingCharacters(in: .whitespaces)
            if value.count >= 2, (value.hasPrefix("\"") && value.hasSuffix("\"")) || (value.hasPrefix("'") && value.hasSuffix("'")) {
                value.removeFirst(); value.removeLast()
            }
            values[key] = value
            setenv(key, value, 0)
        }
        return values
    }

    public static func setKey(_ key: String, _ value: String, path: String = file) throws {
        ensureDirectory()
        var lines = (try? String(contentsOfFile: path, encoding: .utf8))?.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) ?? []
        let entry = "\(key)=\(value)"
        if let index = lines.firstIndex(where: { $0.hasPrefix(key + "=") }) { lines[index] = entry } else { lines.append(entry) }
        try lines.joined(separator: "\n").write(toFile: path, atomically: true, encoding: .utf8)
        setenv(key, value, 1)
    }

    public static func unsetKey(_ key: String, path: String = file) throws {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init).filter { !$0.hasPrefix(key + "=") }
        try lines.joined(separator: "\n").write(toFile: path, atomically: true, encoding: .utf8)
        unsetenv(key)
    }
}

@discardableResult
public func loadGlobalConfiguration() -> [String: String] {
    GlobalConfiguration.loadDotEnv()
}
