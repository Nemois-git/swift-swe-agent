// Copyright (c) 2025 Kilian A. Lieret and Carlos E. Jimenez
// Copyright (c) 2026 Jeongcheol Kim
// Licensed under the MIT License (SPDX-License-Identifier: MIT).

import Foundation

public struct AgentConfig {
    public var systemTemplate: String
    public var instanceTemplate: String
    public var stepLimit = 0
    public var costLimit = 3.0
    public var wallTimeLimitSeconds = 0
    public var maxConsecutiveFormatErrors = 3
    public var outputPath: String?

    public init(_ dict: JSONDict) {
        systemTemplate = dict.stringValue("system_template")
        instanceTemplate = dict.stringValue("instance_template")
        stepLimit = dict.intValue("step_limit")
        costLimit = dict.doubleValue("cost_limit", default: 3.0)
        wallTimeLimitSeconds = dict.intValue("wall_time_limit_seconds")
        maxConsecutiveFormatErrors = dict.intValue("max_consecutive_format_errors", default: 3)
        outputPath = dict["output_path"]?.string
    }

    public var json: JSONDict {
        var object: JSONDict = [
            "system_template": .string(systemTemplate), "instance_template": .string(instanceTemplate),
            "step_limit": .int(stepLimit), "cost_limit": .double(costLimit), "wall_time_limit_seconds": .int(wallTimeLimitSeconds),
            "max_consecutive_format_errors": .int(maxConsecutiveFormatErrors),
        ]
        object["output_path"] = outputPath.map(JSONValue.string) ?? .null
        return object
    }
}

open class DefaultAgent {
    public var config: AgentConfig
    public var messages: [JSONDict] = []
    public let model: Model
    public let tools: [Tool]
    public let toolsByName: [String: Tool]
    public let defaultToolName: String
    public var extraTemplateVars: JSONDict = [:]
    public var cost = 0.0
    public var callCount = 0
    public var consecutiveFormatErrors = 0
    public var llmRetries = 0
    public var agentName = "default"
    public let sessionID = UUID().uuidString
    public let hooks: HookDispatcher?
    public let startTime = Date()
    public static let hookRetryLimit = 3
    open var typeName: String { "swiftsweagent.agents.default.DefaultAgent" }

    public init(model: Model, tools: [Tool] = [], config: JSONDict = [:], hooks: HookDispatcher? = nil) {
        self.model = model
        self.tools = tools
        self.hooks = hooks
        var byName: [String: Tool] = [:]
        for tool in tools { byName[tool.name] = tool }
        toolsByName = byName
        defaultToolName = tools.count == 1 ? tools[0].name : "bash"
        self.config = AgentConfig(config)
    }

    /// Offers one lifecycle event to the configured dispatcher. Without hooks every event is allowed.
    @discardableResult
    public func dispatch(_ event: HookEvent, configure: (inout HookRequest) -> Void = { _ in }) -> HookOutcome {
        guard let hooks else { return .allowed }
        var request = HookRequest(event: event, sessionID: sessionID, transcriptPath: config.outputPath)
        request.agentName = agentName
        configure(&request)
        let outcome = hooks.dispatch(request)
        if let systemMessage = outcome.systemMessage, !systemMessage.isEmpty { print(systemMessage) }
        return outcome
    }

    public func templateVars(additional: JSONDict = [:]) -> JSONDict {
        recursiveMerge(
            config.json,
            Serializer.recursiveMerge(tools.map { $0.templateVars() }),
            model.templateVars(),
            [
                "n_model_calls": .int(callCount),
                "model_cost": .double(cost),
                "elapsed_seconds": .int(Int(Date().timeIntervalSince(startTime))),
            ],
            extraTemplateVars,
            additional
        )
    }

    public func renderTemplate(_ template: String) throws -> String {
        try SwiftSWEAgent.renderTemplate(template, variables: templateVars())
    }

    @discardableResult
    open func addMessages(_ newMessages: [JSONDict]) -> [JSONDict] {
        messages += newMessages
        return newMessages
    }

    open func handleUncaughtException(_ error: Error) -> [JSONDict] {
        addMessages([model.formatMessage([
            "role": "exit",
            "content": .string(String(describing: error)),
            "extra": .object([
                "exit_status": .string(String(describing: type(of: error))),
                "submission": "",
                "exception_str": .string(String(describing: error)),
                "traceback": .string(String(describing: error)),
            ]),
        ])])
    }

    @discardableResult
    open func run(task: String = "", additionalTemplateVars: JSONDict = [:]) throws -> JSONDict {
        extraTemplateVars = recursiveMerge(extraTemplateVars, ["task": .string(task)], additionalTemplateVars)
        messages = []
        llmRetries = 0
        let startup = dispatch(.sessionStart) { $0.source = "startup" }
        let preAgent = dispatch(.preAgent) { $0.prompt = task }
        guard !preAgent.denied else {
            addMessages([model.formatMessage(interruptMessage(content: preAgent.reason.isEmpty ? "Blocked by a hook" : preAgent.reason, status: "HookBlocked"))])
            _ = try? save(config.outputPath)
            dispatch(.sessionEnd) { $0.reason = "exit" }
            return messages.last?["extra"]?.object ?? [:]
        }
        if let rewritten = preAgent.prompt { extraTemplateVars["task"] = .string(rewritten) }
        var userContent = try renderTemplate(config.instanceTemplate)
        for context in [startup.additionalContext, preAgent.additionalContext] where !(context ?? "").isEmpty {
            userContent += "\n\n" + (context ?? "")
        }
        addMessages([
            model.formatMessage(["role": "system", "content": .string(try renderTemplate(config.systemTemplate))]),
            model.formatMessage(["role": "user", "content": .string(userContent)]),
        ])
        do {
            var postAgentRetries = 0
            while true {
                while messages.last?["role"]?.string != "exit" {
                    do {
                        _ = try step()
                        consecutiveFormatErrors = 0
                    } catch AgentInterrupt.formatError(let interruptMessages) {
                        cost += jsonPath(interruptMessages.first, "extra", "cost")?.double ?? 0
                        consecutiveFormatErrors += 1
                        if config.maxConsecutiveFormatErrors > 0 && config.maxConsecutiveFormatErrors <= consecutiveFormatErrors {
                            addMessages(interruptMessages + [[
                                "role": "exit",
                                "content": "RepeatedFormatError",
                                "extra": .object(["exit_status": "RepeatedFormatError", "submission": ""]),
                            ]])
                        } else {
                            addMessages(interruptMessages)
                        }
                    } catch let interrupt as AgentInterrupt {
                        addMessages(interrupt.messages)
                    } catch {
                        _ = handleUncaughtException(error)
                        _ = try? save(config.outputPath)
                        throw error
                    }
                    try save(config.outputPath)
                }
                guard hooks != nil, postAgentRetries < Self.hookRetryLimit else { break }
                let postAgent = dispatch(.postAgent) { $0.responseText = messages.last?["content"]?.string ?? "" }
                guard postAgent.denied else { break }
                postAgentRetries += 1
                addMessages([model.formatMessage(["role": "user", "content": .string(postAgent.reason)])])
            }
        } catch {
            dispatch(.notification) {
                $0.notificationType = "turn_failed"
                $0.message = String(describing: error)
            }
            dispatch(.sessionEnd) { $0.reason = "exit" }
            throw error
        }
        dispatch(.notification) { $0.notificationType = "turn_completed" }
        dispatch(.sessionEnd) { $0.reason = "exit" }
        return messages.last?["extra"]?.object ?? [:]
    }

    open func step() throws -> [JSONDict] {
        try executeActions(try query())
    }

    open func query() throws -> JSONDict {
        while true {
            if (config.stepLimit > 0 && config.stepLimit <= callCount) || (config.costLimit > 0 && config.costLimit <= cost) {
                throw AgentInterrupt.limitsExceeded([interruptMessage(content: "LimitsExceeded", status: "LimitsExceeded")])
            }
            if config.wallTimeLimitSeconds > 0 && config.wallTimeLimitSeconds <= Int(Date().timeIntervalSince(startTime)) {
                throw AgentInterrupt.timeExceeded([interruptMessage(content: "TimeExceeded", status: "TimeExceeded")])
            }
            let preLLM = dispatch(.preLLM) { $0.model = model.modelName }
            guard !preLLM.denied else {
                throw AgentInterrupt.userInterruption([interruptMessage(content: preLLM.reason.isEmpty ? "Stopped by a hook" : preLLM.reason, status: "HookBlocked")])
            }
            callCount += 1
            let message = try model.query(messages: messages, tools: tools)
            cost += jsonPath(message, "extra", "cost")?.double ?? 0
            addMessages([message])
            let postLLM = dispatch(.postLLM) {
                $0.responseText = ContentFormatting.contentString(message)
                $0.finishReason = jsonPath(message, "extra", "actions")?.array?.isEmpty == false ? "tool_call" : "stop"
            }
            guard postLLM.denied, llmRetries < Self.hookRetryLimit else { return message }
            llmRetries += 1
            addMessages([model.formatMessage(["role": "user", "content": .string(postLLM.reason)])])
        }
    }

    public func toolName(for action: JSONDict) -> String {
        action["_mswea_tool"]?.string ?? action["tool"]?.string ?? action["tool_name"]?.string ?? defaultToolName
    }

    public func actionDescription(_ action: JSONDict) -> String {
        if let command = action["command"]?.string { return command }
        let encoded = (try? JSONValue.object(action).jsonString(pretty: false)) ?? "{}"
        return "\(toolName(for: action)): \(encoded)"
    }

    /// Runs the pre_tool chain for one action and returns what tools should run, plus a synthetic output when a hook denied it.
    public func prepareAction(_ action: JSONDict) -> (action: JSONDict, denial: JSONDict?) {
        let outcome = dispatch(.preTool) {
            $0.toolName = toolName(for: action)
            $0.toolCallID = action["_mswea_tool_call_id"]?.string
            $0.toolInput = action
        }
        let prepared = outcome.toolInput ?? action
        let name = toolName(for: prepared)
        if outcome.denied {
            return (prepared, hookDenialOutput("Tool '\(name)' was denied by a hook: \(outcome.reason)"))
        }
        if outcome.toolInput != nil, let failure = validationFailure(prepared) {
            return (prepared, hookDenialOutput("Tool '\(name)' was denied by a hook: rewritten arguments are invalid: \(failure)"))
        }
        return (prepared, nil)
    }

    /// Builds the observation that shows the model a refused tool call instead of a result.
    public func hookDenialOutput(_ message: String) -> JSONDict {
        ["returncode": .int(-1), "output": .string(""), "exception_info": .string(message)]
    }

    private func validationFailure(_ action: JSONDict) -> String? {
        guard let tool = toolsByName[toolName(for: action)] else { return nil }
        do {
            try tool.validate(action: action)
            return nil
        } catch {
            return String(describing: error)
        }
    }

    /// Runs the pre_tool chain and then one tool body. Batch execution goes through `prepareAction` and
    /// `perform` directly so approval can run between them; override those to change the pipeline.
    open func execute(action: JSONDict) throws -> JSONDict {
        let prepared = prepareAction(action)
        if let denial = prepared.denial { return denial }
        return try perform(action: prepared.action)
    }

    /// Runs one approved action's tool body and then the post_tool chain.
    open func perform(action: JSONDict) throws -> JSONDict {
        let name = toolName(for: action)
        guard let tool = toolsByName[name] else { throw MiniSWEError.processFailed("Unknown tool '\(name)'") }
        var executionAction = action
        executionAction.removeValue(forKey: "_mswea_tool")
        executionAction.removeValue(forKey: "_mswea_tool_call_id")
        let started = Date()
        do {
            let result = try tool.execute(action: executionAction)
            return postTool(action: action, name: name, result: result, error: nil, durationMilliseconds: elapsedMilliseconds(since: started))
        } catch {
            _ = postTool(action: action, name: name, result: nil, error: String(describing: error), durationMilliseconds: elapsedMilliseconds(since: started))
            throw error
        }
    }

    private func postTool(action: JSONDict, name: String, result: JSONDict?, error: String?, durationMilliseconds: Int) -> JSONDict {
        var output = result ?? [:]
        let outcome = dispatch(.postTool) {
            $0.toolName = name
            $0.toolCallID = action["_mswea_tool_call_id"]?.string
            $0.toolInput = action
            $0.toolStatus = error == nil ? "success" : "failure"
            $0.toolOutput = output
            $0.toolError = error
            $0.durationMilliseconds = durationMilliseconds
        }
        if outcome.denied { output["output"] = .string(outcome.reason) }
        if let context = outcome.additionalContext, !context.isEmpty {
            output["output"] = .string((output["output"]?.string ?? "") + "\n" + context)
        }
        return output
    }

    private func elapsedMilliseconds(since start: Date) -> Int {
        Int(Date().timeIntervalSince(start) * 1000)
    }

    /// Asks for approval before an approved batch of actions runs. `DefaultAgent` never asks.
    open func confirmActions(_ actions: [JSONDict]) throws {}

    /// Gives a subclass the chance to turn a tool failure into another outcome. `DefaultAgent` rethrows.
    open func handleExecutionError(_ error: Error) throws { throw error }

    open func executeActions(_ message: JSONDict) throws -> [JSONDict] {
        let actions = jsonPath(message, "extra", "actions")?.array?.compactMap(\.object) ?? []
        var resolved: [JSONDict?] = []
        var approved: [(index: Int, action: JSONDict)] = []
        for action in actions {
            let prepared = prepareAction(action)
            resolved.append(prepared.denial)
            if prepared.denial == nil { approved.append((resolved.count - 1, prepared.action)) }
        }
        var pendingError: Error?
        do {
            try confirmActions(approved.map(\.action))
            for (index, action) in approved { resolved[index] = try perform(action: action) }
        } catch {
            pendingError = error
        }
        let result = addMessages(try model.formatObservationMessages(message: message, outputs: resolved.compactMap { $0 }, templateVars: templateVars()))
        if let pendingError { try handleExecutionError(pendingError) }
        return result
    }

    open func serialize(extra: [JSONDict] = []) -> JSONDict {
        let lastExtra = messages.last?["extra"]?.object ?? [:]
        var data: JSONDict = [
            "info": .object([
                "model_stats": .object(["instance_cost": .double(cost), "api_calls": .int(callCount)]),
                "config": .object(["agent": .object(config.json), "agent_type": .string(typeName)]),
                "mini_version": .string(swiftSWEAgentVersion),
                "exit_status": lastExtra["exit_status"] ?? "",
                "submission": lastExtra["submission"] ?? "",
            ]),
            "messages": .array(messages.map(JSONValue.object)),
            "trajectory_format": "mini-swe-agent-1.1",
        ]
        data = Serializer.recursiveMerge([data, model.serialize()] + tools.map { $0.serialize() } + extra)
        return data
    }

    @discardableResult
    open func save(_ path: String?, extra: [JSONDict] = []) throws -> JSONDict {
        let data = serialize(extra: extra)
        if let path, !path.isEmpty {
            let url = URL(fileURLWithPath: path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONValue.object(data).encodeJSON(pretty: true).write(to: url)
        }
        return data
    }
}

public struct InteractiveAgentConfig {
    public var base: AgentConfig
    public var mode = "confirm"
    public var whitelistActions: [String] = []
    public var confirmExit = true

    public init(_ dict: JSONDict) {
        base = AgentConfig(dict)
        mode = dict.stringValue("mode", default: "confirm")
        whitelistActions = dict.stringArrayValue("whitelist_actions")
        confirmExit = dict["confirm_exit"]?.bool ?? true
    }
}

open class InteractiveAgent: DefaultAgent {
    public var interactiveConfig: InteractiveAgentConfig
    public var costLastConfirmed = 0.0
    public override var typeName: String { "swiftsweagent.agents.interactive.InteractiveAgent" }

    public override init(model: Model, tools: [Tool] = [], config: JSONDict = [:], hooks: HookDispatcher? = nil) {
        interactiveConfig = InteractiveAgentConfig(config)
        super.init(model: model, tools: tools, config: config, hooks: hooks)
        syncConfig()
    }

    private func syncConfig() {
        interactiveConfig.base = config
        config = interactiveConfig.base
    }

    open override func addMessages(_ newMessages: [JSONDict]) -> [JSONDict] {
        for message in newMessages {
            let role = message["role"]?.string ?? message["type"]?.string ?? "unknown"
            if role == "assistant" {
                print("\nswift-swe-agent (step \(callCount), $\(String(format: "%.2f", cost))):")
            } else {
                print("\n\(role.capitalized):")
            }
            print(ContentFormatting.contentString(message))
        }
        return super.addMessages(newMessages)
    }

    open override func query() throws -> JSONDict {
        syncInteractiveToBase()
        if interactiveConfig.mode == "human" {
            guard let command = promptAndHandleSlashCommands("> ") else {
                throw MiniSWEError.processFailed("Standard input closed while waiting for a user command")
            }
            if command != "/y" && command != "/c" {
                let message: JSONDict = [
                    "role": "user",
                    "content": .string("User command: \n```bash\n\(command)\n```"),
                    "extra": .object(["actions": .array([["command": .string(command)]])]),
                ]
                _ = addMessages([message])
                return message
            }
        }
        do {
            return try super.query()
        } catch AgentInterrupt.timeExceeded(let messages) {
            throw AgentInterrupt.timeExceeded(messages)
        } catch AgentInterrupt.limitsExceeded(let messages) {
            guard isStdinInteractive() else { throw AgentInterrupt.limitsExceeded(messages) }
            print("Limits exceeded. Limits: \(config.stepLimit) steps, $\(config.costLimit). Current spend: \(callCount) steps, $\(String(format: "%.2f", cost)).")
            print("New step limit: ", terminator: "")
            config.stepLimit = Int(readLine() ?? "") ?? config.stepLimit
            print("New cost limit: ", terminator: "")
            config.costLimit = Double(readLine() ?? "") ?? config.costLimit
            syncBaseToInteractive()
            return try super.query()
        }
    }

    private func syncInteractiveToBase() {
        config.stepLimit = interactiveConfig.base.stepLimit
        config.costLimit = interactiveConfig.base.costLimit
    }

    private func syncBaseToInteractive() {
        interactiveConfig.base = config
    }

    private func isStdinInteractive() -> Bool {
        isatty(STDIN_FILENO) != 0
    }

    open override func confirmActions(_ actions: [JSONDict]) throws {
        try askConfirmationOrInterrupt(actions.map(actionDescription))
    }

    open override func handleExecutionError(_ error: Error) throws {
        guard case AgentInterrupt.submitted(let messages) = error else { throw error }
        try checkForNewTaskOrSubmit(messages)
    }

    private func checkForNewTaskOrSubmit(_ messages: [JSONDict]) throws -> Never {
        if interactiveConfig.confirmExit {
            let input = (promptAndHandleSlashCommands("Agent wants to finish. Type new task or Enter to quit\n> ") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if input == "/u" { throw AgentInterrupt.userInterruption([userInterruptMessage("Switched to human mode.")]) }
            if !input.isEmpty && !["/y", "/c"].contains(input) {
                throw AgentInterrupt.userInterruption([userInterruptMessage("The user added a new task: \(input)", type: "UserNewTask")])
            }
        }
        throw AgentInterrupt.submitted(messages)
    }

    private func userInterruptMessage(_ content: String, type: String = "UserInterruption") -> JSONDict {
        ["role": "user", "content": .string(content), "extra": .object(["interrupt_type": .string(type)])]
    }

    func shouldAskConfirmation(_ action: String) -> Bool {
        guard interactiveConfig.mode == "confirm" else { return false }
        return !interactiveConfig.whitelistActions.contains { pattern in
            (try? NSRegularExpression(pattern: pattern)).map { regex in
                regex.firstMatch(in: action, range: NSRange(action.startIndex..<action.endIndex, in: action))?.range.location == 0
            } ?? false
        }
    }

    private func askConfirmationOrInterrupt(_ commands: [String]) throws {
        guard commands.contains(where: shouldAskConfirmation) else { return }
        guard let rawInput = promptAndHandleSlashCommands("Execute \(commands.count) action(s)? Enter to confirm, type comment to reject, /h for commands\n> ") else {
            throw MiniSWEError.processFailed("Standard input closed before command confirmation")
        }
        let input = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if input.isEmpty || input == "/y" { return }
        if input == "/u" {
            throw AgentInterrupt.userInterruption([userInterruptMessage("Commands not executed. Switching to human mode", type: "UserRejection")])
        }
        throw AgentInterrupt.userInterruption([userInterruptMessage("Commands not executed. The user rejected your commands with the following message: \(input)", type: "UserRejection")])
    }

    public func promptAndHandleSlashCommands(_ prompt: String, multiline: Bool = false) -> String? {
        print(prompt, terminator: "")
        let input: String
        if multiline {
            input = multilinePrompt()
        } else {
            guard let line = readLine() else { return nil }
            input = line
        }
        if input == "/m" { return promptAndHandleSlashCommands(prompt, multiline: true) }
        if input == "/h" {
            print("Current mode: \(interactiveConfig.mode)\n/y yolo mode\n/c confirmation mode\n/u human mode\n/m multiline comment")
            return promptAndHandleSlashCommands(prompt)
        }
        let modes = ["/u": "human", "/c": "confirm", "/y": "yolo"]
        if let mode = modes[input] {
            if interactiveConfig.mode == mode { print("Already in \(mode) mode.") } else {
                interactiveConfig.mode = mode
                print("Switched to \(mode) mode.")
            }
            return input
        }
        return input
    }

    private func multilinePrompt() -> String {
        print("Finish multiline input with a single '.' on a line.")
        var lines: [String] = []
        while let line = readLine(), line != "." { lines.append(line) }
        return lines.joined(separator: "\n")
    }
}

public enum AgentFactory {
    public static func agent(model: Model, tools: [Tool] = [], config input: JSONDict, defaultType: String = "", hooks: HookDispatcher? = nil) throws -> DefaultAgent {
        var config = input
        let type = config.removeValue(forKey: "agent_class")?.string ?? defaultType
        switch canonicalName(type) {
        case "default": return DefaultAgent(model: model, tools: tools, config: config, hooks: hooks)
        case "interactive", "": return InteractiveAgent(model: model, tools: tools, config: config, hooks: hooks)
        default: throw MiniSWEError.unknownAgentClass(type)
        }
    }

    private static func canonicalName(_ spec: String) -> String {
        if spec.contains(".") {
            if spec.lowercased().contains("interactive") { return "interactive" }
            if spec.lowercased().contains("default") { return "default" }
        }
        return spec
    }
}
