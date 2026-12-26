# CLI reference

## `mini`

```text
mini [options]
```

Important options:

- `-m, --model NAME` — model name
- `-t, --task TEXT` — task/problem statement
- `-y, --yolo` — execute without action confirmation
- `-l, --cost-limit N` — cost limit; zero disables the limit
- `-c, --config SPEC` — config file or `key=value` override; repeatable
- `-o, --output PATH` — trajectory output path
- `--model-class CLASS`, `--agent-class CLASS`, `--environment-class CLASS`
- `--exit-immediately` — do not prompt for a follow-up task after submission
- `--no-plugins` — ignore Vibe plugins and their hooks for this run

## `mini-extra`

Subcommands:

- `config setup|set|unset|edit` — manage global configuration
- `plugins [--project DIR] [--json]` — list Vibe plugins, their hooks, and load diagnostics
- `inspect TRAJECTORY...` — print trajectory status, cost, and submission
- `swebench` — run a SWE-bench batch
- `swebench-single` — run one SWE-bench instance
- `programbench` — run ProgramBench instances from local JSON/JSONL

## `mini-hello-world`

A minimal example that constructs a LiteLLM-compatible model, local
environment, and default agent directly.
