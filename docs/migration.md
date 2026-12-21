# Swift migration notes

The repository no longer contains the Python package, pytest suite, or Python
build configuration. The replacement is a Swift Package Manager project.

## Preserved behavior

- Bash-only linear agent loop
- default and interactive agents
- local, Docker/Podman, Singularity, Bubblewrap, and Seatbelt command backends
- text actions, OpenAI-style tool calls, and Responses API function calls
- deterministic test models, roulette/interleaving meta-models, retry logic,
  multimodal content expansion, Anthropic message conversion, cache-control
  helpers, and trajectory serialization
- bundled YAML configuration resources and recursive `key=value` overrides
- SWE-bench filtering, slicing, deterministic shuffling, predictions files,
  batch progress tracking, and per-instance trajectories

## Current boundaries

- LiteLLM is represented by direct provider HTTP adapters rather than the
  complete LiteLLM provider/cost registry.
- SWE-ReX Modal and ConTree throw explicit unsupported-backend errors.
- The visual Textual inspector is replaced by a simpler terminal inspector.
- ProgramBench discovery is local-file based.

These boundaries are intentional explicit errors rather than silent emulation.
