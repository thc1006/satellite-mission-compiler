"""scripts/validate_dra_drivers.sh against a stub kubectl.

The harness runs Pods on the GPU, so it is never run here against a cluster.
tests/fixtures/stub_kubectl_dra_drivers.py answers each call; most scenarios make one
property of check 3, the CUDA kernel, false. opa and nvidia-smi are stubs too.
"""

import json
import os
import subprocess
import sys
from pathlib import Path

import pytest
import yaml

REPO = Path(__file__).resolve().parent.parent
SCRIPT = REPO / "scripts" / "validate_dra_drivers.sh"
STUB = REPO / "tests" / "fixtures" / "stub_kubectl_dra_drivers.py"
OPA = """case "$1" in
  version) echo "Version: 1.15.1" ;;
  eval) cat >/dev/null
        echo '{"result":[{"expressions":[{"value":{"allow":true,"deny":[],"violations":[]}}]}]}' ;;
  *) exit 1 ;;
esac"""
SAMPLE_IMAGE = (
    "nvcr.io/nvidia/k8s/cuda-sample:vectoradd-cuda12.5.0-ubuntu22.04"
    "@sha256:7c7540bdf1f942d4fb6db97069fd6c289471b54ac29e3c7fcdf914cf77af7d41"
)
CHECKS_1_2 = [
    "PASS: check 1: nvidia-smi sees the GPU the claim was allocated",
    "PASS: check 2: the fallback template gave the GPU, then dra.cpu with dra.cpu/cpu=1",
    "PASS: check 2: each dra.cpu Pod is pinned to one CPU of its own, consuming dra.cpu/cpu=1",
    "PASS: check 2: the GPU Pod's CPU set no longer has either pinned CPU",
    "PASS: check 2: no FailedPrepareDynamicResources",
]
CUDA_PASS = "PASS: check 3: vectorAdd passed on the device check 1 found in the ResourceSlice"
CUDA_FAIL = "FAIL: check 3: expected vectorAdd to pass on the gpu.nvidia.com device of check 1"


def _run(tmp_path: Path, **scenario: object) -> tuple[subprocess.CompletedProcess, list[dict]]:
    bin_dir = tmp_path / "bin"
    bin_dir.mkdir()
    tools = {
        "kubectl": f'exec "{sys.executable}" -I "{STUB}" "$@"',
        # Every wait in the harness is bounded by a count, so sleep can return at once.
        "sleep": "exit 0",
        "opa": OPA,
        # The host's, under /usr/bin, would put its own GPU in the transcript.
        "nvidia-smi": "exit 0",
    }
    for name, body in tools.items():
        (bin_dir / name).write_text(f"#!/bin/sh\n{body}\n", encoding="utf-8")
        (bin_dir / name).chmod(0o755)
    log = tmp_path / "calls.jsonl"
    env = {
        "PATH": f"{bin_dir}{os.pathsep}/usr/bin{os.pathsep}/bin",
        "HOME": str(tmp_path),
        "TMPDIR": str(tmp_path),
        "KUBECONFIG": "/nonexistent/kubeconfig",
        "PYTHON_BIN": sys.executable,
        "STUB_STATE": str(tmp_path / "state.json"),
        "STUB_LOG": str(log),
        "STUB_SCENARIO": json.dumps(scenario),
    }
    result = subprocess.run(  # noqa: S603
        ["bash", str(SCRIPT)], capture_output=True, text=True, timeout=120, env=env
    )
    calls = [json.loads(line) for line in log.read_text(encoding="utf-8").splitlines()]
    return result, calls


def _verdicts(out: str) -> list[str]:
    return [line for line in out.splitlines() if line.startswith(("PASS: check", "FAIL: "))]


def _section(out: str) -> list[str]:
    lines = out.splitlines()
    start = lines.index("=== check 3: a CUDA kernel in a gpu.nvidia.com claim ===")
    return lines[start + 1 : lines.index("", start)]


def test_vectoradd_on_the_allocated_gpu_passes_and_prints_the_claim_and_log(tmp_path):
    result, calls = _run(tmp_path)
    out = result.stdout

    assert result.returncode == 0, out
    assert _verdicts(out) == [*CHECKS_1_2, CUDA_PASS]
    assert "PASS: 6  FAIL: 0" in out
    assert _section(out) == [
        "  claim: gpu.nvidia.com gpu-0",
        "  pod phase: Succeeded",
        "  vectorAdd: [Vector addition of 50000 elements]",
        "  vectorAdd: Copy input data from the host memory to the CUDA device",
        "  vectorAdd: CUDA kernel launch with 196 blocks of 256 threads",
        "  vectorAdd: Copy output data from the CUDA device to the host memory",
        "  vectorAdd: Test PASSED",
        "  vectorAdd: Done",
        CUDA_PASS,
    ]
    ns = next(c["args"][2] for c in calls if c["args"][:2] == ["create", "namespace"])
    pods = [yaml.safe_load(c["stdin"]) for c in calls if "kind: Pod" in c["stdin"]]
    sample = next(p for p in pods if p["metadata"]["name"] == "cuda-check")
    assert sample["spec"]["containers"][0]["image"] == SAMPLE_IMAGE
    assert sample["spec"]["containers"][0]["command"] == [
        "sh",
        "-c",
        "/cuda-samples/sample; rc=$?; sleep 30; exit $rc",
    ]
    assert sample["spec"]["resourceClaims"] == [
        {"name": "dev", "resourceClaimTemplateName": "single-gpu"}
    ]
    create = next(i for i, c in enumerate(calls) if "name: cuda-check" in c["stdin"])
    assert calls[create]["args"][:3] == ["create", "-n", ns]
    freed = next(i for i, c in enumerate(calls) if c["args"][:3] == ["delete", "pod", "fallback-1"])
    assert freed < create


@pytest.mark.parametrize(
    ("scenario", "why"),
    [
        # What vectorAdd prints when the binary has no code for the GPU's architecture.
        ({"sample_log": "no_kernel_image"}, "error code no kernel image is available"),
        ({"sample_log": "cuda_error"}, "error code CUDA driver version is insufficient"),
        # An error line fails the check even when the Pod Succeeded with "Test PASSED".
        ({"sample_log": "error_after_pass", "sample_phase": "Succeeded"}, "code=700"),
        ({"sample_log": "test_failed", "sample_phase": "Succeeded"}, "  vectorAdd: Test FAILED"),
        (
            {"sample_log": "bare_no_kernel_image", "sample_phase": "Succeeded"},
            "  vectorAdd: no kernel image is available for execution on the device",
        ),
        (
            {"sample_log": "verification_failed", "sample_phase": "Succeeded"},
            "  vectorAdd: Result verification failed at element 7!",
        ),
        ({"sample_phase": "Failed"}, "  pod phase: Failed"),
        (
            {"sample_log": "no_verdict", "sample_phase": "Succeeded"},
            "of 256 threads\nFAIL: check 3",
        ),
        # No claim, a claim on another driver, a claim on another device.
        ({"sample_claim": "missing"}, "  claim: not allocated \n"),
        ({"sample_alloc": 'dra.cpu cpudevnuma000 {"dra.cpu/cpu":"1"}'}, "  claim: dra.cpu cpu"),
        ({"sample_alloc": "gpu.nvidia.com gpu-1 "}, "  claim: gpu.nvidia.com gpu-1\n"),
    ],
)
def test_each_failure_of_the_cuda_kernel_fails_check_3_alone(tmp_path, scenario, why):
    result, _ = _run(tmp_path, **scenario)
    out = result.stdout

    assert result.returncode == 1, out
    assert _verdicts(out) == [*CHECKS_1_2, CUDA_FAIL]
    assert why in out
    assert "PASS: 5  FAIL: 1" in out


def test_a_device_the_resourceslice_does_not_name_fails_checks_1_and_3(tmp_path):
    result, _ = _run(tmp_path, slices="no_uuid")
    fails = [line for line in _verdicts(result.stdout) if line.startswith("FAIL: ")]

    assert result.returncode == 1, result.stdout
    assert fails == [
        "FAIL: check 1: expected nvidia-smi to list the allocated gpu.nvidia.com device",
        CUDA_FAIL,
    ]


@pytest.mark.parametrize("sample", ["gpu.example.com", "gpu.nvidia.com"])
def test_a_gpu_on_another_driver_fails_every_check_that_needs_gpu_nvidia_com(tmp_path, sample):
    """The ResourceSlice names gpu-0 under another driver. Check 3 also fails when its own
    claim is on gpu.nvidia.com, because check 1's device was the other driver's."""
    result, _ = _run(tmp_path, gpu_driver="gpu.example.com", sample_alloc=f"{sample} gpu-0 ")
    out = result.stdout

    assert result.returncode == 1, out
    assert f"  claim: {sample} gpu-0\n  pod phase: Succeeded" in out
    assert [line for line in _verdicts(out) if line.startswith("FAIL: ")] == [
        "FAIL: check 1: expected nvidia-smi to list the allocated gpu.nvidia.com device",
        "FAIL: check 2: expected gpu.nvidia.com, then dra.cpu consuming dra.cpu/cpu=1",
        CUDA_FAIL,
    ]


def test_an_allocated_gpu_claim_stops_the_run_before_anything_is_created(tmp_path):
    result, calls = _run(tmp_path, held=True)

    assert result.returncode == 1, result.stdout
    assert "  gpu.nvidia.com claims already allocated: 1" in result.stdout
    assert "FAIL: preconditions not met; nothing was run" in result.stdout
    assert not any(c["args"][0] in ("create", "apply") for c in calls)


@pytest.mark.parametrize(
    ("left", "why"),
    [
        (True, "cleanup: still present: namespace/dra-drivers-r"),
        ("unknown", "cleanup: could not check what run r"),
    ],
)
def test_a_namespace_left_behind_or_not_checked_ends_a_passing_run_at_exit_3(tmp_path, left, why):
    result, calls = _run(tmp_path, left=left)

    assert result.returncode == 3, result.stdout
    assert result.stdout.endswith(
        "PASS: 6  FAIL: 0\nRESULT: PASS, CLEANUP FAILED -- objects from this run may remain\n"
    )
    assert why in result.stderr
    assert sum(c["args"][:2] == ["delete", "namespace"] for c in calls) == 1


def test_a_failed_check_reads_fail_whatever_the_cleanup(tmp_path):
    result, _ = _run(tmp_path, left=True, sample_phase="Failed")

    assert result.returncode == 1, result.stdout
    assert result.stdout.endswith("PASS: 5  FAIL: 1\nRESULT: FAIL\n")
