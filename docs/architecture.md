# Architecture

`MiniSWEAgent` is the reusable core library target. Model and provider
implementations live in the separate `MiniSWEAgentProviders` library target.
`MiniSWEAgent` has no dependency on provider implementations, so another package
can depend only on the core, implement the public `Model` or
`ExecutionEnvironment` protocols, and plug those implementations into the agent
loop. The `mini`, `mini-extra`, and `mini-hello-world` executable targets depend
on both libraries and contain no agent logic of their own.

Core concepts mirror the original project. The core target owns the protocols,
agent loop, environments, action parsing, configuration, serialization, and
benchmark support; the provider target owns deterministic, meta, and direct HTTP
model implementations plus the model factory:

- `Model` converts the linear message history into one assistant response.
- `ExecutionEnvironment` executes a Bash action and returns output, return
  code, and exception metadata.
- `DefaultAgent` alternates model calls and action execution until submission,
  interruption, or a cost/step/time limit.
- `InteractiveAgent` adds human, confirmation, and YOLO interaction modes.

Actions can be represented as text fenced blocks, OpenAI-style tool calls, or
Responses API function calls. Trajectories are serialized as JSON with model,
agent, environment, platform, cost, and message metadata.

The package deliberately uses a small Swift-native templating engine for the
Jinja subset used by the bundled YAML files: variables, dotted lookup,
indexing and slicing, arithmetic, boolean expressions, `if`/`elif`/`else`,
`set`, `is defined`, and the `length`, `int`, `string`, and `tojson` filters.
