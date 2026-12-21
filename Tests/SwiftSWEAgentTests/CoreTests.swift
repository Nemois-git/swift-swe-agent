// Copyright (c) 2025 Kilian A. Lieret and Carlos E. Jimenez
// Copyright (c) 2026 Jeongcheol Kim
// Licensed under the MIT License (SPDX-License-Identifier: MIT).

import Testing
import Foundation
@testable import SwiftSWEAgent
import SwiftSWEAgentRun
import SwiftSWEAgentEnvironments
import SwiftSWEAgentTools

@Suite(.serialized)
struct CoreTests {
    @Test
    func testRecursiveMergeDeeplyMergesAndSkipsUndefined() {
        let merged = recursiveMerge(
            ["a": ["x": 1, "y": 2], "b": 1, "c": .undefined],
            ["a": ["y": 3, "z": 4], "b": ["nested": true]]
        )
        #expect(merged["a"]?["x"] == 1)
        #expect(merged["a"]?["y"] == 3)
        #expect(merged["a"]?["z"] == 4)
        #expect(merged["b"]?["nested"] == true)
        #expect(merged["c"] == nil)
    }

    @Test
    func testJSONRoundTripAndLiteralAccessors() throws {
        let value = try JSONValue.parse(#"{"a":[1,true,2.5,"x",null],"b":{"c":"d"}}"#)
        #expect(value["b"]?["c"]?.string == "d")
        #expect(value["a"]?[0]?.int == 1)
        #expect(value["a"]?[1]?.bool == true)
        #expect(value["a"]?[2]?.double == 2.5)
        #expect(value["a"]?[4] == .null)
        let encoded = try value.jsonString(pretty: false)
        #expect(try JSONValue.parse(encoded) == value)
    }

    @Test
    func testTemplateVariablesArithmeticAndFilters() throws {
        let rendered = try renderTemplate(
            "{{ task }} {{ output.returncode }} {{ output.output | length }} {{ output.output[:3] }} {{ output.output[-2:] }} {{ ((wall - elapsed) / 60) | int }}",
            variables: [
                "task": "hello",
                "output": ["returncode": 0, "output": "abcdef"],
                "wall": 120,
                "elapsed": 30,
            ]
        )
        #expect(rendered == "hello 0 6 abc ef 1")
    }

    @Test
    func testTemplateConditionalsSetAndDefined() throws {
        let template = """
        {% if system == "Darwin" -%}
        mac
        {%- else -%}
        other
        {%- endif -%}
        {% set x = output.output | length - 2 %}{{ x }}
        {% if finish_reason is defined and finish_reason in ["length", "tool_calls"] -%}truncated{%- endif %}
        """
        let rendered = try renderTemplate(template, variables: ["system": "Linux", "output": ["output": "abcdef"], "finish_reason": "length"])
        #expect(rendered.contains("other"))
        #expect(rendered.contains("4"))
        #expect(rendered.hasSuffix("truncated"))
    }

    @Test
    func testTemplateStrictUndefinedThrows() {
        let error = #expect(throws: (any Error).self) { try renderTemplate("{{ missing.value }}", variables: [:]) }
        #expect(String(describing: error).contains("undefined"))
    }

    @Test
    func testKeyValueConfigSpecParsesJSONAndNestedKeys() throws {
        let parsed = try ConfigurationResolver.keyValueSpecToNestedDict("model.model_kwargs.temperature=0.5")
        #expect(parsed["model"]?["model_kwargs"]?["temperature"] == 0.5)
        let string = try ConfigurationResolver.keyValueSpecToNestedDict("model.model_name=anthropic/claude")
        #expect(string["model"]?["model_name"]?.string == "anthropic/claude")
    }

    @Test
    func testBundledYAMLConfigurationsLoad() throws {
        for name in ["mini.yaml", "default.yaml", "benchmarks/swebench.yaml"] {
            let path = try ConfigurationResolver.configPath(name)
            let config = try YAMLLoader.loadFile(path)
            #expect(config["agent"] != nil)
            #expect(config["model"] != nil)
        }
    }

    @Test
    func testDotEnvSetLoadAndUnset() throws {
        let path = NSTemporaryDirectory() + "mswea-test-env-\(UUID().uuidString)"
        try GlobalConfiguration.setKey("MSWEA_TEST_KEY", "value", path: path)
        let loaded = GlobalConfiguration.loadDotEnv(path: path)
        #expect(loaded["MSWEA_TEST_KEY"] == "value")
        try GlobalConfiguration.unsetKey("MSWEA_TEST_KEY", path: path)
        #expect(GlobalConfiguration.loadDotEnv(path: path)["MSWEA_TEST_KEY"] == nil)
    }

    @Test
    func testBundledTemplatesRenderForRepresentativeVariables() throws {
        for name in ["mini.yaml", "default.yaml", "benchmarks/swebench.yaml"] {
            let config = try getConfigFromSpec(name)
            let variables = recursiveMerge(
                config.dictValue("agent"),
                PlatformInfo.values,
                [
                    "task": "demo",
                    "output": ["output": "abcdef", "returncode": 0, "exception_info": ""],
                    "n_model_calls": 1,
                    "model_cost": 0.0,
                    "elapsed_seconds": 1,
                    "error": "bad",
                    "actions": [],
                    "finish_reason": "length",
                    "has_tool_calls": false,
                ]
            )
            for key in ["system_template", "instance_template"] {
                if let template = config.dictValue("agent")[key]?.string {
                    #expect(throws: Never.self, "\(name) \(key)") { try renderTemplate(template, variables: variables) }
                }
            }
            for key in ["observation_template", "format_error_template"] {
                if let template = config.dictValue("model")[key]?.string {
                    #expect(throws: Never.self, "\(name) \(key)") { try renderTemplate(template, variables: variables) }
                }
            }
        }
    }

    @Test
    func testMiniObservationTemplateProducesJSONAndTruncatesLongOutput() throws {
        let config = try getConfigFromSpec("mini.yaml")
        let template = config.dictValue("model")["observation_template"]?.string ?? ""
        let short = try renderTemplate(template, variables: ["output": ["output": "hello", "returncode": 0, "exception_info": ""]])
        let parsed = try JSONValue.parse(short)
        #expect(parsed["output"]?.string == "hello")
        #expect(parsed["returncode"]?.int == 0)

        let longOutput = String(repeating: "x", count: 10_100)
        let long = try renderTemplate(template, variables: ["output": ["output": .string(longOutput), "returncode": 0, "exception_info": ""]])
        let parsedLong = try JSONValue.parse(long)
        #expect(parsedLong["output_head"]?.string?.count == 5000)
        #expect(parsedLong["output_tail"]?.string?.count == 5000)
        #expect(parsedLong["elided_chars"]?.int == 100)
    }

}
