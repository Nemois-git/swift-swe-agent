# Quick start

Install Swift 6.1 or newer, then build and test:

```bash
swift build
swift test
```

Configure the default model and credentials:

```bash
.build/debug/mini-extra config set MSWEA_MODEL_NAME anthropic/claude-sonnet-4-5
.build/debug/mini-extra config set ANTHROPIC_API_KEY '<your-key>'
```

Run the agent:

```bash
.build/debug/mini -t 'Create a hello-world Swift script'
```

Useful non-interactive flags:

```bash
.build/debug/mini -y --exit-immediately -l 2.0 -o run.traj.json -t 'Fix the tests'
```

Inspect the result:

```bash
.build/debug/mini-extra inspect run.traj.json
```
