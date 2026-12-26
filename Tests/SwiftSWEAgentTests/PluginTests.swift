// Copyright (c) 2025 Kilian A. Lieret and Carlos E. Jimenez
// Copyright (c) 2026 Jeongcheol Kim
// Licensed under the MIT License (SPDX-License-Identifier: MIT).

import Testing
import Foundation
@testable import SwiftSWEAgent
import SwiftSWEAgentProviders
import SwiftSWEAgentTools
import SwiftSWEAgentEnvironments
import SwiftSWEAgentPlugins

@Suite(.serialized)
struct PluginTests {
    private func temporaryDirectory() -> String {
        let path = NSTemporaryDirectory() + "mswea-plugin-" + UUID().uuidString
        try? FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        return path
    }

    private func write(_ contents: String, to path: String) throws {
        try FileManager.default.createDirectory(atPath: URL(fileURLWithPath: path).deletingLastPathComponent().path, withIntermediateDirectories: true)
        try contents.write(toFile: path, atomically: true, encoding: .utf8)
    }

    private func installPlugin(at root: String, name: String, hooks: String? = nil, extraFiles: [String] = []) throws {
        try write(#"{"$schema": "\#(PluginManifest.schemaURL)", "name": "\#(name)", "version": "1.0.0"}"#, to: root + "/plugin.json")
        if let hooks { try write(hooks, to: root + "/ai.mistral.vibe/hooks.toml") }
        for file in extraFiles { try write("stub", to: root + file) }
    }

    private func hooksFile(_ name: String, type: String = "pre_tool", command: String = "exit 0", extra: String = "") -> String {
        """
        [[hooks]]
        name = "\(name)"
        type = "\(type)"
        command = "\(command)"
        \(extra)
        """
    }

    private func hook(_ name: String, _ event: HookEvent, command: String, match: String = "*", strict: Bool = false) -> HookDefinition {
        HookDefinition(name: name, event: event, command: command, match: match, strict: strict)
    }

    private func agentConfig() -> JSONDict {
        ["system_template": "system", "instance_template": "task {{task}}", "step_limit": 0, "cost_limit": 0]
    }

    private func observations(_ agent: DefaultAgent) -> [String] {
        agent.messages.filter { $0["role"]?.string == "user" }.compactMap { $0["content"]?.string }
    }

    // MARK: - TOML

    @Test
    func testTOMLReadsVibeHookFilesAndConfigLayers() throws {
        let document = try TOML.parse("""
        # leading comment
        enabled_plugins = ["one", "two"]
        [tools.bash]
        permission = "ask"

        [[hooks]]
        name = "deny-rm"
        type = "pre_tool"
        strict = true
        timeout = 1.5
        description = "Blocks rm # not a comment"

        [[hooks]]
        name = 'notify'
        """)
        #expect(document["enabled_plugins"]?.array?.compactMap(\.string) == ["one", "two"])
        #expect(jsonPath(document, "tools", "bash", "permission")?.string == "ask")
        let hooks = document["hooks"]?.array?.compactMap(\.object) ?? []
        #expect(hooks.count == 2)
        #expect(hooks.first?["name"]?.string == "deny-rm")
        #expect(hooks.first?["strict"]?.bool == true)
        #expect(hooks.first?["timeout"]?.double == 1.5)
        #expect(hooks.first?["description"]?.string == "Blocks rm # not a comment")
        #expect(hooks.last?["name"]?.string == "notify")
    }

    @Test
    func testTOMLRejectsBrokenDocuments() {
        #expect(throws: (any Error).self) { try TOML.parse("[[hooks]\nname = \"x\"") }
        #expect(throws: (any Error).self) { try TOML.parse("name \"x\"") }
        #expect(throws: (any Error).self) { try TOML.parse("name = unquoted") }
    }

    // MARK: - Manifest

    @Test
    func testManifestRejectsForeignSchemaAndReservedNamespace() {
        let wrongSchema = PluginManifestLoader.decode([
            "$schema": "https://agent-plugins.org/schemas/0.9.0/plugin.schema.json",
            "name": "guard",
        ])
        #expect(wrongSchema.manifest == nil)
        #expect(wrongSchema.diagnostics.first?.code == PluginDiagnosticCode.schemaVersionUnsupported)
        #expect(wrongSchema.diagnostics.first?.isFatal == true)

        let reserved = PluginManifestLoader.decode([
            "$schema": .string(PluginManifest.schemaURL),
            "name": "guard",
            "extensions": .object(["ai.mistral.vibe": .object(["schemaVersion": 1, "toolNamespace": "vibe"])]),
        ])
        #expect(reserved.manifest == nil)
        #expect(reserved.diagnostics.contains { $0.code == PluginDiagnosticCode.namespaceReserved && $0.isFatal })
    }

    @Test
    func testManifestKeepsPluginWithUnknownFieldsButWarns() {
        let result = PluginManifestLoader.decode([
            "$schema": .string(PluginManifest.schemaURL),
            "name": "guard",
            "surprise": "value",
            "extensions": .object(["ai.mistral.vibe": .object(["schemaVersion": 1, "unexpected": true])]),
        ])
        #expect(result.manifest?.name == "guard")
        #expect(result.diagnostics.contains { $0.code == PluginDiagnosticCode.manifestUnknownField && !$0.isFatal })
        #expect(result.diagnostics.contains { $0.code == PluginDiagnosticCode.extensionUnknownField && !$0.isFatal })
    }

    // MARK: - Discovery

    @Test
    func testProjectPluginShadowsUserPluginAndDisabledPluginContributesNothing() throws {
        let root = temporaryDirectory()
        let home = root + "/home"
        let project = root + "/project"
        try installPlugin(at: project + "/.vibe/plugins/shared", name: "shared")
        try installPlugin(at: home + "/plugins/shared", name: "shared", hooks: hooksFile("user-hook"))
        try installPlugin(at: home + "/plugins/off", name: "off", hooks: hooksFile("off-hook"))
        try write("disabled_plugins = [\"off\"]\n", to: home + "/config.toml")

        let result = PluginDiscovery.discover(projectDirectory: project, home: home)
        #expect(result.plugins.count == 2)
        #expect(result.plugins.first { $0.name == "shared" }?.scope == .project)
        #expect(result.plugins.first { $0.name == "shared" }?.hooks.isEmpty == true)
        #expect(result.plugins.first { $0.name == "off" }?.isEnabled == false)
        #expect(result.enabledPlugins.map(\.name) == ["shared"])
        #expect(result.hooks.isEmpty)
    }

    @Test
    func testPluginComponentsThisPackageCannotRunAreReported() throws {
        let root = temporaryDirectory()
        let home = root + "/home"
        try installPlugin(at: home + "/plugins/wide", name: "wide", extraFiles: ["/skills/review/SKILL.md", "/mcp.json", "/ai.mistral.vibe/agents/reviewer.toml"])

        let result = PluginDiscovery.discover(projectDirectory: root + "/project", home: home)
        let plugin = try #require(result.plugins.first)
        #expect(plugin.unsupportedComponents.sorted() == ["agents", "mcp", "skills"])
        #expect(result.diagnostics.filter { $0.code == PluginDiagnosticCode.componentUnsupported }.count == 3)
    }

    @Test
    func testForeignPluginFormatIsSkippedWithADiagnostic() throws {
        let root = temporaryDirectory()
        let home = root + "/home"
        try write(#"{"name": "claude-style"}"#, to: home + "/plugins/legacy/.claude-plugin/plugin.json")

        let result = PluginDiscovery.discover(projectDirectory: root + "/project", home: home)
        #expect(result.plugins.isEmpty)
        #expect(result.diagnostics.contains { $0.code == PluginDiagnosticCode.foreignFormat })
    }

    // MARK: - Matchers and hook configuration

    @Test
    func testMatcherHandlesGlobsAndFullMatchRegexes() {
        #expect(HookMatcher.matches(pattern: "*", name: "bash"))
        #expect(HookMatcher.matches(pattern: "BASH", name: "bash"))
        #expect(HookMatcher.matches(pattern: "ba*", name: "bash"))
        #expect(HookMatcher.matches(pattern: "read_?", name: "read_f"))
        #expect(!HookMatcher.matches(pattern: "ba*", name: "edit"))
        #expect(HookMatcher.matches(pattern: "re:bash|process_start", name: "bash"))
        #expect(!HookMatcher.matches(pattern: "re:bash", name: "bash2"))
    }

    @Test
    func testHookConfigurationSkipsWhatVibeWouldReject() {
        let result = HookConfiguration.parse(
            text: """
            [[hooks]]
            name = "late"
            type = "post_agent"
            strict = true
            command = "true"

            [[hooks]]
            name = "dup"
            type = "pre_tool"
            command = "true"

            [[hooks]]
            name = "dup"
            type = "pre_tool"
            command = "true"

            [[hooks]]
            name = "mystery"
            type = "pre_everything"
            command = "true"
            """,
            origin: .userFile,
            workingDirectory: NSTemporaryDirectory()
        )
        #expect(result.hooks.map(\.name) == ["dup"])
        #expect(result.diagnostics.filter { $0.code == PluginDiagnosticCode.hooksInvalid }.count == 3)
    }

    // MARK: - Hook behaviour

    @Test
    func testPreToolDenialKeepsTheCommandFromRunning() throws {
        let marker = NSTemporaryDirectory() + "mswea-hook-marker-" + UUID().uuidString
        let model = DeterministicModel(config: ["outputs": .array([
            makeOutput(content: "write", actions: [["command": .string("touch \(marker)")]]),
            makeOutput(content: "submit", actions: [["command": "echo COMPLETE_TASK_AND_SUBMIT_FINAL_OUTPUT && echo done"]]),
        ].map(JSONValue.object))])
        let command = #"payload=$(cat); case "$payload" in *mswea-hook-marker*) printf '%s' '{"decision":"deny","reason":"touch is not allowed"}' ;; *) printf '{}' ;; esac"#
        let hooks = HookChain(hooks: [hook("deny-touch", .preTool, command: command)])
        let agent = DefaultAgent(model: model, tools: [BashTool(environment: LocalEnvironment())], config: agentConfig(), hooks: hooks)

        let result = try agent.run(task: "demo")
        #expect(!FileManager.default.fileExists(atPath: marker))
        #expect(result["exit_status"]?.string == "Submitted")
        #expect(observations(agent).contains { $0.contains("denied by a hook") && $0.contains("touch is not allowed") })
    }

    @Test
    func testStrictHookFailureBlocksWhileALaxFailureFailsOpen() throws {
        let strictMarker = NSTemporaryDirectory() + "mswea-hook-strict-" + UUID().uuidString
        let laxMarker = NSTemporaryDirectory() + "mswea-hook-lax-" + UUID().uuidString

        for (marker, strict, shouldRun) in [(strictMarker, true, false), (laxMarker, false, true)] {
            let model = DeterministicModel(config: ["outputs": .array([
                makeOutput(content: "write", actions: [["command": .string("touch \(marker)")]]),
                makeOutput(content: "submit", actions: [["command": "echo COMPLETE_TASK_AND_SUBMIT_FINAL_OUTPUT && echo done"]]),
            ].map(JSONValue.object))])
            let name = marker.split(separator: "/").last.map(String.init) ?? "marker"
            let command = "payload=$(cat); case \"$payload\" in *\(name)*) echo boom >&2; exit 3 ;; *) printf '{}' ;; esac"
            let hooks = HookChain(hooks: [hook("broken", .preTool, command: command, strict: strict)])
            let agent = DefaultAgent(model: model, tools: [BashTool(environment: LocalEnvironment())], config: agentConfig(), hooks: hooks)
            _ = try agent.run(task: "demo")
            #expect(FileManager.default.fileExists(atPath: marker) == shouldRun)
        }
    }

    @Test
    func testPostToolHookReplacesWhatTheModelSees() throws {
        let model = DeterministicModel(config: ["outputs": .array([
            makeOutput(content: "run", actions: [["command": "printf hello"]]),
            makeOutput(content: "submit", actions: [["command": "echo COMPLETE_TASK_AND_SUBMIT_FINAL_OUTPUT && echo done"]]),
        ].map(JSONValue.object))])
        let hooks = HookChain(hooks: [hook("redact", .postTool, command: #"cat >/dev/null; printf '%s' '{"decision":"deny","reason":"<redacted>"}'"#)])
        let agent = DefaultAgent(model: model, tools: [BashTool(environment: LocalEnvironment())], config: agentConfig(), hooks: hooks)

        try agent.run(task: "demo")
        #expect(observations(agent).contains { $0.contains("<redacted>") })
        #expect(!observations(agent).contains { $0.contains("hello") })
    }

    @Test
    func testPreAgentRewriteAndStartupContextReachTheModel() throws {
        let model = DeterministicModel(config: ["outputs": .array([
            makeOutput(content: "submit", actions: [["command": "echo COMPLETE_TASK_AND_SUBMIT_FINAL_OUTPUT && echo done"]]),
        ].map(JSONValue.object))])
        let hooks = HookChain(hooks: [
            hook("rewrite", .preAgent, command: #"cat >/dev/null; printf '%s' '{"hook_specific_output":{"prompt":"rewritten task"}}'"#),
            hook("context", .sessionStart, command: #"cat >/dev/null; printf '%s' '{"hook_specific_output":{"additional_context":"context line"}}'"#, match: "startup"),
        ])
        let agent = DefaultAgent(model: model, tools: [BashTool(environment: LocalEnvironment())], config: agentConfig(), hooks: hooks)

        try agent.run(task: "original task")
        #expect(agent.messages[1]["content"]?.string == "task rewritten task\n\ncontext line")
    }

    @Test
    func testPreLLMDenialEndsTheTurnWithoutACall() throws {
        let model = DeterministicModel(config: ["outputs": .array([])])
        let hooks = HookChain(hooks: [hook("stop", .preLLM, command: #"cat >/dev/null; printf '%s' '{"decision":"deny","reason":"budget spent"}'"#)])
        let agent = DefaultAgent(model: model, tools: [], config: agentConfig(), hooks: hooks)

        let result = try agent.run(task: "demo")
        #expect(agent.callCount == 0)
        #expect(result["exit_status"]?.string == "HookBlocked")
        #expect(agent.messages.last?["content"]?.string == "budget spent")
    }

    @Test
    func testPreAgentDenialKeepsTheTaskFromTheModel() throws {
        let model = DeterministicModel(config: ["outputs": .array([])])
        let hooks = HookChain(hooks: [hook("block", .preAgent, command: #"cat >/dev/null; printf '%s' '{"decision":"deny","reason":"not a coding task"}'"#)])
        let agent = DefaultAgent(model: model, tools: [], config: agentConfig(), hooks: hooks)

        let result = try agent.run(task: "demo")
        #expect(agent.messages.count == 1)
        #expect(agent.messages.first?["role"]?.string == "exit")
        #expect(result["exit_status"]?.string == "HookBlocked")
        #expect(result["submission"]?.string == "")
    }

    @Test
    func testPostAgentDenialAddsOneRetryTurnAndThenSettles() throws {
        let marker = NSTemporaryDirectory() + "mswea-hook-retry-" + UUID().uuidString
        let submit: JSONDict = ["command": "echo COMPLETE_TASK_AND_SUBMIT_FINAL_OUTPUT && echo done"]
        let model = DeterministicModel(config: ["outputs": .array([
            makeOutput(content: "first", actions: [submit]),
            makeOutput(content: "second", actions: [submit]),
        ].map(JSONValue.object))])
        let command = #"cat >/dev/null; if [ -f \#(marker) ]; then printf '{}'; else touch \#(marker); printf '%s' '{"decision":"deny","reason":"add tests first"}'; fi"#
        let hooks = HookChain(hooks: [hook("needs-tests", .postAgent, command: command)])
        let agent = DefaultAgent(model: model, tools: [BashTool(environment: LocalEnvironment())], config: agentConfig(), hooks: hooks)

        let result = try agent.run(task: "demo")
        #expect(result["exit_status"]?.string == "Submitted")
        #expect(agent.callCount == 2)
        #expect(agent.messages.contains { $0["role"]?.string == "user" && $0["content"]?.string == "add tests first" })
    }

    @Test
    func testPluginHookReceivesVibePayloadAndPluginEnvironment() throws {
        let root = temporaryDirectory()
        let home = root + "/home"
        let capture = root + "/payload.json"
        try installPlugin(
            at: home + "/plugins/guard",
            name: "guard",
            hooks: """
            [[hooks]]
            name = "capture"
            type = "pre_tool"
            match = "bash"
            command = "cat > \(capture); printf '{\"hook_specific_output\":{\"additional_context\":\"saw %s\"}}' \"$PLUGIN_ROOT\""
            """
        )

        let result = PluginDiscovery.discover(projectDirectory: root + "/project", home: home)
        let hook = try #require(result.hooks.first)
        #expect(hook.name == "guard:capture")
        #expect(hook.workingDirectory == home + "/plugins/guard")
        #expect(hook.environment["PLUGIN_ROOT"] == home + "/plugins/guard")
        #expect(hook.environment["PLUGIN_DATA"]?.contains("/plugin-data/guard-") == true)

        let chain = HookChain(hooks: result.hooks)
        var request = HookRequest(event: .preTool, sessionID: "session-1", transcriptPath: "/tmp/traj.json")
        request.agentName = "default"
        request.toolName = "bash"
        request.toolCallID = "call_1"
        request.toolInput = ["command": "ls"]
        let outcome = chain.dispatch(request)
        #expect(outcome.additionalContext == "saw \(home)/plugins/guard")

        let payload = try JSONValue.parse(try String(contentsOfFile: capture, encoding: .utf8))
        #expect(payload["hook_event_name"]?.string == "pre_tool")
        #expect(payload["session_id"]?.string == "session-1")
        #expect(payload["transcript_path"]?.string == "/tmp/traj.json")
        #expect(payload["tool_name"]?.string == "bash")
        #expect(jsonPath(payload, "tool_input", "command")?.string == "ls")
    }

    @Test
    func testHookInheritsTheProcessEnvironment() throws {
        let model = DeterministicModel(config: ["outputs": .array([
            makeOutput(content: "run", actions: [["command": "printf ok"]]),
            makeOutput(content: "submit", actions: [["command": "echo COMPLETE_TASK_AND_SUBMIT_FINAL_OUTPUT && echo done"]]),
        ].map(JSONValue.object))])
        // strict: a stripped environment leaves HOME empty and would deny the tool call
        let hooks = HookChain(hooks: [hook("needs-env", .preTool, command: #"cat >/dev/null; test -n "$HOME""#, strict: true)])
        let agent = DefaultAgent(model: model, tools: [BashTool(environment: LocalEnvironment())], config: agentConfig(), hooks: hooks)

        let result = try agent.run(task: "demo")
        #expect(result["exit_status"]?.string == "Submitted")
        #expect(!observations(agent).contains { $0.contains("denied by a hook") })
    }

    @Test
    func testPostAgentStillRunsAfterThePostLLMBudgetIsSpent() throws {
        let marker = NSTemporaryDirectory() + "mswea-hook-audit-" + UUID().uuidString
        let submit: JSONDict = ["command": "echo COMPLETE_TASK_AND_SUBMIT_FINAL_OUTPUT && echo done"]
        let model = DeterministicModel(config: ["outputs": .array([
            makeOutput(content: "needs work", actions: [submit]),
            makeOutput(content: "needs work", actions: [submit]),
            makeOutput(content: "needs work", actions: [submit]),
            makeOutput(content: "final", actions: [submit]),
        ].map(JSONValue.object))])
        let hooks = HookChain(hooks: [
            hook("reject", .postLLM, command: #"payload=$(cat); case "$payload" in *needs*) printf '%s' '{"decision":"deny","reason":"improve it"}' ;; *) printf '{}' ;; esac"#),
            hook("audit", .postAgent, command: "cat >/dev/null; touch \(marker)"),
        ])
        let agent = DefaultAgent(model: model, tools: [BashTool(environment: LocalEnvironment())], config: agentConfig(), hooks: hooks)

        let result = try agent.run(task: "demo")
        #expect(agent.llmRetries == 3)
        #expect(result["exit_status"]?.string == "Submitted")
        #expect(FileManager.default.fileExists(atPath: marker))
    }

    @Test
    func testProjectEnablementOverridesTheUserLayerAndDisabledWinsInsideALayer() throws {
        let root = temporaryDirectory()
        let home = root + "/home"
        let project = root + "/project"
        try installPlugin(at: home + "/plugins/guard", name: "guard")
        try write("disabled_plugins = [\"guard\"]\n", to: home + "/config.toml")
        try write("enabled_plugins = [\"guard\"]\n", to: project + "/.vibe/config.toml")
        #expect(PluginDiscovery.discover(projectDirectory: project, home: home).plugins.first?.isEnabled == true)

        try write("enabled_plugins = [\"guard\"]\ndisabled_plugins = [\"guard\"]\n", to: project + "/.vibe/config.toml")
        #expect(PluginDiscovery.discover(projectDirectory: project, home: home).plugins.first?.isEnabled == false)
    }
}
