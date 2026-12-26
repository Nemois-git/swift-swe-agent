# Plugins and hooks

`swift-swe-agent` reads [Mistral Vibe](https://github.com/mistralai/mistral-vibe)
plugins and runs their lifecycle hooks. A plugin written for Vibe loads here
without changes, and the hooks it ships fire at the same events.

Plugins contribute **hooks**. Vibe plugins may also declare skills, MCP
servers, knowledge, subagents, libraries, and connectors; this package reports
each of those as an unsupported component instead of ignoring it silently.

## Where plugins are found

| Scope | Path |
| --- | --- |
| Project | `<project>/.vibe/plugins/<name>/` |
| User | `$VIBE_HOME/plugins/<name>/` |

`VIBE_HOME` defaults to `~/.vibe`. A project plugin and a user plugin with the
same manifest `name` are one plugin: the project copy wins and the user copy is
not loaded, exactly as Vibe resolves them.

Hooks also load from the standalone Vibe hook files, in Vibe's order:

| Origin | Path |
| --- | --- |
| managed | `/Library/Application Support/MistralVibe/hooks.toml` (macOS), `/etc/mistral-vibe/hooks.toml` (Linux) |
| project | `<project>/.vibe/hooks.toml` |
| project plugin | `<project>/.vibe/plugins/<name>/ai.mistral.vibe/hooks.toml` |
| user | `$VIBE_HOME/hooks.toml` |
| user plugin | `$VIBE_HOME/plugins/<name>/ai.mistral.vibe/hooks.toml` |

Hooks of one event run in that order, then in declaration order inside a file.
A hook name repeated across files is a diagnostic, and the first file wins.

`mini-extra plugins` prints what was found, what is enabled, and every
diagnostic; `--json` prints the same as JSON.

## Manifest

A plugin root holds `plugin.json` in the Agent Plugins 1.0 format:

```json
{
  "$schema": "https://agent-plugins.org/schemas/1.0.0/plugin.schema.json",
  "name": "guard",
  "version": "1.0.0",
  "description": "Blocks destructive shell commands.",
  "extensions": {
    "ai.mistral.vibe": {
      "schemaVersion": 1,
      "displayName": "Guard"
    }
  }
}
```

`$schema` and `name` are required. A manifest with any other `$schema`, an
invalid name, or a reserved tool namespace is rejected. Unknown top-level
fields and unknown `ai.mistral.vibe` keys are warnings: the rest of the plugin
still loads.

The `name` must match `^[a-z0-9](?:[a-z0-9.-]*[a-z0-9])?$`, be 1 to 64
characters long, and contain neither `--` nor `..`.

### Enabling and disabling

A plugin loads unless it is turned off. Turn one off in either Vibe config
layer, with the manifest name:

```toml
disabled_plugins = ["noisy-plugin"]
enabled_plugins = ["guard"]
```

`$VIBE_HOME/config.toml` and `<project>/.vibe/config.toml` are both read; the
project layer decides before the user layer, and inside one layer `disabled_plugins`
wins. A plugin no layer lists keeps the `defaultEnabled` value of its Vibe
extension, which is `true` when unset.

## Diagnostics

Every problem is reported with the code Vibe uses for the same condition.

| Code | Severity | Meaning |
| --- | --- | --- |
| `plugin.manifest.invalid` | error | `plugin.json` is missing, unreadable, invalid, or has an invalid name |
| `plugin.schema.version_unsupported` | error | `$schema` is not Agent Plugins 1.0 |
| `plugin.namespace.reserved` | error | the tool namespace is one of Vibe's reserved names |
| `plugin.namespace.collision` | error | two plugins claim one tool namespace |
| `plugin.manifest.unknown_field` | warning | a field Agent Plugins 1.0 does not define is ignored |
| `plugin.extension.unknown_field` | warning | an unknown extension key is ignored, or an invalid value drops the extension |
| `plugin.hooks.invalid` | warning | a `hooks.toml` file is unreadable, or one entry is invalid and skipped |
| `plugin.component.unsupported` | warning | the plugin ships skills, MCP, knowledge, agents, libraries, or connectors |
| `plugin.compatibility.foreign_format_unsupported` | warning | the folder is a Claude Code, Codex, Kimi Code, or OpenCode plugin |
| `plugin.config.unreadable` | warning | a Vibe `config.toml` uses TOML this reader does not handle, so enablement is ignored |

A fatal diagnostic drops the plugin. The rest drop one component and keep the
plugin.

## Hooks

A hook entry declares when it runs, what it matches, and the shell line to run.

```toml
[[hooks]]
name = "deny-rm"
type = "pre_tool"
match = "re:bash|process_start"
strict = true
timeout = 30
description = "Blocks destructive removals"
command = "uv run python .vibe/hooks/guard_bash.py"
```

`name`, `type`, and `command` are required. `match` defaults to `*`, `timeout`
defaults to 60 seconds, and `strict` defaults to `false`.

### Events

| Type | When it runs in this package |
| --- | --- |
| `pre_agent` | once per run, after the task arrives and before the model reads it |
| `pre_llm` | before each model call |
| `post_llm` | after each model response, before its tools run |
| `post_agent` | once per run, after the agent finishes responding |
| `pre_tool` | per tool call, before the interactive approval prompt |
| `post_tool` | per tool call that actually ran, with `success` or `failure` |
| `notification` | when a run completes or fails; runs in the background and never blocks |
| `session_start` | when a run starts |
| `session_end` | when a run ends; runs in the background and never blocks |

`strict` is accepted only on `pre_agent`, `pre_llm`, `post_llm`, `pre_tool`,
and `post_tool`. On the other types it is a validation error, as in Vibe.

### Matching

`match` is a case-insensitive glob (`bash`, `read_*`), or a full-match regular
expression when it starts with `re:` (`re:bash|process_start`).

What `match` compares against depends on the type:

| Type | Matched value |
| --- | --- |
| `pre_tool`, `post_tool` | the tool name, which is `bash` in this package |
| `notification` | the notification type |
| `session_start` | the session source |
| `session_end` | the close reason |
| `pre_agent`, `pre_llm`, `post_llm`, `post_agent` | the agent name, which is `default` |

### Wire protocol

Each hook is spawned through `/bin/sh -c` in its working directory and receives
one JSON object on standard input:

```json
{
  "hook_event_name": "pre_tool",
  "session_id": "…",
  "parent_session_id": null,
  "transcript_path": "/path/to/last_run.traj.json",
  "cwd": "/path/to/project",
  "agent_name": "default",
  "tool_name": "bash",
  "tool_call_id": "call_1",
  "tool_input": {"command": "ls"}
}
```

The hook answers with its exit code and standard output:

| Exit | Output | Effect |
| --- | --- | --- |
| `0` | empty | pass, no action |
| `0` | a JSON object | act on `decision`, `reason`, `system_message`, and `hook_specific_output` |
| `0` | anything else | failure |
| non-zero, timeout, or spawn failure | — | failure, reason taken from stderr, then stdout, then the code |

```json
{
  "decision": "deny",
  "reason": "rm -rf is not allowed",
  "system_message": "guard blocked a command",
  "hook_specific_output": {
    "tool_input": {"command": "ls"},
    "prompt": "rewritten task",
    "additional_context": "extra text for the model"
  }
}
```

`hook_specific_output.tool_input` (`pre_tool`) and `hook_specific_output.prompt`
(`pre_agent`) rewrite the gated value, and rewrites compose: the next hook sees
what the previous one returned.

`post_llm` and `post_agent` each get their own budget of 3 retries per run, so a
retry request from one never silences the other. `hide_message` is accepted and
has no effect: a task a `pre_agent` hook blocks is never recorded, so there is
nothing left to hide.

A hook that fails without `strict` is logged and the gated action proceeds. With
`strict` the failure blocks instead: the tool call is denied, the turn ends, or
the model response is rejected.

`decision: "deny"` per type:

| Type | Effect |
| --- | --- |
| `pre_agent` | the run ends before the model sees the task |
| `pre_llm` | the turn ends and `reason` becomes its answer |
| `post_llm` | the response is discarded and the model retries with `reason` as feedback |
| `post_agent` | `reason` is injected as a retry message, up to 3 retries per run |
| `pre_tool` | the tool call is denied and `reason` is the error the model sees |
| `post_tool` | the model sees `reason` instead of the tool output |

### Plugin hook environment

A hook inherits the environment this process was started with, plus two variables for a plugin hook, and runs in the plugin root:

- `PLUGIN_ROOT`: the plugin's directory.
- `PLUGIN_DATA`: a writable folder for the plugin's own state, at
  `$VIBE_HOME/plugin-data/<plugin>-<hash>/`. It is derived from the install path
  and kept between runs, so write state there rather than next to the hook.

A standalone `hooks.toml` hook runs in the current working directory.

## Library use

The core library stays free of plugins. `DefaultAgent` accepts any
`HookDispatcher`:

```swift
import SwiftSWEAgent
import SwiftSWEAgentPlugins

let runtime = PluginRuntime()
let agent = DefaultAgent(model: model, tools: [BashTool(environment: LocalEnvironment())], config: [:], hooks: runtime.dispatcher)
```

## Compatibility boundaries

These are deliberate, and each is reported rather than hidden:

- Only hooks are run. Skills, MCP servers, knowledge, subagents, libraries, and
  connectors are reported as unsupported components.
- Plugins in foreign formats (Claude Code, Codex, Kimi Code, OpenCode) are not
  adapted. Only Agent Plugins 1.0 manifests load.
- There are no subagents, so `parent_session_id` is always `null` and the agent
  name is always `default`.
- `session_start` reports `startup` only, and `session_end` reports `exit` only.
  `notification` reports `turn_completed` and `turn_failed`; the approval and
  question notifications do not exist here.
- A `pre_tool` rewrite is validated against the tool once, after the whole
  chain, rather than after each rewriting hook.
- `post_llm` payloads carry `finish_reason` but no `usage` or `tool_calls`,
  which this agent records in its own message format.
- Plugins and hooks apply to `mini`. The benchmark runners compose their own
  agents and do not load them, so a benchmark measures the agent alone.
