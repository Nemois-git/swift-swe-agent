import Foundation
import Yams

public protocol Model {
    func query(messages: [JSONDict]) throws -> JSONDict
    func formatMessage(_ fields: JSONDict) -> JSONDict
    func formatObservationMessages(message: JSONDict, outputs: [JSONDict], templateVars: JSONDict?) throws -> [JSONDict]
    func templateVars() -> JSONDict
    func serialize() -> JSONDict
    var modelName: String { get }
}

public protocol ExecutionEnvironment {
    func execute(action: JSONDict, cwd: String, timeout: Int?) throws -> JSONDict
    func templateVars() -> JSONDict
    func serialize() -> JSONDict
    func cleanup()
}

extension ExecutionEnvironment {
    public func execute(action: JSONDict) throws -> JSONDict {
        try execute(action: action, cwd: "", timeout: nil)
    }
    public func cleanup() {}
}

public enum YAMLLoader {
    public static func loadFile(_ path: String) throws -> JSONDict {
        let text = try String(contentsOfFile: path, encoding: .utf8)
        return try load(text)
    }

    public static func load(_ text: String) throws -> JSONDict {
        guard let loaded = try Yams.load(yaml: text), let object = jsonValue(from: loaded).object else {
            throw MiniSWEError.invalidJSON("YAML document is not an object")
        }
        return object
    }

    public static func jsonValue(from value: Any?) -> JSONValue {
        guard let value else { return .null }
        if value is NSNull { return .null }
        if let value = value as? Bool { return .bool(value) }
        if let value = value as? Int { return .int(value) }
        if let value = value as? Int64 { return .int(Int(value)) }
        if let value = value as? Double { return .double(value) }
        if let value = value as? Float { return .double(Double(value)) }
        if let value = value as? String { return .string(value) }
        if let value = value as? [Any] { return .array(value.map { jsonValue(from: $0) }) }
        if let value = value as? [String: Any] {
            return .object(value.mapValues { jsonValue(from: $0) })
        }
        if let value = value as? [AnyHashable: Any] {
            var object: JSONDict = [:]
            for (key, item) in value { object[String(describing: key)] = jsonValue(from: item) }
            return .object(object)
        }
        return .string(String(describing: value))
    }
}

public enum ConfigurationResolver {
    public static var builtinConfigDirectory: String? {
        Bundle.module.resourceURL?.appendingPathComponent("config").path
    }

    public static func configPath(_ spec: String) throws -> String {
        var spec = spec
        if !spec.hasSuffix(".yaml") { spec += ".yaml" }
        var candidates = [spec]
        let configDir = ProcessInfo.processInfo.environment["MSWEA_CONFIG_DIR"] ?? "."
        candidates.append(configDir + "/" + spec)
        if let builtin = builtinConfigDirectory {
            candidates.append(builtin + "/" + spec)
            candidates.append(builtin + "/extra/" + spec)
            candidates.append(builtin + "/benchmarks/" + spec)
        }
        for candidate in candidates where FileManager.default.fileExists(atPath: candidate) {
            return candidate
        }
        throw MiniSWEError.missingConfiguration("Could not find config file for \(spec) (tried: \(candidates))")
    }

    public static func keyValueSpecToNestedDict(_ spec: String) throws -> JSONDict {
        guard let equals = spec.firstIndex(of: "=") else { throw MiniSWEError.missingConfiguration("Invalid key-value config spec") }
        let key = String(spec[..<equals])
        let rawValue = String(spec[spec.index(after: equals)...])
        let value = (try? JSONValue.parse(rawValue)) ?? .string(rawValue)
        let keys = key.split(separator: ".").map(String.init)
        if keys.contains(where: \.isEmpty) { throw MiniSWEError.missingConfiguration("Invalid config spec '\(spec)': empty config key") }
        var result: JSONDict = [:]
        var currentPath: [String] = []
        for key in keys.dropLast() {
            currentPath.append(key)
            setNested(&result, path: currentPath, value: .object([:]))
        }
        setNested(&result, path: keys, value: value)
        return result
    }

    private static func setNested(_ object: inout JSONDict, path: [String], value: JSONValue) {
        guard let first = path.first else { return }
        if path.count == 1 {
            if case .object(let existing)? = object[first], case .object(let incoming) = value {
                object[first] = .object(recursiveMerge(existing, incoming))
            } else if object[first] == nil || value != .object([:]) {
                object[first] = value
            }
            return
        }
        var nested = object[first]?.object ?? [:]
        setNested(&nested, path: Array(path.dropFirst()), value: value)
        object[first] = .object(nested)
    }

    public static func configFromSpec(_ spec: String) throws -> JSONDict {
        if spec.contains("=") { return try keyValueSpecToNestedDict(spec) }
        return try YAMLLoader.loadFile(configPath(spec))
    }
}

public func getConfigFromSpec(_ spec: String) throws -> JSONDict {
    try ConfigurationResolver.configFromSpec(spec)
}

extension JSONDict {
    public func stringValue(_ key: String, default defaultValue: String = "") -> String {
        self[key]?.string ?? defaultValue
    }
    public func intValue(_ key: String, default defaultValue: Int = 0) -> Int {
        self[key]?.int ?? defaultValue
    }
    public func doubleValue(_ key: String, default defaultValue: Double = 0) -> Double {
        self[key]?.double ?? defaultValue
    }
    public func boolValue(_ key: String, default defaultValue: Bool = false) -> Bool {
        self[key]?.bool ?? defaultValue
    }
    public func dictValue(_ key: String) -> JSONDict {
        self[key]?.object ?? [:]
    }
    public func arrayValue(_ key: String) -> [JSONValue] {
        self[key]?.array ?? []
    }
    public func stringArrayValue(_ key: String) -> [String] {
        arrayValue(key).compactMap(\.string)
    }
}
