// Copyright (c) 2025 Kilian A. Lieret and Carlos E. Jimenez
// Copyright (c) 2026 Jeongcheol Kim
// Licensed under the MIT License (SPDX-License-Identifier: MIT).

import Foundation
import SwiftSWEAgent

/// The `ai.mistral.vibe` extension that gates Vibe-specific plugin components.
public struct PluginExtension: Equatable, Sendable {
    public static let reservedNamespaces: Set<String> = ["file_system", "self", "process", "skill", "subagent", "vibe"]

    public var schemaVersion = 1
    public var displayName: String?
    public var toolNamespace: String?
    public var defaultEnabled = true
}

/// The Agent Plugins 1.0 manifest of one plugin package.
public struct PluginManifest: Equatable, Sendable {
    public static let schemaURL = "https://agent-plugins.org/schemas/1.0.0/plugin.schema.json"

    public var name: String
    public var version: String?
    public var description: String?
    public var author: String?
    public var license: String?
    public var keywords: [String]
    public var vibeExtension: PluginExtension?

    /// The name Vibe uses for the plugin's declared tools, defaulting to the plugin name with dots and hyphens replaced.
    public var toolNamespace: String {
        vibeExtension?.toolNamespace ?? PluginManifest.derivedNamespace(name)
    }

    public static func derivedNamespace(_ name: String) -> String {
        var namespace = ""
        for character in name {
            if character.isLetter || character.isNumber || character == "_" { namespace.append(character) } else { namespace.append("_") }
        }
        return namespace.isEmpty ? "plugin" : namespace
    }
}

public enum PluginManifestLoader {
    private static let knownFields: Set<String> = ["$schema", "name", "version", "description", "author", "homepage", "repository", "license", "keywords", "extensions"]
    private static let knownExtensionFields: Set<String> = ["schemaVersion", "displayName", "toolNamespace", "defaultEnabled", "toolOverrides"]

    /// Reads `plugin.json` from a plugin root. A returned manifest is always safe to load; fatal diagnostics mean it is not.
    public static func load(pluginRoot: String) -> (manifest: PluginManifest?, diagnostics: [PluginDiagnostic]) {
        let path = pluginRoot + "/plugin.json"
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else {
            return (nil, [.error(PluginDiagnosticCode.manifestInvalid, "plugin.json is missing or unreadable at \(path)")])
        }
        guard let parsed = try? JSONValue.parse(text), case .object(let object) = parsed else {
            return (nil, [.error(PluginDiagnosticCode.manifestInvalid, "plugin.json is not a JSON object")])
        }
        return decode(object)
    }

    public static func decode(_ object: JSONDict) -> (manifest: PluginManifest?, diagnostics: [PluginDiagnostic]) {
        guard object["$schema"]?.string == PluginManifest.schemaURL else {
            let found = object["$schema"]?.string ?? "none"
            return (nil, [.error(PluginDiagnosticCode.schemaVersionUnsupported, "unsupported $schema '\(found)'; expected \(PluginManifest.schemaURL)")])
        }
        guard let name = object["name"]?.string else {
            return (nil, [.error(PluginDiagnosticCode.manifestInvalid, "'name' is missing or is not a string")])
        }
        if let failure = validate(name: name) {
            return (nil, [.error(PluginDiagnosticCode.manifestInvalid, "invalid name '\(name)': \(failure)", plugin: name)])
        }
        var diagnostics: [PluginDiagnostic] = []
        for key in object.keys.sorted() where !knownFields.contains(key) {
            diagnostics.append(.warning(PluginDiagnosticCode.manifestUnknownField, "'\(key)' is not an Agent Plugins 1.0 field and is ignored", plugin: name))
        }
        var manifest = PluginManifest(
            name: name,
            version: object["version"]?.string,
            description: object["description"]?.string,
            author: object["author"]?.object?["name"]?.string,
            license: object["license"]?.string,
            keywords: object["keywords"]?.array?.compactMap(\.string) ?? [],
            vibeExtension: nil
        )
        let extensionResult = decodeExtension(object.dictValue("extensions")["ai.mistral.vibe"], plugin: name)
        manifest.vibeExtension = extensionResult.pluginExtension
        diagnostics += extensionResult.diagnostics
        guard manifest.toolNamespace.isEmpty == false, !PluginExtension.reservedNamespaces.contains(manifest.toolNamespace) else {
            diagnostics.append(.error(PluginDiagnosticCode.namespaceReserved, "tool namespace '\(manifest.toolNamespace)' is reserved", plugin: name))
            return (nil, diagnostics)
        }
        return (manifest, diagnostics)
    }

    private static func decodeExtension(_ value: JSONValue?, plugin: String) -> (pluginExtension: PluginExtension?, diagnostics: [PluginDiagnostic]) {
        guard let value else { return (nil, []) }
        guard case .object(let object) = value else {
            return (nil, [.warning(PluginDiagnosticCode.extensionUnknownField, "'ai.mistral.vibe' is not an object, so the extension is dropped", plugin: plugin)])
        }
        var diagnostics: [PluginDiagnostic] = []
        for key in object.keys.sorted() where !knownExtensionFields.contains(key) {
            diagnostics.append(.warning(PluginDiagnosticCode.extensionUnknownField, "'ai.mistral.vibe.\(key)' is not an extension field and is ignored", plugin: plugin))
        }
        var drop = false
        var schemaVersion = 1
        if let raw = object["schemaVersion"] {
            guard let value = raw.int else {
                diagnostics.append(.warning(PluginDiagnosticCode.extensionUnknownField, "'ai.mistral.vibe.schemaVersion' is not an integer, so the extension is dropped", plugin: plugin))
                return (nil, diagnostics)
            }
            schemaVersion = value
        }
        if let displayName = object["displayName"]?.string {
            if (1...100).contains(displayName.count) { } else {
                diagnostics.append(.warning(PluginDiagnosticCode.extensionUnknownField, "'ai.mistral.vibe.displayName' must be 1 to 100 characters, so the extension is dropped", plugin: plugin))
                drop = true
            }
        } else if object["displayName"] != nil {
            drop = true
            diagnostics.append(.warning(PluginDiagnosticCode.extensionUnknownField, "'ai.mistral.vibe.displayName' is not a string, so the extension is dropped", plugin: plugin))
        }
        if let raw = object["toolNamespace"], raw.string == nil {
            drop = true
            diagnostics.append(.warning(PluginDiagnosticCode.extensionUnknownField, "'ai.mistral.vibe.toolNamespace' is not a string, so the extension is dropped", plugin: plugin))
        }
        if let raw = object["defaultEnabled"], raw.bool == nil {
            drop = true
            diagnostics.append(.warning(PluginDiagnosticCode.extensionUnknownField, "'ai.mistral.vibe.defaultEnabled' is not a boolean, so the extension is dropped", plugin: plugin))
        }
        guard !drop else { return (nil, diagnostics) }
        return (pluginExtension: PluginExtension(
            schemaVersion: schemaVersion,
            displayName: object["displayName"]?.string,
            toolNamespace: object["toolNamespace"]?.string,
            defaultEnabled: object["defaultEnabled"]?.bool ?? true
        ), diagnostics)
    }

    /// Returns a failure description, or nil when the name is valid.
    private static func validate(name: String) -> String? {
        guard (1...64).contains(name.count) else { return "must be 1 to 64 characters" }
        guard !name.contains("--"), !name.contains("..") else { return "must not contain '--' or '..'" }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789.-")
        guard name.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return "allows only lowercase letters, digits, '.', and '-'" }
        guard let first = name.first, let last = name.last, first.isLetter || first.isNumber, last.isLetter || last.isNumber else {
            return "must start and end with a letter or digit"
        }
        return nil
    }
}
