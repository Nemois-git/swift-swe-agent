// Copyright (c) 2025 Kilian A. Lieret and Carlos E. Jimenez
// Copyright (c) 2026 Jeongcheol Kim
// Licensed under the MIT License (SPDX-License-Identifier: MIT).

import Foundation
import SwiftSWEAgent

public enum PluginScope: String, Sendable {
    case project
    case user
}

/// One plugin package found on disk, with the components this package can honour.
public struct ResolvedPlugin: Sendable {
    public var manifest: PluginManifest
    public var root: String
    public var scope: PluginScope
    public var hooks: [HookDefinition]
    public var unsupportedComponents: [String]
    public var diagnostics: [PluginDiagnostic]
    public var isEnabled: Bool

    public var name: String { manifest.name }
    public var displayName: String { manifest.vibeExtension?.displayName ?? manifest.name }
}

public struct PluginDiscoveryResult: Sendable {
    public var plugins: [ResolvedPlugin]
    public var hooks: [HookDefinition]
    public var diagnostics: [PluginDiagnostic]

    public var enabledPlugins: [ResolvedPlugin] { plugins.filter(\.isEnabled) }
}

/// Finds Vibe plugins in the project and user scopes and turns their hook declarations into runnable hooks.
public enum PluginDiscovery {
    public static func vibeHome(environment: [String: String] = ProcessInfo.processInfo.environment) -> String {
        if let configured = environment["VIBE_HOME"], !configured.isEmpty { return configured }
        return NSHomeDirectory() + "/.vibe"
    }

    public static func discover(
        projectDirectory: String? = nil,
        home: String? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> PluginDiscoveryResult {
        let home = home ?? vibeHome(environment: environment)
        let project = projectDirectory ?? FileManager.default.currentDirectoryPath
        var diagnostics: [PluginDiagnostic] = []
        let policy = enablementPolicy(projectDirectory: project, home: home, environment: environment, diagnostics: &diagnostics)

        var plugins: [ResolvedPlugin] = []
        for (scope, root) in [(PluginScope.project, project + "/.vibe/plugins"), (PluginScope.user, home + "/plugins")] {
            for directory in subdirectories(of: root) {
                let result = load(root: directory, scope: scope, home: home, policy: policy)
                diagnostics += result.diagnostics
                if let plugin = result.plugin { plugins.append(plugin) }
            }
        }

        var seenNames: Set<String> = []
        var seenNamespaces: Set<String> = []
        var unique: [ResolvedPlugin] = []
        for plugin in plugins {
            guard seenNames.insert(plugin.name).inserted else { continue }
            guard seenNamespaces.insert(plugin.manifest.toolNamespace).inserted else {
                diagnostics.append(.error(PluginDiagnosticCode.namespaceCollision, "tool namespace '\(plugin.manifest.toolNamespace)' is already claimed by another plugin", plugin: plugin.name))
                continue
            }
            unique.append(plugin)
        }

        var hooks = unique.filter(\.isEnabled).flatMap(\.hooks)
        hooks += plainHooks(projectDirectory: project, home: home, diagnostics: &diagnostics)
        let ordered = hooks.enumerated()
            .sorted { ($0.element.origin, $0.offset) < ($1.element.origin, $1.offset) }
            .map(\.element)
        return PluginDiscoveryResult(
            plugins: unique,
            hooks: ordered,
            diagnostics: diagnostics
        )
    }

    /// The data folder Vibe gives a plugin: one per install path, kept between sessions.
    public static func dataDirectory(forPluginRoot root: String, home: String) -> String {
        var hash: UInt64 = 14695981039346656037
        for byte in root.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 1099511628211
        }
        let suffix = String(hash, radix: 16)
        let name = root.split(separator: "/").last.map(String.init) ?? "plugin"
        return home + "/plugin-data/" + name + "-" + suffix
    }

    private static func load(root: String, scope: PluginScope, home: String, policy: [String: Bool]) -> (plugin: ResolvedPlugin?, diagnostics: [PluginDiagnostic]) {
        let loaded = PluginManifestLoader.load(pluginRoot: root)
        guard let manifest = loaded.manifest else {
            if let marker = foreignFormatMarker(root: root) {
                return (nil, [.warning(PluginDiagnosticCode.foreignFormat, "\(marker) plugin found; this package reads Agent Plugins 1.0 plugins only")])
            }
            return (nil, loaded.diagnostics)
        }
        var diagnostics = loaded.diagnostics
        let dataDirectory = dataDirectory(forPluginRoot: root, home: home)
        let hookResult = HookConfiguration.load(
            path: root + "/ai.mistral.vibe/hooks.toml",
            origin: scope == .project ? .projectPlugin : .userPlugin,
            plugin: manifest.name,
            workingDirectory: root,
            environment: ["PLUGIN_ROOT": root, "PLUGIN_DATA": dataDirectory]
        )
        diagnostics += hookResult.diagnostics
        var unsupported: [String] = []
        for (component, path) in [
            ("skills", "/skills"),
            ("mcp", "/mcp.json"),
            ("libraries", "/libraries.json"),
            ("connectors", "/connectors.json"),
            ("knowledge", "/ai.mistral.vibe/knowledge"),
            ("agents", "/ai.mistral.vibe/agents"),
        ] where FileManager.default.fileExists(atPath: root + path) {
            unsupported.append(component)
            diagnostics.append(.warning(PluginDiagnosticCode.componentUnsupported, "'\(component)' is declared by this plugin but this package does not run it", plugin: manifest.name))
        }
        let isEnabled = policy[manifest.name] ?? manifest.vibeExtension?.defaultEnabled ?? true
        return (ResolvedPlugin(
            manifest: manifest,
            root: root,
            scope: scope,
            hooks: hookResult.hooks,
            unsupportedComponents: unsupported,
            diagnostics: diagnostics,
            isEnabled: isEnabled
        ), diagnostics)
    }

    private static func subdirectories(of root: String) -> [String] {
        guard let entries = try? FileManager.default.contentsOfDirectory(atPath: root) else { return [] }
        return entries.sorted().map { root + "/" + $0 }.filter { isDirectory($0) }
    }

    private static func isDirectory(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) else { return false }
        return isDirectory.boolValue
    }

    private static func foreignFormatMarker(root: String) -> String? {
        for (marker, name) in [
            ("/.claude-plugin/plugin.json", "Claude Code"),
            ("/.codex-plugin/plugin.json", "Codex"),
            ("/kimi.plugin.json", "Kimi Code"),
            ("/.kimi-plugin/plugin.json", "Kimi Code"),
            ("/.opencode", "OpenCode"),
        ] where FileManager.default.fileExists(atPath: root + marker) {
            return name
        }
        return nil
    }

    /// Reads `enabled_plugins` and `disabled_plugins` the way Vibe layers them: each layer decides for the plugins it
    /// names, `disabled` wins inside one layer, and the project layer overrides the user layer.
    private static func enablementPolicy(projectDirectory: String, home: String, environment: [String: String], diagnostics: inout [PluginDiagnostic]) -> [String: Bool] {
        var policy: [String: Bool] = [:]
        for path in [home + "/config.toml", projectDirectory + "/.vibe/config.toml"] {
            guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { continue }
            guard let document = try? TOML.parse(text) else {
                diagnostics.append(.warning(PluginDiagnosticCode.configUnreadable, "\(path) uses TOML this package cannot read, so its plugin enablement is ignored"))
                continue
            }
            var layer: [String: Bool] = [:]
            for name in document["enabled_plugins"]?.array?.compactMap(\.string) ?? [] { layer[name] = true }
            for name in document["disabled_plugins"]?.array?.compactMap(\.string) ?? [] { layer[name] = false }
            policy.merge(layer) { _, project in project }
        }
        return policy
    }

    private static func plainHooks(projectDirectory: String, home: String, diagnostics: inout [PluginDiagnostic]) -> [HookDefinition] {
        var hooks: [HookDefinition] = []
        var sources: [(String, HookOrigin)] = [(projectDirectory + "/.vibe/hooks.toml", .projectFile), (home + "/hooks.toml", .userFile)]
        #if os(macOS)
        sources.insert(("/Library/Application Support/MistralVibe/hooks.toml", .managed), at: 0)
        #elseif os(Linux)
        sources.insert(("/etc/mistral-vibe/hooks.toml", .managed), at: 0)
        #endif
        var seen: Set<String> = []
        for (path, origin) in sources {
            let result = HookConfiguration.load(path: path, origin: origin, workingDirectory: FileManager.default.currentDirectoryPath)
            diagnostics += result.diagnostics
            for hook in result.hooks {
                guard seen.insert(hook.name).inserted else {
                    diagnostics.append(.warning(PluginDiagnosticCode.hooksInvalid, "\(path) repeats the hook name '\(hook.name)' from an earlier file; the first one wins"))
                    continue
                }
                hooks.append(hook)
            }
        }
        return hooks
    }
}
