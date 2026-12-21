import os
import platform
import shlex
import shutil
import signal
import subprocess
import sys
import tempfile
import time
from pathlib import Path

import pytest

from minisweagent.environments.extra.seatbelt import SeatbeltEnvironment, SeatbeltEnvironmentConfig, _run

requires_seatbelt = pytest.mark.skipif(
    platform.system() != "Darwin" or not shutil.which("sandbox-exec"), reason="macOS sandbox-exec not available"
)


@requires_seatbelt
def test_seatbelt_environment_execution_and_env():
    env = SeatbeltEnvironment(env={"TEST_VAR": "test_value"})

    try:
        assert env.execute({"command": "echo 'hello world'"})["returncode"] == 0
        result = env.execute({"command": "echo $TEST_VAR; echo $TMPDIR"})
        assert result["returncode"] == 0
        assert "test_value" in result["output"]
        assert str(env.temp_dir) in result["output"]
    finally:
        env.cleanup()


@requires_seatbelt
def test_seatbelt_environment_write_isolation():
    with tempfile.TemporaryDirectory() as work_dir, tempfile.TemporaryDirectory() as outside_dir:
        env = SeatbeltEnvironment(cwd=work_dir)
        allowed_file = Path(work_dir) / "allowed.txt"
        denied_file = Path(outside_dir) / "denied.txt"

        try:
            assert env.execute({"command": f"echo test > {shlex.quote(str(allowed_file))}"})["returncode"] == 0
            assert allowed_file.read_text().strip() == "test"

            result = env.execute({"command": f"touch {shlex.quote(str(denied_file))}"})
            assert result["returncode"] != 0
            assert not denied_file.exists()
        finally:
            env.cleanup()


@requires_seatbelt
def test_seatbelt_environment_cwd_override_and_timeout():
    with tempfile.TemporaryDirectory() as temp_dir:
        env = SeatbeltEnvironment(timeout=1)

        try:
            result = env.execute({"command": "pwd"}, cwd=temp_dir)
            assert result["returncode"] == 0
            assert str(Path(temp_dir).resolve()) in result["output"]

            result = env.execute({"command": "sleep 2"})
            assert result["returncode"] == -1
            assert result["extra"]["exception_type"] == "TimeoutExpired"
        finally:
            env.cleanup()


def test_seatbelt_environment_default_profile():
    env = SeatbeltEnvironment()

    try:
        cwd = str(env.working_dir.resolve())
        profile = env._get_profile(cwd)
        params = env._get_profile_params(cwd)
        assert profile.startswith("(version 1)")
        assert "(deny default)" in profile
        assert '(subpath (param "WRITABLE_ROOT_0"))' in profile
        assert '(path "/dev/null")' in profile
        assert f"WRITABLE_ROOT_0={cwd}" in params
        assert any(param.endswith(str(env.temp_dir.resolve())) for param in params)
    finally:
        env.cleanup()


def test_run_timeout_kills_process_group():
    with tempfile.TemporaryDirectory() as temp_dir:
        marker = Path(temp_dir) / "survived"
        command = ["/bin/bash", "-c", f"(sleep 2; echo survived > {shlex.quote(str(marker))}) & sleep 10"]

        with pytest.raises(subprocess.TimeoutExpired):
            _run(command, temp_dir, os.environ.copy(), 1)
        time.sleep(1.3)

        assert not marker.exists()


def test_run_keyboard_interrupt_kills_process_group():
    with tempfile.TemporaryDirectory() as temp_dir:
        marker = Path(temp_dir) / "survived"
        shell_command = f"(sleep 2; echo survived > {shlex.quote(str(marker))}) & sleep 10"
        script = """
import os
import sys
from minisweagent.environments.extra.seatbelt import _run
try:
    _run(["/bin/bash", "-c", sys.argv[2]], sys.argv[3], os.environ.copy(), 10)
except KeyboardInterrupt:
    sys.exit(42)
"""
        runner = subprocess.Popen([sys.executable, "-c", script, str(marker), shell_command, temp_dir])

        time.sleep(0.3)
        runner.send_signal(signal.SIGINT)
        assert runner.wait(timeout=5) == 42
        time.sleep(1.8)

        assert not marker.exists()


def test_seatbelt_environment_writable_roots_are_pinned():
    with tempfile.TemporaryDirectory() as base_dir:
        base = Path(base_dir)
        workspace = base / "workspace"
        target_one = base / "target-one"
        target_two = base / "target-two"
        for path in [workspace, target_one, target_two]:
            path.mkdir()
        cache_link = workspace / "cache"
        cache_link.symlink_to(target_one, target_is_directory=True)
        env = SeatbeltEnvironment(cwd=str(workspace), writable_paths=["cache"])

        try:
            first_params = env._get_profile_params(str(workspace))
            cache_link.unlink()
            cache_link.symlink_to(target_two, target_is_directory=True)
            second_params = env._get_profile_params(str(workspace))

            values = [param.split("=", 1)[1] for param in second_params if param.startswith("WRITABLE_ROOT_")]
            assert second_params == first_params
            assert str(target_one.resolve()) in values
            assert str(target_two.resolve()) not in values
        finally:
            env.cleanup()


def test_seatbelt_environment_independent_temp_dir_cleanup():
    env = SeatbeltEnvironment()
    working_dir = env.working_dir
    temp_dir = env.temp_dir

    assert working_dir.exists()
    assert temp_dir.exists()
    assert not temp_dir.is_relative_to(working_dir)

    env.cleanup()

    assert not working_dir.exists()
    assert not temp_dir.exists()


def test_seatbelt_environment_custom_profile_and_config():
    profile = "(version 1)\n(allow default)"
    config = SeatbeltEnvironmentConfig(
        executable="/custom/path/to/sandbox-exec",
        interpreter=["/bin/zsh", "-c"],
        writable_paths=["relative-cache", "/absolute-cache"],
        profile=profile,
    )
    env = SeatbeltEnvironment(**config.__dict__)

    try:
        assert env.config.executable == "/custom/path/to/sandbox-exec"
        assert env.config.interpreter == ["/bin/zsh", "-c"]
        assert env._get_profile(str(env.working_dir)) == profile
    finally:
        env.cleanup()


def test_seatbelt_environment_writable_paths_and_template_vars():
    with tempfile.TemporaryDirectory() as cwd:
        env = SeatbeltEnvironment(cwd=cwd, writable_paths=["cache"], env={"TEST_VAR": "test_value"})

        try:
            resolved_cwd = str(Path(cwd).resolve())
            params = env._get_profile_params(resolved_cwd)
            values = [param.split("=", 1)[1] for param in params if param.startswith("WRITABLE_ROOT_")]
            assert str(Path(resolved_cwd) / "cache") in values

            template_vars = env.get_template_vars()
            assert template_vars["env"]["TEST_VAR"] == "test_value"
            assert template_vars["timeout"] == 30
            assert "system" in template_vars
        finally:
            env.cleanup()
