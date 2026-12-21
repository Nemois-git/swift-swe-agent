// Copyright (c) 2025 Kilian A. Lieret and Carlos E. Jimenez
// Copyright (c) 2026 Jeongcheol Kim
// Licensed under the MIT License (SPDX-License-Identifier: MIT).

import Foundation
import SwiftSWEAgent

public struct CLIOptions {
    public var values: [String: String] = [:]
    public var repeated: [String: [String]] = [:]
    public var flags: Set<String> = []
    public var positional: [String] = []

    public init() {}

    public static func parse(_ arguments: [String], valueOptions: Set<String>, boolOptions: Set<String>, aliases: [String: String] = [:]) throws -> CLIOptions {
        var result = CLIOptions()
        var index = 0
        func canonical(_ option: String) -> String { aliases[option] ?? option }
        while index < arguments.count {
            let argument = arguments[index]
            if argument.hasPrefix("-") {
                let option = canonical(argument)
                if boolOptions.contains(option) {
                    result.flags.insert(option)
                    index += 1
                } else if valueOptions.contains(option) {
                    guard index + 1 < arguments.count else { throw MiniSWEError.missingConfiguration("Missing value for \(argument)") }
                    let value = arguments[index + 1]
                    if result.values[option] != nil {
                        result.repeated[option, default: [result.values[option]!]].append(value)
                    } else {
                        result.values[option] = value
                    }
                    index += 2
                } else if argument == "--" {
                    result.positional += arguments[(index + 1)...]
                    break
                } else {
                    throw MiniSWEError.missingConfiguration("Unknown option: \(argument)")
                }
            } else {
                result.positional.append(argument)
                index += 1
            }
        }
        for (key, value) in result.values where result.repeated[key] == nil {
            result.repeated[key] = [value]
        }
        return result
    }
}

public enum RuntimeConfiguration {
    public static func configureIfFirstTime() {
        guard ProcessInfo.processInfo.environment["MSWEA_CONFIGURED"] == nil else { return }
        guard isatty(STDIN_FILENO) != 0 else { return }
        print("swift-swe-agent is not configured yet.")
        setupWizard()
    }

    public static func setupWizard() {
        print("Enter your default model (blank to skip): ", terminator: "")
        if let model = readLine()?.trimmingCharacters(in: .whitespacesAndNewlines), !model.isEmpty {
            try? GlobalConfiguration.setKey("MSWEA_MODEL_NAME", model)
        }
        print("Enter your API key name, e.g. ANTHROPIC_API_KEY (blank to skip): ", terminator: "")
        if let key = readLine()?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty {
            print("Enter your API key value: ", terminator: "")
            if let value = readLine()?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty {
                try? GlobalConfiguration.setKey(key, value)
            }
        }
        try? GlobalConfiguration.setKey("MSWEA_CONFIGURED", "true")
        print("Config finished. Revisit it with `mini-extra config setup`.")
    }

    public static func mergedConfig(specs: [String], overrides: JSONDict) throws -> JSONDict {
        var configs: [JSONDict] = []
        for spec in specs { configs.append(try getConfigFromSpec(spec)) }
        configs.append(overrides)
        return Serializer.recursiveMerge(configs)
    }
}

public enum CLIError {
    public static func fail(_ error: Error) -> Never {
        FileHandle.standardError.write(Data((String(describing: error) + "\n").utf8))
        exit(1)
    }
}

public enum TrajectoryInspector {
    public static func load(_ path: String) throws -> JSONDict {
        guard case .object(let object) = try JSONValue.parse(String(contentsOfFile: path, encoding: .utf8)) else {
            throw MiniSWEError.invalidJSON("Trajectory is not a JSON object")
        }
        return object
    }

    public static func summary(_ trajectory: JSONDict) -> String {
        let info = trajectory["info"]?.object ?? [:]
        let messages = trajectory["messages"]?.array ?? []
        let exitStatus = info["exit_status"]?.string ?? ""
        let submission = info["submission"]?.string ?? ""
        let cost = jsonPath(info, "model_stats", "instance_cost")?.double ?? 0
        let calls = jsonPath(info, "model_stats", "api_calls")?.int ?? 0
        return "exit_status: \(exitStatus)\nsteps: \(calls)\ncost: $\(String(format: "%.4f", cost))\nmessages: \(messages.count)\nsubmission:\n\(submission)"
    }

    public static func run(paths: [String]) throws {
        guard !paths.isEmpty else { throw MiniSWEError.missingConfiguration("inspect requires at least one trajectory path") }
        for path in paths {
            print("== \(path) ==")
            print(try summary(load(path)))
        }
    }
}
