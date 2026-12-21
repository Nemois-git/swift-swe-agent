# Benchmarks

## SWE-bench

Run one instance:

```bash
mini-extra swebench-single --subset lite --split dev --instance 0 -m MODEL
```

Run a batch:

```bash
mini-extra swebench --subset lite --split dev -o results -w 4 -m MODEL
```

Useful batch options include `--filter REGEX`, `--slice START:END:STEP`,
`--shuffle`, `--redo-existing`, `--environment-class`, and repeated `--config`.
Predictions are written to `preds.json`; individual trajectories are written in
per-instance directories.

Dataset names are mapped for `full`, `lite`, `multimodal`, `verified`, and
`test`. Any other value is treated as a Hugging Face dataset name or a local
JSON/JSONL path.

## ProgramBench

```bash
mini-extra programbench --dataset instances.jsonl -o results -m MODEL
```

ProgramBench currently expects local instance files rather than the original
external Python package.
