// Copyright (c) 2025 Kilian A. Lieret and Carlos E. Jimenez
// Copyright (c) 2026 Jeongcheol Kim
// Licensed under the MIT License (SPDX-License-Identifier: MIT).

import Foundation
import SwiftSWEAgent

public func checkSubmission(output: JSONDict) throws {
    let raw = output["output"]?.string ?? ""
    let lines = raw.drop(while: { $0 == " " || $0 == "\t" || $0 == "\r" || $0 == "\n" }).split(separator: "\n", omittingEmptySubsequences: false)
    if let first = lines.first, first.trimmingCharacters(in: .whitespacesAndNewlines) == "COMPLETE_TASK_AND_SUBMIT_FINAL_OUTPUT", output["returncode"]?.int == 0 {
        let submission = lines.dropFirst().joined(separator: "\n")
        throw AgentInterrupt.submitted([interruptMessage(content: submission, status: "Submitted", submission: submission)])
    }
}

public struct BashTool: Tool {
    public let environment: ExecutionEnvironment
    public var name: String { "bash" }

    public init(environment: ExecutionEnvironment) {
        self.environment = environment
    }

    public var chatCompletionSchema: JSONDict? { bashTool }
    public var responseAPISchema: JSONDict? { bashToolResponseAPI }

    public func validate(action: JSONDict) throws {
        guard action["command"]?.string != nil else { throw MiniSWEError.processFailed("Missing 'command' argument in bash tool call") }
    }

    public func execute(action: JSONDict) throws -> JSONDict {
        try validate(action: action)
        let output = try environment.execute(action: action)
        try checkSubmission(output: output)
        return output
    }

    public func templateVars() -> JSONDict {
        environment.templateVars()
    }

    public func serialize() -> JSONDict {
        environment.serialize()
    }
}
