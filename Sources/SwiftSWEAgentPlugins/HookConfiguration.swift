// Copyright (c) 2025 Kilian A. Lieret and Carlos E. Jimenez
// Copyright (c) 2026 Jeongcheol Kim
// Licensed under the MIT License (SPDX-License-Identifier: MIT).

import Foundation
import SwiftSWEAgent

/// Where a hook was declared. Hooks of one event run in ascending order, as Vibe orders them.
public enum HookOrigin: Int, Comparable, Sendable {
    case managed = 0
    case projectFile = 1
    case projectPlugin = 2
    case userFile = 3
    case userPlugin = 4

    public static func < (lhs: HookOrigin, rhs: HookOrigin) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// One hook entry from a `hooks.toml` file, ready to run.
public struct HookDefinition: Sendable {
    public var name: String
    public var event: HookEvent
    public var command: String
    public var match: String
    public var strict: Bool
    public var timeout: TimeInterval
    public var description: String?
    public var origin: HookOrigin
    public var workingDirectory: String
    public var environment: [String: String]

    public init(
        name: String,
        event: HookEvent,
        command: String,
        match: String = "*",
        strict: Bool = false,
        timeout: TimeInterval = HookConfiguration.defaultTimeout,
        description: String? = nil,
        origin: HookOrigin = .userFile,
        workingDirectory: String = "",
        environment: [String: String] = [:]
    ) {
        self.name = name
        self.event = event
        self.command = command
        self.match = match
        self.strict = strict
        self.timeout = timeout
        self.description = description
        self.origin = origin
        self.workingDirectory = workingDirectory
        self.environment = environment
    }
}

public enum HookConfiguration {
    public static let defaultTimeout: TimeInterval = 60
    public static let maximumPluginHooks = 128
    public static let maximumPluginFileBytes = 64 * 1024

    /// Reads the hook entries of one file. `plugin` names the plugin for runtime prefixes and diagnostics.
    public static func load(
        path: String,
        origin: HookOrigin,
        plugin: String? = nil,
        workingDirectory: String,
        environment: [String: String] = [:]
    ) -> (hooks: [HookDefinition], diagnostics: [PluginDiagnostic]) {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path) else { return ([], []) }
        let size = (attributes[.size] as? NSNumber)?.intValue ?? 0
        if plugin != nil, size > maximumPluginFileBytes {
            return ([], [.warning(PluginDiagnosticCode.hooksInvalid, "hooks.toml is larger than \(maximumPluginFileBytes) bytes, so every hook is skipped", plugin: plugin)])
        }
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else {
            return ([], [.warning(PluginDiagnosticCode.hooksInvalid, "hooks.toml is unreadable, so every hook is skipped", plugin: plugin)])
        }
        return parse(text: text, origin: origin, plugin: plugin, path: path, workingDirectory: workingDirectory, environment: environment)
    }

    public static func parse(
        text: String,
        origin: HookOrigin,
        plugin: String? = nil,
        path: String = "hooks.toml",
        workingDirectory: String,
        environment: [String: String] = [:]
    ) -> (hooks: [HookDefinition], diagnostics: [PluginDiagnostic]) {
        let document: JSONDict
        do {
            document = try TOML.parse(text)
        } catch {
            return ([], [.warning(PluginDiagnosticCode.hooksInvalid, "\(path) is not valid TOML, so every hook is skipped: \(error)", plugin: plugin)])
        }
        let entries: [JSONValue]
        switch document["hooks"] {
        case .none: return ([], [])
        case .array(let array): entries = array
        case .some: return ([], [.warning(PluginDiagnosticCode.hooksInvalid, "\(path) defines 'hooks' as a value instead of a table list, so every hook is skipped", plugin: plugin)])
        }
        if plugin != nil, entries.count > maximumPluginHooks {
            return ([], [.warning(PluginDiagnosticCode.hooksInvalid, "\(path) declares \(entries.count) hooks, more than the \(maximumPluginHooks) allowed", plugin: plugin)])
        }
        var hooks: [HookDefinition] = []
        var diagnostics: [PluginDiagnostic] = []
        var seen: Set<String> = []
        for entry in entries {
            guard case .object(let object) = entry else {
                diagnostics.append(.warning(PluginDiagnosticCode.hooksInvalid, "\(path) has a hook entry that is not a table", plugin: plugin))
                continue
            }
            let result = decode(object, path: path, plugin: plugin, origin: origin, workingDirectory: workingDirectory, environment: environment)
            if let hook = result.hook {
                let runtimeName = plugin.map { "\($0):\(hook.name)" } ?? hook.name
                guard seen.insert(runtimeName).inserted else {
                    diagnostics.append(.warning(PluginDiagnosticCode.hooksInvalid, "\(path) declares the hook name '\(hook.name)' twice; the first one wins", plugin: plugin))
                    continue
                }
                var hook = hook
                hook.name = runtimeName
                hooks.append(hook)
            }
            if let diagnostic = result.diagnostic { diagnostics.append(diagnostic) }
        }
        return (hooks, diagnostics)
    }

    private static func decode(
        _ object: JSONDict,
        path: String,
        plugin: String?,
        origin: HookOrigin,
        workingDirectory: String,
        environment: [String: String]
    ) -> (hook: HookDefinition?, diagnostic: PluginDiagnostic?) {
        func invalid(_ message: String) -> (HookDefinition?, PluginDiagnostic) {
            (nil, .warning(PluginDiagnosticCode.hooksInvalid, "\(path): \(message)", plugin: plugin))
        }
        guard let name = object["name"]?.string, !name.trimmingCharacters(in: .whitespaces).isEmpty else {
            return invalid("a hook is missing 'name'")
        }
        guard let rawType = object["type"]?.string else {
            return invalid("hook '\(name)' is missing 'type'")
        }
        guard let event = HookEvent(rawValue: rawType) else {
            return invalid("hook '\(name)' has unknown type '\(rawType)'")
        }
        guard let command = object["command"]?.string, !command.trimmingCharacters(in: .whitespaces).isEmpty else {
            return invalid("hook '\(name)' is missing 'command'")
        }
        let strict = object["strict"]?.bool ?? false
        if strict && !event.allowsStrict {
            return invalid("hook '\(name)' of type '\(rawType)' cannot set 'strict'")
        }
        let timeout = object["timeout"]?.double ?? object["timeout"]?.int.map(Double.init) ?? defaultTimeout
        guard timeout > 0 else {
            return invalid("hook '\(name)' must have a positive 'timeout'")
        }
        return (HookDefinition(
            name: name,
            event: event,
            command: command,
            match: object["match"]?.string ?? "*",
            strict: strict,
            timeout: timeout,
            description: object["description"]?.string,
            origin: origin,
            workingDirectory: workingDirectory,
            environment: environment
        ), nil)
    }
}
