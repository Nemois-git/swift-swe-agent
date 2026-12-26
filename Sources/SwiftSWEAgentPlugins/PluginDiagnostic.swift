// Copyright (c) 2025 Kilian A. Lieret and Carlos E. Jimenez
// Copyright (c) 2026 Jeongcheol Kim
// Licensed under the MIT License (SPDX-License-Identifier: MIT).

import Foundation

/// Diagnostic codes Vibe reports for the same conditions, so tooling reads both the same way.
public enum PluginDiagnosticCode {
    public static let manifestInvalid = "plugin.manifest.invalid"
    public static let schemaVersionUnsupported = "plugin.schema.version_unsupported"
    public static let formatUnrecognized = "plugin.compatibility.format_unrecognized"
    public static let foreignFormat = "plugin.compatibility.foreign_format_unsupported"
    public static let nameCollision = "plugin.name.collision"
    public static let namespaceReserved = "plugin.namespace.reserved"
    public static let namespaceCollision = "plugin.namespace.collision"
    public static let manifestUnknownField = "plugin.manifest.unknown_field"
    public static let extensionUnknownField = "plugin.extension.unknown_field"
    public static let hooksInvalid = "plugin.hooks.invalid"
    public static let componentUnsupported = "plugin.component.unsupported"
    public static let configUnreadable = "plugin.config.unreadable"
}

/// One problem found while loading plugins. Fatal diagnostics drop a plugin; the rest drop a single component.
public struct PluginDiagnostic: Equatable, Sendable, CustomStringConvertible {
    public enum Severity: String, Equatable, Sendable {
        case warning
        case error
    }

    public var code: String
    public var severity: Severity
    public var message: String
    public var plugin: String?

    public var isFatal: Bool { severity == .error }

    public var description: String {
        let subject = plugin.map { "\($0): " } ?? ""
        return "\(code): \(subject)\(message)"
    }

    public init(code: String, severity: Severity, message: String, plugin: String? = nil) {
        self.code = code
        self.severity = severity
        self.message = message
        self.plugin = plugin
    }

    public static func error(_ code: String, _ message: String, plugin: String? = nil) -> PluginDiagnostic {
        PluginDiagnostic(code: code, severity: .error, message: message, plugin: plugin)
    }

    public static func warning(_ code: String, _ message: String, plugin: String? = nil) -> PluginDiagnostic {
        PluginDiagnostic(code: code, severity: .warning, message: message, plugin: plugin)
    }
}
