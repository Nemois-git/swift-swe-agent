// Copyright (c) 2025 Kilian A. Lieret and Carlos E. Jimenez
// Copyright (c) 2026 Jeongcheol Kim
// Licensed under the MIT License (SPDX-License-Identifier: MIT).

import Foundation

/// Lifecycle events Observable by hooks. Raw values match the Mistral Vibe hook protocol.
public enum HookEvent: String, CaseIterable, Sendable {
    case preAgent = "pre_agent"
    case preLLM = "pre_llm"
    case postLLM = "post_llm"
    case postAgent = "post_agent"
    case preTool = "pre_tool"
    case postTool = "post_tool"
    case notification
    case sessionStart = "session_start"
    case sessionEnd = "session_end"

    /// Whether `strict` may be set on a hook of this type.
    public var allowsStrict: Bool {
        switch self {
        case .preAgent, .preLLM, .postLLM, .preTool, .postTool: return true
        case .postAgent, .notification, .sessionStart, .sessionEnd: return false
        }
    }
}

/// One lifecycle event offered to a `HookDispatcher`, carrying only the fields the event needs.
public struct HookRequest: Sendable {
    public var event: HookEvent
    public var sessionID: String
    public var transcriptPath: String?
    public var agentName: String?
    public var prompt: String?
    public var model: String?
    public var responseText: String?
    public var finishReason: String?
    public var toolName: String?
    public var toolCallID: String?
    public var toolInput: JSONDict?
    public var toolStatus: String?
    public var toolOutput: JSONDict?
    public var toolError: String?
    public var durationMilliseconds = 0
    public var notificationType: String?
    public var message: String?
    public var source: String?
    public var reason: String?

    public init(event: HookEvent, sessionID: String, transcriptPath: String? = nil) {
        self.event = event
        self.sessionID = sessionID
        self.transcriptPath = transcriptPath
    }
}

/// The merged effect of one event's hook chain. A denied result blocks or rewrites the gated action.
public struct HookOutcome: Sendable {
    public var denied = false
    public var reason = ""
    public var systemMessage: String?
    public var prompt: String?
    public var toolInput: JSONDict?
    public var additionalContext: String?
    public var hideMessage = false

    public init() {}

    public static let allowed = HookOutcome()
}

/// Applies lifecycle hooks to an agent run. Implementations fail open, so a broken hook never strands a turn.
public protocol HookDispatcher {
    func dispatch(_ request: HookRequest) -> HookOutcome
}
