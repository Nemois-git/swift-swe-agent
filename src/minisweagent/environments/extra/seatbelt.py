"""
macOS Seatbelt sandboxing through `/usr/bin/sandbox-exec`.

The default policy focuses on filesystem-write isolation: commands keep read, process, and network access,
but can only write to the working directory, a private temporary directory, and configured writable paths.
Use `profile` to supply a custom SBPL policy. Because read and network access remain allowed, the default policy
is not a confidentiality boundary.

!!! warning
    This environment is experimental and only supported on macOS. `sandbox-exec` is deprecated by Apple, but remains available on current macOS releases.
"""

import logging
import os
import platform
import shutil
import signal
import subprocess
import tempfile
from pathlib import Path
from typing import Any

from pydantic import BaseModel

from minisweagent.exceptions import Submitted
from minisweagent.utils.serialize import recursive_merge

_BASE_PROFILE = """(version 1)
(deny default)
(allow file-read*)
(allow process-exec)
(allow process-fork)
(allow signal (target same-sandbox))
(allow process-info* (target same-sandbox))
(allow sysctl-read)
(allow network*)
(allow mach-lookup
  (global-name "com.apple.system.opendirectoryd.libinfo"))
(allow ipc-posix-sem)
(allow file-write-data
  (require-all
    (path "/dev/null")
    (vnode-type CHARACTER-DEVICE)))
"""


class SeatbeltEnvironmentConfig(BaseModel):
    cwd: str = ""
    """Working directory for the sandbox."""
    env: dict[str, str] = {}
    """Dictionary of environment variables to set in the sandbox."""
    timeout: int = 30
    """Timeout for the command in seconds."""
    executable: str = os.getenv("MSWEA_SEATBELT_EXECUTABLE", "/usr/bin/sandbox-exec")
    """Path to the sandbox-exec executable."""
    interpreter: list[str] = ["/bin/bash", "-c"]
    """Interpreter used to execute commands. The command is appended as the final argument."""
    writable_paths: list[str] = []
    """Additional paths that the default policy allows writes to. Relative paths are resolved against cwd."""
    profile: str = ""
    """Custom SBPL profile. If empty, a filesystem-write-isolating profile is generated."""


class SeatbeltEnvironment:
    def __init__(
        self, *, config_class: type = SeatbeltEnvironmentConfig, logger: logging.Logger | None = None, **kwargs
    ):
        """This class executes bash commands in a macOS Seatbelt sandbox and a separate working
        directory for each environment. See `SeatbeltEnvironmentConfig` for kwargs.
        """
        self.logger = logger or logging.getLogger("minisweagent.environment")
        self.config = config_class(**kwargs)
        self.working_dir = Path(tempfile.mkdtemp(prefix="minisweagent-"))
        self.temp_dir = Path(tempfile.mkdtemp(prefix="minisweagent-tmp-"))
        self._resolved_cwds: dict[str, str] = {}
        self._writable_roots: dict[str, list[str]] = {}

    def execute(self, action: dict, cwd: str = "", *, timeout: int | None = None) -> dict[str, Any]:
        """Execute a command in the Seatbelt sandbox and return the result as a dict."""
        command = action.get("command", "")
        logical_cwd = Path(cwd or self.config.cwd or self.working_dir).expanduser()
        if not logical_cwd.is_absolute():
            logical_cwd = Path.cwd() / logical_cwd
        cwd = self._resolve_cwd(str(logical_cwd))
        cmd = [
            self.config.executable,
            "-p",
            self._get_profile(str(logical_cwd)),
            *self._get_profile_params(str(logical_cwd)),
            "--",
            *self.config.interpreter,
            command,
        ]

        try:
            result = _run(
                cmd,
                cwd,
                os.environ
                | {"TMPDIR": str(self.temp_dir), "TMP": str(self.temp_dir), "TEMP": str(self.temp_dir)}
                | self.config.env,
                timeout or self.config.timeout,
            )
            output = {"output": result.stdout, "returncode": result.returncode, "exception_info": ""}
        except Exception as e:
            raw_output = getattr(e, "output", None)
            raw_output = (
                raw_output.decode("utf-8", errors="replace") if isinstance(raw_output, bytes) else (raw_output or "")
            )
            output = {
                "output": raw_output,
                "returncode": -1,
                "exception_info": f"An error occurred while executing the command: {e}",
                "extra": {"exception_type": type(e).__name__, "exception": str(e)},
            }
        self._check_finished(output)
        return output

    def _get_profile(self, cwd: str) -> str:
        if self.config.profile:
            return self.config.profile
        write_rules = "\n".join(
            f'  (subpath (param "WRITABLE_ROOT_{i}"))' for i in range(len(self._get_writable_roots(cwd)))
        )
        return _BASE_PROFILE + f"(allow file-write*\n{write_rules}\n)\n"

    def _get_profile_params(self, cwd: str) -> list[str]:
        if self.config.profile:
            return []
        return [
            argument
            for i, path in enumerate(self._get_writable_roots(cwd))
            for argument in ["-D", f"WRITABLE_ROOT_{i}={path}"]
        ]

    def _resolve_cwd(self, cwd: str) -> str:
        if cwd not in self._resolved_cwds:
            self._resolved_cwds[cwd] = str(Path(cwd).resolve())
        return self._resolved_cwds[cwd]

    def _get_writable_roots(self, cwd: str) -> list[str]:
        if cwd in self._writable_roots:
            return self._writable_roots[cwd]
        paths = []
        for path in [cwd, self.temp_dir, *self.config.writable_paths]:
            logical_path = Path(path).expanduser()
            if not logical_path.is_absolute():
                logical_path = Path(cwd) / logical_path
            for candidate in [str(logical_path), str(logical_path.resolve())]:
                if candidate not in paths:
                    paths.append(candidate)
        self._writable_roots[cwd] = paths
        return paths

    def _check_finished(self, output: dict):
        """Raises Submitted if the output indicates task completion."""
        lines = output.get("output", "").lstrip().splitlines(keepends=True)
        if lines and lines[0].strip() == "COMPLETE_TASK_AND_SUBMIT_FINAL_OUTPUT" and output["returncode"] == 0:
            submission = "".join(lines[1:])
            raise Submitted(
                {
                    "role": "exit",
                    "content": submission,
                    "extra": {"exit_status": "Submitted", "submission": submission},
                }
            )

    def cleanup(self):
        for path in [self.working_dir, self.temp_dir]:
            if path.exists():
                shutil.rmtree(path)

    def __del__(self):
        """Cleanup working_dir when object is destroyed."""
        self.cleanup()

    def get_template_vars(self, **kwargs) -> dict[str, Any]:
        return recursive_merge(self.config.model_dump(), platform.uname()._asdict(), kwargs)

    def serialize(self) -> dict:
        return {
            "info": {
                "config": {
                    "environment": self.config.model_dump(mode="json"),
                    "environment_type": f"{self.__class__.__module__}.{self.__class__.__name__}",
                }
            }
        }


def _run(command: list[str], cwd: str, env: dict[str, str], timeout: int) -> subprocess.CompletedProcess[str]:
    """Like subprocess.run, but kills the whole process group on timeout so no children are orphaned."""
    process = subprocess.Popen(
        command,
        text=True,
        cwd=cwd,
        env=env,
        encoding="utf-8",
        errors="replace",
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        start_new_session=True,
    )
    try:
        stdout, _ = process.communicate(timeout=timeout)
    except subprocess.TimeoutExpired:
        os.killpg(process.pid, signal.SIGKILL)
        stdout, _ = process.communicate()
        raise subprocess.TimeoutExpired(command, timeout, output=stdout)
    except KeyboardInterrupt:
        os.killpg(process.pid, signal.SIGKILL)
        process.communicate()
        raise
    return subprocess.CompletedProcess(command, process.returncode, stdout=stdout)
