# Architecture

The package is split into small library targets so downstream projects can depend only on the layers they need.

```text
SwiftSWEAgent                 core protocols, agent loop, JSON, templating, serialization
SwiftSWEAgentTools            Bash tool implementation and Bash action parsing
SwiftSWEAgentEnvironments     local and sandboxed process execution implementations
SwiftSWEAgentProviders        deterministic, meta, and HTTP model implementations
SwiftSWEAgentPlugins          Mistral Vibe plugin discovery and lifecycle hooks
SwiftSWEAgentRun              shared CLI, inspector, and benchmark utilities
```

Dependencies point inward: tools and environments depend only on core, providers depend on core and tools, plugin support depends only on core, run utilities depend on core, and the executables compose all of them. `SwiftSWEAgent` has no dependency on any concrete tool, environment, provider, or plugin implementation.

## Core protocols

- `Model` converts the linear message history into one assistant response.
- `Tool` validates and executes one model-proposed action and can expose OpenAI/Responses API schemas to model providers. A tool can throw `AgentInterrupt.submitted` to finish the loop.
- `ExecutionEnvironment` executes process-like actions for tools that need an external execution backend.
- `HookDispatcher` answers one lifecycle event, from `session_start` through `session_end`, with an outcome that can allow, deny, or rewrite the gated action. The agent holds it as an optional dependency, so a run without hooks behaves exactly as before.
- `DefaultAgent` alternates model calls and tool execution until submission, interruption, or a cost/step/time limit. It dispatches `pre_agent` and `session_start` before the first model call, `pre_llm` and `post_llm` around each call, `pre_tool` for the whole batch before any approval prompt, `post_tool` around each tool body, and `post_agent`, `notification`, and `session_end` as the run ends.
- `InteractiveAgent` adds human, confirmation, and YOLO interaction modes.

A downstream package can implement `Model` and `Tool` using only `SwiftSWEAgent`; no filesystem, shell, Docker, or provider dependency is required. The agent passes its tool list to the model on every query, so provider implementations can advertise custom tool schemas and parse custom function calls. Actions select a tool with a `tool` or `tool_name` field. When an agent has exactly one tool, untagged actions default to that tool; otherwise they default to `bash` for compatibility.

## Bash and environments

`BashTool` lives in `SwiftSWEAgentTools`. It uses an `ExecutionEnvironment`, detects the submission marker, and exposes the OpenAI/Responses API Bash schemas. Text fenced blocks, OpenAI-style tool calls, and Responses API function-call parsing also live in that target.

`SwiftSWEAgentEnvironments` contains the concrete local, Docker/Podman, Singularity, Bubblewrap, Seatbelt, and SWE-ReX-Docker-compatible implementations. They are optional: a custom tool that does not interact with files or processes does not need this target.

## Providers and run utilities

`SwiftSWEAgentProviders` contains deterministic models, roulette/interleaving models, and the direct LiteLLM/OpenRouter/Portkey/Requesty HTTP adapters plus the model factory. `SwiftSWEAgentRun` contains YAML/bundled configuration loading, CLI helpers, trajectory inspection, benchmark progress, filtering, dataset, and prediction utilities.

Trajectories are serialized as JSON with model, agent, tool/environment, platform, cost, and message metadata. The package deliberately uses a small Swift-native templating engine for the Jinja subset used by the bundled YAML files: variables, dotted lookup, indexing and slicing, arithmetic, boolean expressions, `if`/`elif`/`else`, `set`, `is defined`, and the `length`, `int`, `string`, and `tojson` filters.

## Plugins and hooks

`SwiftSWEAgentPlugins` reads Mistral Vibe plugin packages: it validates the Agent Plugins 1.0 manifest, resolves project and user scopes with Vibe's shadowing and enablement rules, and reports every problem with Vibe's diagnostic codes. It also carries a small TOML reader, because Vibe writes hook and config files in TOML and this package has no TOML dependency.

Hooks are the only Vibe component this package can run. Each hook is a shell line spawned in its own session with a JSON payload on standard input, so a timeout can take down everything it started. The agent depends on the `HookDispatcher` protocol only; `HookChain` is the implementation that orders hooks, applies matchers, merges decisions, and escalates failures when a hook sets `strict`. A run without a dispatcher takes exactly the same path as a run with no hooks.
