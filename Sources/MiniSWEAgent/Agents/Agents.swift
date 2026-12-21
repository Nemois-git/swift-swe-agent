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
    public let environment: ExecutionEnvironment
    public var extraTemplateVars: JSONDict = [:]
    public var cost = 0.0
    public var callCount = 0
    public var consecutiveFormatErrors = 0
    public let startTime = Date()
    open var typeName: String { "minisweagent.agents.default.DefaultAgent" }

    public init(model: Model, environment: ExecutionEnvironment, config: JSONDict = [:]) {
        self.model = model
        self.environment = environment
        self.config = AgentConfig(config)
    }

    public func templateVars(additional: JSONDict = [:]) -> JSONDict {
        recursiveMerge(
            config.json,
            environment.templateVars(),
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
        try MiniSWEAgent.renderTemplate(template, variables: templateVars())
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
        addMessages([
            model.formatMessage(["role": "system", "content": .string(try renderTemplate(config.systemTemplate))]),
            model.formatMessage(["role": "user", "content": .string(try renderTemplate(config.instanceTemplate))]),
        ])
        while true {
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
            if messages.last?["role"]?.string == "exit" { break }
        }
        return messages.last?["extra"]?.object ?? [:]
    }

    open func step() throws -> [JSONDict] {
        try executeActions(try query())
    }

    open func query() throws -> JSONDict {
        if (config.stepLimit > 0 && config.stepLimit <= callCount) || (config.costLimit > 0 && config.costLimit <= cost) {
            throw AgentInterrupt.limitsExceeded([interruptMessage(content: "LimitsExceeded", status: "LimitsExceeded")])
        }
        if config.wallTimeLimitSeconds > 0 && config.wallTimeLimitSeconds <= Int(Date().timeIntervalSince(startTime)) {
            throw AgentInterrupt.timeExceeded([interruptMessage(content: "TimeExceeded", status: "TimeExceeded")])
        }
        callCount += 1
        let message = try model.query(messages: messages)
        cost += jsonPath(message, "extra", "cost")?.double ?? 0
        addMessages([message])
        return message
    }

    open func executeActions(_ message: JSONDict) throws -> [JSONDict] {
        let actions = jsonPath(message, "extra", "actions")?.array?.compactMap(\.object) ?? []
        var outputs: [JSONDict] = []
        for action in actions { outputs.append(try environment.execute(action: action)) }
        return addMessages(try model.formatObservationMessages(message: message, outputs: outputs, templateVars: templateVars()))
    }

    open func serialize(extra: [JSONDict] = []) -> JSONDict {
        let lastExtra = messages.last?["extra"]?.object ?? [:]
        var data: JSONDict = [
            "info": .object([
                "model_stats": .object(["instance_cost": .double(cost), "api_calls": .int(callCount)]),
                "config": .object(["agent": .object(config.json), "agent_type": .string(typeName)]),
                "mini_version": .string(miniSWEAgentVersion),
                "exit_status": lastExtra["exit_status"] ?? "",
                "submission": lastExtra["submission"] ?? "",
            ]),
            "messages": .array(messages.map(JSONValue.object)),
            "trajectory_format": "mini-swe-agent-1.1",
        ]
        data = Serializer.recursiveMerge([data, model.serialize(), environment.serialize()] + extra)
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
    public override var typeName: String { "minisweagent.agents.interactive.InteractiveAgent" }

    public override init(model: Model, environment: ExecutionEnvironment, config: JSONDict = [:]) {
        interactiveConfig = InteractiveAgentConfig(config)
        super.init(model: model, environment: environment, config: config)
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
                print("\nmini-swe-agent (step \(callCount), $\(String(format: "%.2f", cost))):")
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

    open override func executeActions(_ message: JSONDict) throws -> [JSONDict] {
        let actions = jsonPath(message, "extra", "actions")?.array?.compactMap(\.object) ?? []
        var outputs: [JSONDict] = []
        var pendingError: Error?
        do {
            try askConfirmationOrInterrupt(actions.compactMap { $0["command"]?.string })
            for action in actions { outputs.append(try environment.execute(action: action)) }
        } catch AgentInterrupt.submitted(let messages) {
            do {
                try checkForNewTaskOrSubmit(messages)
            } catch {
                pendingError = error
            }
        } catch {
            pendingError = error
        }
        let result = addMessages(try model.formatObservationMessages(message: message, outputs: outputs, templateVars: templateVars()))
        if let pendingError { throw pendingError }
        return result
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

public enum EnvironmentFactory {
    public static func environment(config input: JSONDict, defaultType: String = "") throws -> ExecutionEnvironment {
        var config = input
        let type = config.removeValue(forKey: "environment_class")?.string ?? defaultType
        switch canonicalName(type) {
        case "local": return LocalEnvironment(config: config)
        case "docker": return try DockerEnvironment(config: config)
        case "singularity": return try SingularityEnvironment(config: config)
        case "bubblewrap": return try BubblewrapEnvironment(config: config)
        case "seatbelt": return try SeatbeltEnvironment(config: config)
        case "swerex_docker": return try SwerexDockerEnvironment(config: config)
        case "swerex_modal": return try UnsupportedRemoteEnvironment(typeName: "minisweagent.environments.extra.swerex_modal.SwerexModalEnvironment", config: config)
        case "contree": return try UnsupportedRemoteEnvironment(typeName: "minisweagent.environments.extra.contree.ContreeEnvironment", config: config)
        default: throw MiniSWEError.unknownEnvironmentClass(type)
        }
    }

    private static func canonicalName(_ spec: String) -> String {
        if spec.isEmpty { return "local" }
        if spec.contains(".") {
            for name in ["swerex_docker", "swerex_modal", "bubblewrap", "singularity", "seatbelt", "contree", "docker", "local"] where spec.lowercased().contains(name) { return name }
        }
        return spec
    }
}

public enum AgentFactory {
    public static func agent(model: Model, environment: ExecutionEnvironment, config input: JSONDict, defaultType: String = "") throws -> DefaultAgent {
        var config = input
        let type = config.removeValue(forKey: "agent_class")?.string ?? defaultType
        switch canonicalName(type) {
        case "default": return DefaultAgent(model: model, environment: environment, config: config)
        case "interactive", "": return InteractiveAgent(model: model, environment: environment, config: config)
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
