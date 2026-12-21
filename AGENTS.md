# mini-swe-agent overview

mini-swe-agent implements a deliberately small AI software-engineering agent.
This repository is a Swift Package Manager project. The core agent library is
separate from the CLI executables.

```text
Sources/MiniSWEAgent/Agents         # Agent control flow and interactive behavior
Sources/MiniSWEAgent/Models         # Shared model interfaces and utilities
Sources/MiniSWEAgent/Utils          # Core protocols, JSON, templating, serialization
Sources/MiniSWEAgentTools           # Bash tool, schemas, action parsing, submission handling
Sources/MiniSWEAgentEnvironments    # Local and sandboxed command execution
Sources/MiniSWEAgentProviders       # Model implementations and provider adapters
Sources/MiniSWEAgentRun             # YAML configuration, CLI, inspector, benchmark support
Sources/MiniCLI                     # mini executable
Sources/MiniExtraCLI                # mini-extra executable
Sources/MiniHelloWorldCLI           # mini-hello-world executable
Tests/MiniSWEAgentTests             # XCTest suite
Tests/MiniSWEAgentCoreOnlyTests     # Core-only custom model/tool integration test
```

The project embraces polymorphism: every class should be simple, while
alternate implementations can be selected through configuration.

# Style guide

1. Target Swift 6.1 or newer.
2. Keep code concise, short, and minimal.
3. Prefer value types for configuration and small data structures; use classes
   only where identity, inheritance, or mutable runtime state is needed.
4. Use Swift Package Manager targets and XCTest; do not introduce another
   build system or test framework.
5. Keep comments to a minimum and only explain logically challenging behavior.
6. Do not catch exceptions unless the recovery behavior is explicit.
7. Not every exception has to be caught. Errors are a useful way to expose
   problems to users.
8. Prefer editing existing files and following surrounding style.
9. In most cases, avoid initializing variables only to pass them to a function;
   pass the expression directly.
10. Keep CLI executables thin. Reusable core behavior belongs in `MiniSWEAgent`;
    reusable tool, environment, provider/model, and run implementations belong in
    their respective library targets.

## Test style

1. Use XCTest.
2. Do not mock or patch anything unless explicitly asked.
3. Avoid trivial tests. Every test should cover at least one meaningful failure
   mode, preferably several.
4. Prefer direct end-to-end tests of deterministic models and real local shell
   execution over elaborate fixtures.
5. Skip tests that require unavailable optional system tools rather than making
   them fail unconditionally.

# Commit messages

Use the following format:

- `ci: description` for testing or workflow changes
- `dev: description` for development environment or agent-rule changes
- `fix(component): description` for bug fixes
- `feat(component): description` for new features
- `enh(component): description` for enhancements
- `docs: description` for documentation
- `ref(component): description` for refactoring
- `chore: description` for maintenance tasks

Descriptions should focus on intent, not implementation details.
Do not add `Co-authored-by: Cursor` lines or trailers.

## Components

Use these component names for `fix`, `feat`, `enh`, and `ref` commits:

- `models` — model interfaces and providers
- `agents` — default and interactive agents
- `env` — local, Docker, Singularity, Bubblewrap, Seatbelt, SWE-ReX-related behavior
- `config` — configuration resources or handling
- `run` — CLI entry points and shared run support
- `benchmarks` — benchmark runners and inspector
- `cli` — CLI argument handling
- `deps` — dependency updates
