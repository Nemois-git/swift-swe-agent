// Copyright (c) 2025 Kilian A. Lieret and Carlos E. Jimenez
// Copyright (c) 2026 Jeongcheol Kim
// Licensed under the MIT License (SPDX-License-Identifier: MIT).

import Foundation
import SwiftSWEAgent

/// The plugins and hooks one run should apply, resolved from the project and user scopes.
public struct PluginRuntime: Sendable {
    public let discovery: PluginDiscoveryResult
    public let dispatcher: HookChain?

    public init(
        projectDirectory: String? = nil,
        home: String? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        cwd: String? = nil,
        enabled: Bool = true
    ) {
        let directory = projectDirectory ?? FileManager.default.currentDirectoryPath
        discovery = PluginDiscovery.discover(projectDirectory: directory, home: home, environment: environment)
        dispatcher = enabled && !discovery.hooks.isEmpty ? HookChain(hooks: discovery.hooks, cwd: cwd ?? directory) : nil
    }

    public var diagnostics: [PluginDiagnostic] { discovery.diagnostics }

    /// A stable, line-oriented summary for terminals and tests.
    public func lines() -> [String] {
        var lines: [String] = []
        let enabled = discovery.enabledPlugins.count
        lines.append("plugins: \(discovery.plugins.count) (\(enabled) enabled)")
        for plugin in discovery.plugins {
            var parts = ["  \(plugin.scope.rawValue)", plugin.name]
            if let version = plugin.manifest.version { parts.append(version) }
            if !plugin.isEnabled { parts.append("disabled") }
            if !plugin.unsupportedComponents.isEmpty { parts.append("unsupported=" + plugin.unsupportedComponents.joined(separator: ",")) }
            parts.append("hooks=" + String(plugin.hooks.count))
            lines.append(parts.joined(separator: "  "))
        }
        lines.append("hooks: \(discovery.hooks.count)")
        for hook in discovery.hooks {
            lines.append("  \(hook.origin)  \(hook.name)  \(hook.event.rawValue)  match=\(hook.match)")
        }
        for diagnostic in diagnosticLines() { lines.append(diagnostic) }
        return lines
    }

    public func diagnosticLines() -> [String] {
        let diagnostics = discovery.plugins.flatMap(\.diagnostics) + discovery.diagnostics
        var seen: Set<String> = []
        return diagnostics.compactMap { diagnostic in
            guard seen.insert(diagnostic.description).inserted else { return nil }
            return "diagnostic \(diagnostic.severity.rawValue): \(diagnostic.description)"
        }
    }
}
