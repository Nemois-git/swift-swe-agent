// Copyright (c) 2025 Kilian A. Lieret and Carlos E. Jimenez
// Copyright (c) 2026 Jeongcheol Kim
// Licensed under the MIT License (SPDX-License-Identifier: MIT).

import Foundation
import SwiftSWEAgent

public class RouletteModel: Model {
    public struct Config {
        public var modelKwargs: [JSONDict]
        public var modelName: String

        public init(_ dict: JSONDict, defaultName: String) {
            modelKwargs = dict.arrayValue("model_kwargs").compactMap(\.object)
            modelName = dict.stringValue("model_name", default: defaultName)
        }

        public var json: JSONDict {
            ["model_kwargs": .array(modelKwargs.map(JSONValue.object)), "model_name": .string(modelName)]
        }
    }

    public let config: Config
    public let models: [Model]
    public var callCount = 0
    private var lastSelected: Model?
    public var modelName: String { config.modelName }
    public var typeName: String { "swiftsweagent.models.extra.roulette.RouletteModel" }

    public init(config: JSONDict) throws {
        self.config = Config(config, defaultName: "roulette")
        models = try self.config.modelKwargs.map { try ModelFactory.model(config: $0) }
    }

    public init(config: Config, models: [Model]) {
        self.config = config
        self.models = models
    }

    public func selectModel() -> Model {
        models.randomElement() ?? models[0]
    }

    public func query(messages: [JSONDict], tools: [Tool]) throws -> JSONDict {
        let model = selectModel()
        lastSelected = model
        defer { callCount += 1 }
        var response = try model.query(messages: messages, tools: tools)
        response["model_name"] = .string(model.modelName)
        return response
    }

    public func formatMessage(_ fields: JSONDict) -> JSONDict {
        (lastSelected ?? models.first)?.formatMessage(fields) ?? fields
    }

    public func formatObservationMessages(message: JSONDict, outputs: [JSONDict], templateVars: JSONDict?) throws -> [JSONDict] {
        guard let model = lastSelected ?? models.first else { return [] }
        return try model.formatObservationMessages(message: message, outputs: outputs, templateVars: templateVars)
    }

    public func templateVars() -> JSONDict { config.json }

    public func serialize() -> JSONDict {
        ["info": .object(["config": .object(["model": .object(config.json), "model_type": .string(typeName)])])]
    }
}

public final class InterleavingModel: RouletteModel {
    public let sequence: [Int]?
    public override var typeName: String { "swiftsweagent.models.extra.roulette.InterleavingModel" }

    public override init(config: JSONDict) throws {
        sequence = config.arrayValue("sequence").compactMap(\.int)
        var adjusted = config
        if adjusted["model_name"] == nil { adjusted["model_name"] = "interleaving" }
        try super.init(config: adjusted)
    }

    public override func selectModel() -> Model {
        guard !models.isEmpty else { fatalError("InterleavingModel requires at least one model") }
        let index: Int
        if let sequence, !sequence.isEmpty {
            index = sequence[callCount % sequence.count]
        } else {
            index = callCount % models.count
        }
        return models[max(0, min(models.count - 1, index))]
    }
}
