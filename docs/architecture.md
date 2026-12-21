# Architecture

The package is split into small library targets so downstream projects can depend only on the layers they need.

```text
SwiftSWEAgent                 core protocols, agent loop, JSON, templating, serialization
SwiftSWEAgentTools            Bash tool implementation and Bash action parsing
SwiftSWEAgentEnvironments     local and sandboxed process execution implementations
SwiftSWEAgentProviders        deterministic, meta, and HTTP model implementations
SwiftSWEAgentRun              shared CLI, inspector, and benchmark utilities
```

Dependencies point inward: tools and environments depend only on core, providers depend on core and tools, run utilities depend on core, and the executables compose all of them. `SwiftSWEAgent` has no dependency on any concrete tool, environment, or provider implementation.

## Core protocols

- `Model` converts the linear message history into one assistant response.
- `Tool` validates and executes one model-proposed action and can expose OpenAI/Responses API schemas to model providers. A tool can throw `AgentInterrupt.submitted` to finish the loop.
- `ExecutionEnvironment` executes process-like actions for tools that need an external execution backend.
- `DefaultAgent` alternates model calls and tool execution until submission, interruption, or a cost/step/time limit.
- `InteractiveAgent` adds human, confirmation, and YOLO interaction modes.

A downstream package can implement `Model` and `Tool` using only `SwiftSWEAgent`; no filesystem, shell, Docker, or provider dependency is required. The agent passes its tool list to the model on every query, so provider implementations can advertise custom tool schemas and parse custom function calls. Actions select a tool with a `tool` or `tool_name` field. When an agent has exactly one tool, untagged actions default to that tool; otherwise they default to `bash` for compatibility.

## Bash and environments

`BashTool` lives in `SwiftSWEAgentTools`. It uses an `ExecutionEnvironment`, detects the submission marker, and exposes the OpenAI/Responses API Bash schemas. Text fenced blocks, OpenAI-style tool calls, and Responses API function-call parsing also live in that target.

`SwiftSWEAgentEnvironments` contains the concrete local, Docker/Podman, Singularity, Bubblewrap, Seatbelt, and SWE-ReX-Docker-compatible implementations. They are optional: a custom tool that does not interact with files or processes does not need this target.

## Providers and run utilities

`SwiftSWEAgentProviders` contains deterministic models, roulette/interleaving models, and the direct LiteLLM/OpenRouter/Portkey/Requesty HTTP adapters plus the model factory. `SwiftSWEAgentRun` contains YAML/bundled configuration loading, CLI helpers, trajectory inspection, benchmark progress, filtering, dataset, and prediction utilities.

Trajectories are serialized as JSON with model, agent, tool/environment, platform, cost, and message metadata. The package deliberately uses a small Swift-native templating engine for the Jinja subset used by the bundled YAML files: variables, dotted lookup, indexing and slicing, arithmetic, boolean expressions, `if`/`elif`/`else`, `set`, `is defined`, and the `length`, `int`, `string`, and `tojson` filters.
