// Copyright (c) 2025 Kilian A. Lieret and Carlos E. Jimenez
// Copyright (c) 2026 Jeongcheol Kim
// Licensed under the MIT License (SPDX-License-Identifier: MIT).

import Foundation
import SwiftSWEAgent

/// Runs the configured hooks in Vibe's order and merges their decisions into one outcome.
public struct HookChain: HookDispatcher, Sendable {
    public let hooks: [HookDefinition]
    private let cwd: String

    public init(hooks: [HookDefinition], cwd: String = FileManager.default.currentDirectoryPath) {
        self.hooks = hooks.enumerated()
            .sorted { ($0.element.origin, $0.offset) < ($1.element.origin, $1.offset) }
            .map(\.element)
        self.cwd = cwd
    }

    public func dispatch(_ request: HookRequest) -> HookOutcome {
        var outcome = HookOutcome()
        var current = request
        for hook in hooks where hook.event == request.event && matches(hook, request: request) {
            if hook.event == .notification || hook.event == .sessionEnd {
                let payload = payload(for: request)
                let hook = hook
                DispatchQueue.global().async { _ = try? HookProcess.run(command: hook.command, payload: payload, cwd: hook.workingDirectory.isEmpty ? cwd : hook.workingDirectory, environment: hook.environment, timeout: hook.timeout) }
                continue
            }
            guard let response = run(hook, request: current) else { continue }
            switch response {
            case .failure(let message):
                if hook.strict {
                    outcome.denied = true
                    outcome.reason = message
                    return outcome
                }
                logger.warning("hook '\(hook.name)' failed: \(message)")
            case .pass:
                continue
            case .structured(let object):
                let denied = object["decision"]?.string == "deny"
                var reason = object["reason"]?.string ?? ""
                let specific = object.dictValue("hook_specific_output")
                if let systemMessage = object["system_message"]?.string, !systemMessage.isEmpty {
                    outcome.systemMessage = [outcome.systemMessage, systemMessage].compactMap { $0 }.joined(separator: "\n")
                }
                if hook.event == .postTool {
                    current.toolOutput = current.toolOutput ?? [:]
                    var text = current.toolOutput?["output"]?.string ?? ""
                    if denied { text = reason }
                    if let context = specific["additional_context"]?.string, !context.isEmpty {
                        text += (text.isEmpty ? "" : "\n") + context
                    }
                    current.toolOutput?["output"] = .string(text)
                    outcome.denied = true
                    outcome.reason = text
                    continue
                }
                if let prompt = specific["prompt"]?.string {
                    current.prompt = prompt
                    outcome.prompt = prompt
                }
                if let toolInput = specific["tool_input"]?.object {
                    current.toolInput = toolInput
                    outcome.toolInput = toolInput
                }
                if let context = specific["additional_context"]?.string, !context.isEmpty {
                    outcome.additionalContext = [outcome.additionalContext, context].compactMap { $0 }.joined(separator: "\n")
                }
                if specific["hide_message"]?.bool == true { outcome.hideMessage = true }
                if denied {
                    if reason.isEmpty { reason = outcome.systemMessage ?? "" }
                    outcome.denied = true
                    outcome.reason = reason
                    return outcome
                }
            }
        }
        return outcome
    }

    private func matches(_ hook: HookDefinition, request: HookRequest) -> Bool {
        switch request.event {
        case .preTool, .postTool:
            return HookMatcher.matches(pattern: hook.match, name: request.toolName ?? "")
        case .notification:
            return HookMatcher.matches(pattern: hook.match, name: request.notificationType ?? "")
        case .sessionStart:
            return HookMatcher.matches(pattern: hook.match, name: request.source ?? "")
        case .sessionEnd:
            return HookMatcher.matches(pattern: hook.match, name: request.reason ?? "")
        case .preAgent, .preLLM, .postLLM, .postAgent:
            return HookMatcher.matches(pattern: hook.match, name: request.agentName ?? "")
        }
    }

    private enum Response {
        case pass
        case structured(JSONDict)
        case failure(String)
    }

    private func run(_ hook: HookDefinition, request: HookRequest) -> Response? {
        let result: HookProcessResult
        do {
            result = try HookProcess.run(
                command: hook.command,
                payload: payload(for: request),
                cwd: hook.workingDirectory.isEmpty ? cwd : hook.workingDirectory,
                environment: hook.environment,
                timeout: hook.timeout
            )
        } catch {
            return .failure(String(describing: error))
        }
        let stderr = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        let stdout = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        if result.timedOut {
            return .failure(stderr.isEmpty ? "timed out after \(Int(hook.timeout)) seconds" : stderr)
        }
        guard result.returncode == 0 else {
            return .failure(stderr.isEmpty ? (stdout.isEmpty ? "exited with code \(result.returncode)" : stdout) : stderr)
        }
        guard !stdout.isEmpty else { return .pass }
        guard let parsed = try? JSONValue.parse(stdout), case .object(let object) = parsed else {
            return .failure("printed output that is not a JSON object")
        }
        return .structured(object)
    }

    private func payload(for request: HookRequest) -> String {
        var object: JSONDict = [
            "hook_event_name": .string(request.event.rawValue),
            "session_id": .string(request.sessionID),
            "parent_session_id": .null,
            "transcript_path": request.transcriptPath.map(JSONValue.string) ?? .null,
            "cwd": .string(cwd),
        ]
        func put(_ key: String, _ value: String?) {
            if let value { object[key] = .string(value) }
        }
        put("agent_name", request.agentName)
        put("prompt", request.prompt)
        put("model", request.model)
        put("response_text", request.responseText)
        put("finish_reason", request.finishReason)
        put("tool_name", request.toolName)
        put("tool_call_id", request.toolCallID)
        put("tool_status", request.toolStatus)
        put("tool_error", request.toolError)
        put("notification_type", request.notificationType)
        put("message", request.message)
        put("source", request.source)
        put("reason", request.reason)
        if let toolInput = request.toolInput { object["tool_input"] = .object(toolInput) }
        if let toolOutput = request.toolOutput {
            object["tool_output"] = .object(toolOutput)
            object["tool_output_text"] = .string(toolOutput["output"]?.string ?? "")
        }
        if request.durationMilliseconds > 0 { object["duration_ms"] = .int(request.durationMilliseconds) }
        return (try? JSONValue.object(object).jsonString(pretty: false)) ?? "{}"
    }
}
