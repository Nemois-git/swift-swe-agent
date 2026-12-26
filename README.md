# swift-swe-agent (Swift)

`swift-swe-agent` is a deliberately small software-engineering agent. The agent
uses only Bash, keeps a completely linear message history, and executes every
action as an independent process. This repository is maintained by Nemois as a Swift rewrite of the
original Python project. It remains available under the upstream MIT License,
with the original copyright and permission notices preserved in
[LICENSE.md](LICENSE.md).

## Requirements

- Swift 6.1 or newer
- Linux or macOS
- Bash for local execution
- Docker, Podman, Singularity/Apptainer, Bubblewrap, or Seatbelt only when using
  the corresponding environment backend

## Build and test

```bash
swift build
swift test
swift build -c release
```

Release executables are written to `.build/release/`:

- `mini` — main interactive CLI
- `mini-extra` — configuration, trajectory inspection, and benchmark commands
- `mini-hello-world` — minimal example entry point

For example:

```bash
cp .build/release/mini .build/release/mini-extra ~/.local/bin/
```

## Quick start

Configure a model and provider key:

```bash
mini-extra config set MSWEA_MODEL_NAME anthropic/claude-sonnet-4-5
mini-extra config set ANTHROPIC_API_KEY '<your-key>'
mini -t 'Create a small Swift hello-world program'
```

The global configuration file is `~/.config/swift-swe-agent/.env` by default.
Use `mini-extra config setup` for the interactive setup flow.

## Architecture

`SwiftSWEAgent` is the protocol-centered core target: downstream packages can implement custom `Model` and `Tool` types using only that library, with no filesystem, Docker, or provider dependency. The agent passes the configured tools to model implementations so custom tool schemas can be advertised to providers. Bash tools, execution environments, model providers, and run utilities are optional separate targets composed by the executables.

| Path | Purpose |
| --- | --- |
| `Sources/SwiftSWEAgent/Agents` | Agent control flow, including interactive mode |
| `Sources/SwiftSWEAgent/Models` | Shared model interfaces and utilities |
| `Sources/SwiftSWEAgent/Utils` | Core protocols, JSON, templating, logging, serialization |
| `Sources/SwiftSWEAgentTools` | Bash tool, tool schemas, action parsing, submission handling |
| `Sources/SwiftSWEAgentEnvironments` | Local and sandboxed command execution |
| `Sources/SwiftSWEAgentProviders` | Deterministic, meta, LiteLLM/OpenRouter/Portkey/Requesty model implementations and factory |
| `Sources/SwiftSWEAgentPlugins` | Mistral Vibe plugin discovery, manifests, and lifecycle hooks |
| `Sources/SwiftSWEAgentRun` | YAML configuration, shared CLI, inspector, and benchmark support |
| `Sources/MiniCLI` | `mini` executable |
| `Sources/MiniExtraCLI` | `mini-extra` executable |
| `Sources/MiniHelloWorldCLI` | `mini-hello-world` executable |
| `Tests/SwiftSWEAgentTests` | Swift Testing suite |
| `Tests/SwiftSWEAgentCoreOnlyTests` | Core-only custom model/tool integration test |

Swift library example:

```swift
import SwiftSWEAgent
import SwiftSWEAgentEnvironments
import SwiftSWEAgentProviders
import SwiftSWEAgentTools

let model = try ModelFactory.model(config: [
    "model_class": "litellm",
    "model_name": "anthropic/claude-sonnet-4-5",
])
let environment = LocalEnvironment()
let agent = DefaultAgent(model: model, tools: [BashTool(environment: environment)])
let result = try agent.run(task: "Write a sudoku game")
```

## Configuration

Built-in YAML configurations are packaged with the library. Select or override
them with repeated `-c/--config` arguments:

```bash
mini -c mini.yaml -c model.model_kwargs.temperature=0.2 -t 'Fix this bug'
```

Configuration specs can be file paths, bundled config names, or `key=value`
assignments. Later specs recursively override earlier specs.

## Plugins and hooks

Plugins written for [Mistral Vibe](https://github.com/mistralai/mistral-vibe)
load without changes, and the lifecycle hooks they ship run here too.
`swift-swe-agent` reads `plugin.json` manifests from `.vibe/plugins/` in the
project and `$VIBE_HOME/plugins/` in the user scope, honours Vibe's
`enabled_plugins` and `disabled_plugins` lists, and runs hooks from
`ai.mistral.vibe/hooks.toml`, `.vibe/hooks.toml`, and `$VIBE_HOME/hooks.toml`.

```bash
mini-extra plugins            # what was found, what is enabled, and diagnostics
mini-extra plugins --json     # the same, machine readable
mini --no-plugins -t 'Fix the failing test'   # run without plugins and hooks
```

Hooks cover the whole run: `session_start`, `pre_agent`, `pre_llm`,
`post_llm`, `pre_tool`, `post_tool`, `post_agent`, `notification`, and
`session_end`. They receive Vibe's JSON payload on standard input and answer
with a decision that can block a tool call, rewrite the task, or replace what
the model sees.

Plugins that declare skills, MCP servers, knowledge, subagents, libraries, or
connectors still load, but those components are reported as unsupported rather
than silently ignored. See [docs/plugins.md](docs/plugins.md) for the manifest
rules, diagnostic codes, and the exact hook contract.

## Benchmarks

```bash
mini-extra swebench-single --subset lite --split dev --instance 0 -m <model>
mini-extra swebench --subset lite --split dev -o results -w 4 -m <model>
```

SWE-bench instances can be loaded from the Hugging Face rows API or from local
JSON/JSONL files. ProgramBench accepts a local JSON/JSONL instance file.

## Compatibility notes

This is a source-level Swift rewrite rather than a wrapper around the Python
implementation. Most core behavior is preserved, but there are deliberate
compatibility boundaries:

- The LiteLLM-compatible implementation uses direct OpenAI-compatible,
  Anthropic Messages, OpenRouter, Requesty, and Portkey HTTP APIs. It does not
  embed LiteLLM's full provider or pricing database. Set `cost_per_call` when
  usage responses do not include cost, or set `cost_tracking` to
  `ignore_errors`.
- `swerex_modal` and `contree` are recognized but currently report an explicit
  unsupported-backend error because their proprietary SDKs do not have Swift
  equivalents.
- The inspector is a terminal-oriented summary inspector rather than the
  original Textual user interface.
- ProgramBench uses local instance files instead of the external Python package.

## Contact and security

- Security reports: vulnerability@nemois.com
- Privacy inquiries: privacy@nemois.com
- General support: support@nemois.com
- Maintainer: kimjc@nemois.com

See [docs/SECURITY.md](docs/SECURITY.md).

## Attribution

This project is a Swift port of the original
[mini-swe-agent](https://github.com/SWE-agent/mini-swe-agent) by the SWE-bench
and SWE-agent teams. If you use the underlying agent design in academic work,
cite the SWE-agent paper:

```bibtex
@inproceedings{yang2024sweagent,
  title={{SWE}-agent: Agent-Computer Interfaces Enable Automated Software Engineering},
  author={John Yang and Carlos E Jimenez and Alexander Wettig and Kilian Lieret and Shunyu Yao and Karthik R Narasimhan and Ofir Press},
  booktitle={The Thirty-eighth Annual Conference on Neural Information Processing Systems},
  year={2024},
  url={https://arxiv.org/abs/2405.15793}
}
```
