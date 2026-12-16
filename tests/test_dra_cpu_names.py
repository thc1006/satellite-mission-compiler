"""The CPU leg's DeviceClass and capacity key, which dra-driver-cpu 0.4.0 renames."""

import json
import os
import subprocess
import sys

import pytest
import yaml

from orbital_mission_compiler.compiler import (
    DraCpuNames,
    compile_plan_to_intents,
    load_mission_plan,
    render_resource_claim_templates,
    write_individual_workflows,
)

GPU_FALLBACK = "configs/mission_plans/sample_gpu_cpu_fallback.yaml"
V040 = DraCpuNames(device_class="cpu.kubernetes.io", capacity_key="cpu")


def _legs(rct: dict) -> dict[str, dict]:
    (request,) = rct["spec"]["spec"]["devices"]["requests"]
    return {leg["name"]: leg for leg in request["firstAvailable"]}


def _argo_rct(tmp_path, **kwargs) -> dict:
    (path,) = write_individual_workflows(
        GPU_FALLBACK, tmp_path, enforce_policy=False, dra_fallback=True, **kwargs
    )
    docs = list(yaml.safe_load_all(path.read_text(encoding="utf-8")))
    return next(d for d in docs if d["kind"] == "ResourceClaimTemplate")


def _kueue_rct(**kwargs) -> dict:
    intent = compile_plan_to_intents(load_mission_plan(GPU_FALLBACK))[0]
    templates = render_resource_claim_templates(intent, dra_fallback=True, **kwargs)
    return next(t for t in templates if "firstAvailable" in str(t))


def test_the_default_is_dra_driver_cpu_0_3(tmp_path):
    for rct in (_argo_rct(tmp_path), _kueue_rct()):
        assert _legs(rct)["cpu"] == {
            "name": "cpu",
            "deviceClassName": "dra.cpu",
            "capacity": {"requests": {"dra.cpu/cpu": "1"}},
        }


def test_the_0_4_names_reach_both_routes_and_leave_the_gpu_leg_alone(tmp_path):
    for rct in (_argo_rct(tmp_path, dra_cpu=V040), _kueue_rct(dra_cpu=V040)):
        legs = _legs(rct)
        assert legs["cpu"] == {
            "name": "cpu",
            "deviceClassName": "cpu.kubernetes.io",
            "capacity": {"requests": {"cpu": "1"}},
        }
        assert legs["gpu"] == {"name": "gpu", "deviceClassName": "gpu.nvidia.com"}


@pytest.mark.parametrize("name", ["Cpu.Kubernetes.io", "cpu_class", "-cpu", "cpu.", "a" * 254, ""])
def test_a_device_class_that_is_not_a_dns_subdomain_is_refused(name):
    with pytest.raises(ValueError, match="CPU DeviceClass"):
        DraCpuNames(device_class=name)


@pytest.mark.parametrize("key", ["cpu", "_cpu", "dra.cpu/cpu", "Dra.Cpu/cpu", "x" * 32])
def test_a_qualified_name_is_accepted(key):
    assert DraCpuNames(capacity_key=key).capacity_key == key


@pytest.mark.parametrize(
    "key",
    ["cpu-count", "1cpu", "x" * 33, "/cpu", "dra.cpu/", "dra_cpu/cpu", "a/b/c",
     "d" * 64 + "/cpu", ""],
)
def test_a_capacity_key_that_is_not_a_qualified_name_is_refused(key):
    with pytest.raises(ValueError, match="CPU capacity key"):
        DraCpuNames(capacity_key=key)


def _cli(*args: str) -> subprocess.CompletedProcess:
    env = {**os.environ, "PYTHONPATH": os.pathsep.join(["src", "."])}
    return subprocess.run(
        [sys.executable, "-m", "orbital_mission_compiler.cli", *args],
        capture_output=True, text=True, env=env, check=False,
    )


@pytest.mark.parametrize("command", ["render-argo", "render-kueue"])
def test_the_flags_render_the_0_4_names(tmp_path, command):
    result = _cli(
        command, "--input", GPU_FALLBACK, "--output-dir", str(tmp_path),
        "--policy-engine", "baseline", "--dra-fallback",
        "--dra-cpu-device-class", "cpu.kubernetes.io", "--dra-cpu-capacity-key", "cpu",
    )
    assert result.returncode == 0, result.stderr
    assert json.loads(result.stdout)["status"] in {"ok", "projected"}
    text = "".join(p.read_text(encoding="utf-8") for p in tmp_path.glob("*.yaml"))
    assert "deviceClassName: cpu.kubernetes.io" in text and "dra.cpu" not in text


@pytest.mark.parametrize(
    "flags,message",
    [
        (["--dra-fallback", "--dra-cpu-device-class", "CPU"], "--dra-cpu-device-class"),
        (["--dra-fallback", "--dra-cpu-capacity-key", "cpu-count"], "--dra-cpu-capacity-key"),
        (["--dra-cpu-device-class", "cpu.kubernetes.io"], "needs --dra-fallback"),
        (["--dra-cpu-capacity-key", "cpu"], "needs --dra-fallback"),
    ],
)
@pytest.mark.parametrize("command", ["render-argo", "render-kueue"])
def test_bad_flags_are_usage_errors_and_write_nothing(tmp_path, command, flags, message):
    out = tmp_path / "out"
    result = _cli(command, "--input", GPU_FALLBACK, "--output-dir", str(out),
                  "--policy-engine", "baseline", *flags)
    assert result.returncode == 2
    assert message in result.stderr and "Traceback" not in result.stderr
    assert not out.exists()
