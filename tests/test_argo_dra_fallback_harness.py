"""scripts/validate_argo_dra_fallback.sh against a stub kubectl, in both claim shapes.

The harness runs Workflows on the GPU, so it is never run here against a cluster.
tests/fixtures/stub_kubectl_argo_dra_fallback.py answers each call; each scenario makes
one checked property false. opa and argo are stubs too: the render's policy and lint are
not what these tests check.
"""

import json
import os
import re
import subprocess
import sys
from pathlib import Path

import pytest

REPO = Path(__file__).resolve().parent.parent
SCRIPT = REPO / "scripts" / "validate_argo_dra_fallback.sh"
STUB = REPO / "tests" / "fixtures" / "stub_kubectl_argo_dra_fallback.py"
OPA = """case "$1" in
  version) echo "Version: 1.15.1" ;;
  eval) cat >/dev/null
        echo '{"result":[{"expressions":[{"value":{"allow":true,"deny":[],"violations":[]}}]}]}' ;;
  *) exit 1 ;;
esac"""
ARGO = """case "$1" in
  version) echo "argo: v4.1.7" ;;
  lint) echo "no linting errors found!" ;;
  *) exit 1 ;;
esac"""
SHAPE_FAIL = "FAIL: arm {}: expected the Pod's claim from the template's resourceClaims alone"
GPU_FAIL = "FAIL: arm free: expected gpu.nvidia.com, PATH=GPU and nvidia-smi naming the device"
CPU_FAIL = "FAIL: arm held: expected dra.cpu consuming dra.cpu/cpu=1 and PATH=CPU-FALLBACK"
REFUSED = "FAIL: preconditions not met; nothing was run"
CONTROLLER = "quay.io/argoproj/workflow-controller:{}"


def _run(
    tmp_path: Path, shape: str | None = None, arms: str = "free held", **scenario: object
) -> tuple[subprocess.CompletedProcess, list[list[str]]]:
    bin_dir = tmp_path / "bin"
    bin_dir.mkdir()
    tools = {
        "kubectl": f'exec "{sys.executable}" -I "{STUB}" "$@"',
        # The phase loop is bounded by its count and the stub orders the claim watch, so
        # sleep can return at once.
        "sleep": "exit 0",
        "opa": OPA,
        "argo": ARGO,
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
        "ARMS": arms,
        "STUB_STATE": str(tmp_path / "state.json"),
        "STUB_LOG": str(log),
        "STUB_SCENARIO": json.dumps(scenario),
    }
    if shape is not None:
        env["SHAPE"] = shape
    result = subprocess.run(  # noqa: S603
        ["bash", str(SCRIPT)], capture_output=True, text=True, timeout=120, env=env
    )
    calls = [json.loads(line)["args"] for line in log.read_text(encoding="utf-8").splitlines()]
    return result, calls


def _lines(out: str, prefix: str) -> list[str]:
    return [line for line in out.splitlines() if line.startswith(prefix)]


def test_the_native_shape_passes_every_check_and_shows_where_the_claim_came_from(tmp_path):
    result, calls = _run(tmp_path, shape="native")
    out = result.stdout

    assert result.returncode == 0, out
    assert _lines(out, "FAIL: ") == []
    assert "PASS: 6  FAIL: 0" in out
    assert " arms=free held shape=native" in out
    assert "  workflow-controller images: quay.io/argoproj/workflow-controller:v4.1.7\n" in out
    assert "=== render-argo --dra-fallback --argo-resource-claims --service-account" in out
    for arm in ("free", "held"):
        assert f"PASS: arm {arm}: the Pod's claim is the template's resourceClaims" in out
        assert f'claim statuses {{"compute":"step-claim-{arm}"}}' in out
    claims = '[{"name":"compute","resourceClaimTemplateName":"validation-gpu-real-gpu-inference-'
    assert f"  Workflow read back: step-1-gpu-detect resourceClaims {claims}" in out
    assert f"  Pod ARGO_TEMPLATE: resourceClaims {claims}" in out
    assert out.count("podSpecPatch at []") == 4
    assert sum(c[:2] == ["get", "pod"] and c[-2:] == ["-o", "json"] for c in calls) == 2


def test_the_default_shape_makes_the_same_calls_less_the_native_ones(tmp_path):
    """SHAPE unset keeps the registered argo-dra-fallback runs as they were: no controller
    read, no extra Pod read, no third check per arm."""
    (tmp_path / "native").mkdir()
    (tmp_path / "default").mkdir()
    native_run, native_calls = _run(tmp_path / "native", shape="native")
    default, default_calls = _run(tmp_path / "default")

    assert native_run.returncode == 0, native_run.stdout
    assert default.returncode == 0, default.stdout
    assert "PASS: 4  FAIL: 0" in default.stdout
    assert " arms=free held shape=podSpecPatch" in default.stdout
    assert "=== render-argo --dra-fallback --service-account" in default.stdout
    assert "Workflow read back" not in default.stdout
    assert "workflow-controller images" not in default.stdout

    def comparable(calls: list[list[str]], root: Path) -> list[str]:
        # Run-specific names and temporary paths differ; the watch runs in the background,
        # so its place in the log varies.
        text = [re.sub(r"/tmp\.\w+/", "/WORK/", " ".join(c).replace(str(root), "")) for c in calls]
        ns = next(c.split()[-1] for c in text if c.startswith("create namespace"))
        return [c.replace(ns, "NS") for c in text if "--watch" not in c]

    native = comparable(native_calls, tmp_path / "native")
    shared = [
        c
        for c in native
        if not c.startswith("get pods -A -o jsonpath")
        and not (c.startswith("get pod ") and c.endswith("-o json"))
    ]
    assert comparable(default_calls, tmp_path / "default") == shared
    assert len(shared) == len(native) - 3


@pytest.mark.parametrize(
    ("scenario", "why"),
    [
        # The server kept a podSpecPatch in place of the template's resourceClaims.
        ({"stored": "podSpecPatch"}, 'podSpecPatch at [".spec.templates[2].podSpecPatch"]'),
        # A workflow-level podSpecPatch, which the controller merges over the template's.
        ({"stored": "workflow_patch"}, 'podSpecPatch at [".spec.podSpecPatch"]'),
        # The claim is the Workflow's spec.resourceClaims, not the step template's.
        ({"stored": "workflow_claims"}, "step-1-gpu-detect resourceClaims null"),
        # The Workflow names another claim template than the one the Pod was built from.
        ({"stored": "edited"}, '"resourceClaimTemplateName":"other"'),
        # The claim, or the container's use of it, was changed before the Pod was built, so
        # the Workflow, ARGO_TEMPLATE and Pod agree with each other but not with the render.
        ({"stored": "rewritten"}, '"resourceClaimTemplateName":"other"'),
        ({"stored": "rewritten_container"}, 'main container claims [{"name":"compute","request"'),
        # The controller built the Pod from a template carrying a podSpecPatch.
        ({"argo_template": "podSpecPatch"}, "Pod ARGO_TEMPLATE: resourceClaims null"),
        ({"argo_template": "both"}, 'podSpecPatch at [".podSpecPatch"]'),
        ({"argo_template": "other_claims"}, '"resourceClaimTemplateName":"other"'),
        # Something merged over the Pod's claim and changed its template.
        ({"pod_claims": "other_template"}, '"resourceClaimTemplateName":"other"'),
    ],
)
def test_a_claim_not_from_the_step_template_fails_the_shape_check(tmp_path, scenario, why):
    result, _ = _run(tmp_path, shape="native", **scenario)
    out = result.stdout

    assert result.returncode == 1, out
    assert _lines(out, "FAIL: ") == [SHAPE_FAIL.format("free"), SHAPE_FAIL.format("held")]
    assert why in out
    assert "PASS: 4  FAIL: 2" in out


@pytest.mark.parametrize(
    ("scenario", "why"),
    [
        # The Pod has no claim: no spec.resourceClaims and no status.
        ({"pod_claims": "missing"}, "Pod spec.resourceClaims null"),
        # A CRD without the field pruned it, so neither the Workflow nor the Pod has a claim.
        ({"stored": "pruned"}, "Workflow read back: step-1-gpu-detect resourceClaims null"),
        # The Pod names the claim, but no ResourceClaim was made for it.
        ({"claim_status": "missing"}, "claim statuses {}"),
    ],
)
def test_a_missing_claim_fails_the_shape_and_device_checks(tmp_path, scenario, why):
    result, _ = _run(tmp_path, shape="native", **scenario)
    out = result.stdout

    assert result.returncode == 1, out
    assert _lines(out, "FAIL: ") == [
        GPU_FAIL, SHAPE_FAIL.format("free"), CPU_FAIL, SHAPE_FAIL.format("held")
    ]
    assert why in out
    assert "claim none: no allocation seen" in out


def test_a_main_container_without_the_claim_fails_the_shape_check(tmp_path):
    result, _ = _run(tmp_path, shape="native", main_claims="missing")
    out = result.stdout

    assert result.returncode == 1, out
    assert _lines(out, "FAIL: ") == [GPU_FAIL, SHAPE_FAIL.format("free"), SHAPE_FAIL.format("held")]
    assert "main container claims null" in out


@pytest.mark.parametrize("shape", [None, "native"])
def test_a_missing_claim_fails_the_device_checks_in_either_shape(tmp_path, shape):
    result, _ = _run(tmp_path, shape=shape, pod_claims="missing")
    fails = _lines(result.stdout, "FAIL: ")

    assert result.returncode == 1, result.stdout
    assert GPU_FAIL in fails and CPU_FAIL in fails


@pytest.mark.parametrize("shape", [None, "native"])
@pytest.mark.parametrize(
    ("alloc", "expected"),
    [
        ({"free": 'dra.cpu cpudevnuma000 {"dra.cpu/cpu":"1"}'}, GPU_FAIL),
        ({"held": "gpu.nvidia.com gpu-0 "}, CPU_FAIL),
        # The right driver without the one CPU the fallback leg asks for.
        ({"held": "dra.cpu cpudevnuma000 "}, CPU_FAIL),
    ],
)
def test_a_claim_on_the_wrong_driver_fails_in_either_shape(tmp_path, shape, alloc, expected):
    result, _ = _run(tmp_path, shape=shape, alloc=alloc)

    assert result.returncode == 1, result.stdout
    assert _lines(result.stdout, "FAIL: ") == [expected]


@pytest.mark.parametrize(
    "controllers",
    [
        [CONTROLLER.format("v4.0.1")],
        [CONTROLLER.format("v4.1.7"), CONTROLLER.format("v4.0.1")],
        [CONTROLLER.format("latest")],
        [CONTROLLER.format("v4.1.0-rc1")],
        [],
    ],
)
def test_the_native_shape_is_refused_unless_every_controller_is_v4_1_or_later(
    tmp_path, controllers
):
    result, calls = _run(tmp_path, shape="native", controllers=controllers)
    out = result.stdout

    assert result.returncode == 1, out
    for image in controllers:
        if not image.endswith(":v4.1.7"):
            assert f"  not v4.1.0 or later: {image} (" in out
    if not controllers:
        assert "  workflow-controller images: none\n" in out
    assert "SHAPE=native needs every workflow-controller at v4.1.0 or later" in out
    assert _lines(out, "FAIL: ") == [REFUSED]
    assert not any(c[0] in ("create", "apply") for c in calls)


@pytest.mark.parametrize(
    "image",
    [
        CONTROLLER.format("v4.1.0"),
        CONTROLLER.format("v4.1.7") + "@sha256:" + "ab" * 32,
        "registry.example:5000/argoproj/workflow-controller:v5.0.0",
    ],
)
def test_the_native_shape_runs_on_a_controller_at_v4_1_or_later(tmp_path, image):
    result, _ = _run(tmp_path, shape="native", arms="free", controllers=[image])

    assert result.returncode == 0, result.stdout
    assert "PASS: 3  FAIL: 0" in result.stdout


def test_a_controller_pinned_by_digest_alone_is_named_and_refused(tmp_path):
    image = "registry.example:5000/argoproj/workflow-controller@sha256:" + "ab" * 32
    result, calls = _run(tmp_path, shape="native", controllers=[image])
    out = result.stdout

    assert result.returncode == 1, out
    assert f"  workflow-controller images: {image}\n" in out
    assert f"  not v4.1.0 or later: {image} (digest only, no version tag)" in out
    assert _lines(out, "FAIL: ") == [REFUSED]
    assert not any(c[0] in ("create", "apply") for c in calls)


def test_the_default_shape_does_not_read_the_controller(tmp_path):
    result, calls = _run(tmp_path, arms="free", controllers=[CONTROLLER.format("v4.0.1")])

    assert result.returncode == 0, result.stdout
    assert not any("-A" in c and ".image" in " ".join(c) for c in calls)


def test_an_unknown_shape_is_refused(tmp_path):
    result, calls = _run(tmp_path, shape="resourceClaims")

    assert result.returncode == 1, result.stdout
    assert "unknown shape 'resourceClaims' (podSpecPatch, native)" in result.stdout
    assert not any(c[0] in ("create", "apply") for c in calls)


def test_a_namespace_left_behind_ends_the_run_at_exit_3(tmp_path):
    result, _ = _run(tmp_path, shape="native", arms="free", leak=True)

    assert result.returncode == 3, result.stdout
    assert "RESULT: PASS, CLEANUP FAILED" in result.stdout
    assert "cleanup: still present: namespace/argo-dra-r" in result.stderr
