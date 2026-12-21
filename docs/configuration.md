# Configuration

Global environment variables live in `~/.config/swift-swe-agent/.env` unless
`XDG_CONFIG_HOME` selects another root. Manage them with:

```bash
mini-extra config setup
mini-extra config set KEY value
mini-extra config unset KEY
mini-extra config edit
```

Runtime configuration is YAML. Built-in resources include `default.yaml`,
`mini.yaml`, `mini_textbased.yaml`, and benchmark configurations. A `-c` option
can name a bundled resource, an absolute/relative file, or a nested
`key=value` override. Later values recursively replace earlier values:

```bash
mini -c mini.yaml \
  -c model.model_kwargs.temperature=0 \
  -c agent.step_limit=50 \
  -t 'Repair the failing test'
```

Provider credentials are read from process environment variables or the global
`.env` file loaded at startup.
