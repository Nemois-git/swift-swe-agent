// Copyright (c) 2025 Kilian A. Lieret and Carlos E. Jimenez
// Copyright (c) 2026 Jeongcheol Kim
// Licensed under the MIT License (SPDX-License-Identifier: MIT).

import Foundation

public protocol Model {
    func query(messages: [JSONDict], tools: [Tool]) throws -> JSONDict
    func formatMessage(_ fields: JSONDict) -> JSONDict
    func formatObservationMessages(message: JSONDict, outputs: [JSONDict], templateVars: JSONDict?) throws -> [JSONDict]
    func templateVars() -> JSONDict
    func serialize() -> JSONDict
    var modelName: String { get }
}


public protocol Tool {
    func execute(action: JSONDict) throws -> JSONDict
    func validate(action: JSONDict) throws
    func templateVars() -> JSONDict
    func serialize() -> JSONDict
    var name: String { get }
    var chatCompletionSchema: JSONDict? { get }
    var responseAPISchema: JSONDict? { get }
}

extension Tool {
    public func validate(action: JSONDict) throws {}
    public func templateVars() -> JSONDict { [:] }
    public func serialize() -> JSONDict { [:] }
    public var chatCompletionSchema: JSONDict? { nil }
    public var responseAPISchema: JSONDict? { nil }
}

public protocol ExecutionEnvironment {
    func execute(action: JSONDict, cwd: String, timeout: Int?) throws -> JSONDict
    func templateVars() -> JSONDict
    func serialize() -> JSONDict
    func cleanup()
}

extension ExecutionEnvironment {
    public func execute(action: JSONDict) throws -> JSONDict {
        try execute(action: action, cwd: "", timeout: nil)
    }
    public func cleanup() {}
}

