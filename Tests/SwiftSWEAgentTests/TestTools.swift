// Copyright (c) 2025 Kilian A. Lieret and Carlos E. Jimenez
// Copyright (c) 2026 Jeongcheol Kim
// Licensed under the MIT License (SPDX-License-Identifier: MIT).

import SwiftSWEAgent

struct EchoTool: Tool {
    let name = "echo"
    let chatCompletionSchema: JSONDict? = [
        "type": "function",
        "function": [
            "name": "echo",
            "description": "Echo text",
            "parameters": ["type": "object", "properties": ["text": ["type": "string"]], "required": ["text"]],
        ],
    ]
    let responseAPISchema: JSONDict? = ["type": "function", "name": "echo", "description": "Echo text", "parameters": ["type": "object"]]

    func validate(action: JSONDict) throws {
        guard action["text"]?.string != nil else { throw MiniSWEError.processFailed("Missing 'text' argument in echo tool call") }
    }

    func execute(action: JSONDict) throws -> JSONDict {
        ["output": action["text"] ?? "", "returncode": 0, "exception_info": ""]
    }
}

final class EmptyModel: Model {
    var modelName: String { "empty" }
    func query(messages: [JSONDict], tools: [Tool]) throws -> JSONDict { [:] }
    func formatMessage(_ fields: JSONDict) -> JSONDict { fields }
    func formatObservationMessages(message: JSONDict, outputs: [JSONDict], templateVars: JSONDict?) throws -> [JSONDict] { [] }
    func templateVars() -> JSONDict { [:] }
    func serialize() -> JSONDict { [:] }
}
