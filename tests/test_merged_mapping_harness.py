"""scripts/explore_kueue_merged_mapping.sh against a stub kubectl.

The harness rewrites Kueue's cluster-wide configuration, so it is never run here
against a cluster. tests/fixtures/stub_kubectl_merged_mapping.py answers each call
with canned objects; each scenario makes one checked property false.
"""

import json
import os
import subprocess
import sys
from pathlib import Path

import pytest

REPO = Path(__file__).resolve().parent.parent
SCRIPT = REPO / "scripts" / "explore_kueue_merged_mapping.sh"
STUB = REPO / "tests" / "fixtures" / "stub_kubectl_merged_mapping.py"
ORIG, NEW = "7d7b79c7b5", "57cf96f574"
BACK_POD = f"kueue-controller-manager-{ORIG}-znhd9"
NEW_POD = f"kueue-controller-manager-{NEW}-h97tn"
PULL_ERROR = {"ready": "False", "reason": "ErrImagePull", "message": "503 Service Unavailable"}
NOT_BACK = f"FAIL: restore: the controller is not back on ReplicaSet {ORIG} alone with the lease"


def _run(tmp_path: Path, **scenario: object) -> tuple[subprocess.CompletedProcess, list[dict]]:
    bin_dir = tmp_path / "bin"
    bin_dir.mkdir()
    kubectl = bin_dir / "kubectl"
    kubectl.write_text(f'#!/bin/sh\nexec "{sys.executable}" -I "{STUB}" "$@"\n', encoding="utf-8")
    # The waits are bounded by poll counts, so an instant sleep keeps them bounded.
    sleep = bin_dir / "sleep"
    sleep.write_text("#!/bin/sh\nexit 0\n", encoding="utf-8")
    for f in (kubectl, sleep):
        f.chmod(0o755)
    backup = tmp_path / "backup"
    backup.mkdir()
    log = tmp_path / "calls.jsonl"
    result = subprocess.run(  # noqa: S603
        ["bash", str(SCRIPT)],
        capture_output=True,
        text=True,
        timeout=300,
        env={
            "PATH": f"{bin_dir}{os.pathsep}/usr/bin{os.pathsep}/bin",
            "HOME": str(tmp_path),
            "TMPDIR": str(tmp_path),
            "KUBECONFIG": "/nonexistent/kubeconfig",
            "PYTHON_BIN": sys.executable,
            "KUEUE_BACKUP_DIR": str(backup),
            "STUB_STATE": str(tmp_path / "state.json"),
            "STUB_LOG": str(log),
            "STUB_SCENARIO": json.dumps(scenario),
        },
    )
    calls = [json.loads(line) for line in log.read_text(encoding="utf-8").splitlines()]
    return result, calls


def _fails(out: str) -> list[str]:
    return [line for line in out.splitlines() if line.startswith("FAIL: ")]


def _patches(calls: list[dict]) -> list[str]:
    """The kind of each object patched, in order."""
    return [
        c["args"][c["args"].index("patch") + 1].split("/")[0] for c in calls if "patch" in c["args"]
    ]


def _index(calls: list[dict], *words: str, start: int = 0) -> int:
    return next(
        i for i, c in enumerate(calls) if i >= start and all(w in " ".join(c["args"]) for w in words)
    )


def test_every_check_passes_when_every_property_holds(tmp_path):
    result, calls = _run(tmp_path)
    out = result.stdout

    assert result.returncode == 0, out
    assert _fails(out) == []
    assert "PASS: 9  FAIL: 0" in out
    assert f"kueue-controller-manager-{ORIG}-xvsw8: loaded {LOADED_ORIG}" in out
    assert f"{BACK_POD}: loaded {LOADED_ORIG}" in out
    assert (
        "PASS: restore: every controller container ran before the change or logged the"
        " backup's deviceClassMappings" in out
    )
    assert "  kueue image    : registry.k8s.io/kueue/kueue:v0.21.1" in out
    assert "pulled registry.k8s.io/kueue/kueue:v0.21.1 on node-1" in out
    for when in ("before the change", "after the change", "after the restore"):
        assert f"controller imageID {when}: kueue-controller-manager-" in out
    assert "probe A: GPU free: the Pod's device is from gpu.nvidia.com" in out
    assert "probe B: GPU held by a Pod outside Kueue: the Pod's device is from dra.cpu" in out
    assert "Running/Running cpu=100m dra.accelerator=1" in out
    # Of 6 readings one is Pending and one Succeeded; only the 4 Running ones count.
    assert "usage dra.accelerator=1 in 4 of 4 readings while the Pod ran" in out
    assert "Kueue configuration: restored" in out
    # The old controller Pod, still deleting, held the merged-mapping check back one poll.
    assert f"{ORIG} Ready=True deleting" in out
    assert _patches(calls) == ["configmap", "configmap", "deployment"]
    assert _index(calls, "kueue-image-pull") < _index(calls, "patch")
    # The restore goes out before the wait for the namespace to go.
    restore = _index(calls, "patch", "configmap", start=_index(calls, "patch") + 1)
    assert restore < _index(calls, "wait", "--for=delete", "namespace/")


@pytest.mark.parametrize(
    ("pull", "why"),
    [
        ("outage", "could not be pulled now"),
        # The pull fails only on node-1, where the controller runs.
        ("controller_node", "could not be pulled now"),
        ("digest", "now pulls registry.k8s.io/kueue/kueue@sha256:9f00"),
    ],
)
def test_an_image_that_cannot_be_pulled_now_changes_nothing(tmp_path, pull, why):
    result, calls = _run(tmp_path, pull=pull)
    out = result.stdout

    assert result.returncode == 1, out
    assert why in out
    assert _fails(out) == ["FAIL: preconditions not met; nothing was changed"]
    assert "Kueue configuration: not changed by this run" in out
    assert _patches(calls) == []
    assert not any("rollout" in c["args"] for c in calls)
    assert list((tmp_path / "backup").iterdir()) == []


def test_a_controller_not_settled_before_the_change_changes_nothing(tmp_path):
    result, calls = _run(tmp_path, lease_before="kueue-controller-manager-x-y")
    out = result.stdout

    assert result.returncode == 1, out
    assert f"the controller is not settled on ReplicaSet {ORIG}" in out
    assert _fails(out) == ["FAIL: preconditions not met; nothing was changed"]
    assert _patches(calls) == []
    assert not any("kueue-image-pull" in " ".join(c["args"]) for c in calls)


def test_a_restart_without_a_new_replicaset_fails_and_restores(tmp_path):
    result, calls = _run(tmp_path, no_new_rs=True)
    out = result.stdout

    assert result.returncode == 1, out
    assert _fails(out) == [f"FAIL: the restart gave no new ReplicaSet (current: {ORIG})"]
    assert _patches(calls) == ["configmap", "configmap", "deployment"]
    assert "Kueue configuration: restored" in out


def test_a_controller_pod_that_is_not_ready_is_not_ready(tmp_path):
    result, calls = _run(tmp_path, new_pod=PULL_ERROR)
    out = result.stdout

    assert result.returncode == 1, out
    assert _fails(out) == ["FAIL: controller not Ready with the merged mapping after 300s"]
    assert f"{NEW_POD} {NEW} Ready=False ErrImagePull; lease {NEW_POD}" in out
    assert "=== probe A" not in out
    assert "Kueue configuration: restored" in out


def test_a_deleting_controller_pod_is_not_ready(tmp_path):
    result, _ = _run(tmp_path, back_pod={"deleting": True})
    out = result.stdout

    assert result.returncode == 1, out
    assert _fails(out) == [NOT_BACK + " after 300s"]
    assert f"{BACK_POD} {ORIG} Ready=True deleting; lease {BACK_POD}" in out


@pytest.mark.parametrize("phase", ["changed", "restored"])
def test_a_lease_held_by_no_controller_pod_is_not_ready(tmp_path, phase):
    result, calls = _run(tmp_path, **{f"lease_{phase}": "kueue-controller-manager-x-y"})
    out = result.stdout

    assert result.returncode == 1, out
    if phase == "changed":
        assert _fails(out) == ["FAIL: controller not Ready with the merged mapping after 300s"]
        assert "=== probe A" not in out
        # The failure after the change still restores.
        assert _patches(calls) == ["configmap", "configmap", "deployment"]
        assert "Kueue configuration: restored" in out
    else:
        assert _fails(out) == [NOT_BACK + " after 300s"]
        assert "Kueue configuration: NOT restored" in out


def test_a_merged_mapping_pod_left_by_the_restore_is_not_restored(tmp_path):
    """Every Pod Ready and the restored one leading: only the ReplicaSet tells them apart."""
    result, _ = _run(tmp_path, restore_leaves_merged=True)
    out = result.stdout

    assert result.returncode == 1, out
    assert _fails(out) == [NOT_BACK + " after 300s"]
    assert f"{NEW_POD} {NEW} Ready=True; lease {BACK_POD}" in out
    assert "Kueue configuration: NOT restored" in out


STALE = "not shown to run the backup's deviceClassMappings"
LOADED_ORIG = "dra.gpu.nvidia.com=gpu.nvidia.com dra.cpu=dra.cpu"
XVSW8, Q2W8R = f"kueue-controller-manager-{ORIG}-xvsw8", f"kueue-controller-manager-{ORIG}-q2w8r"


@pytest.mark.parametrize(
    ("stuck", "stale_pod", "seen"),
    [
        # The original container, untouched since before the change: judged by its identity,
        # as its log may have rotated past the entry.
        ("none", None, "the container that ran before the change"),
        # Restarted after the restore write and logged the backup's mappings.
        ("late_restored", None, f"loaded {LOADED_ORIG}"),
        # Restarted, or recreated by the ReplicaSet, while the ConfigMap was merged.
        ("restarted", XVSW8, "loaded dra.accelerator=gpu.nvidia.com,dra.cpu"),
        ("recreated", Q2W8R, "loaded dra.accelerator=gpu.nvidia.com,dra.cpu"),
        # Started after the write, but bound the merged file before kubelet refreshed it.
        ("late_merged", XVSW8, "loaded dra.accelerator=gpu.nvidia.com,dra.cpu"),
        # Nothing to judge by: fail closed.
        ("late_no_entry", XVSW8, "no Configuration loaded entry in its log"),
        ("late_garbled", XVSW8, "Configuration loaded entry unparseable: JSONDecodeError"),
    ],
)
def test_a_controller_that_loaded_other_mappings_is_not_restored(tmp_path, stuck, stale_pod, seen):
    """The merged rollout is stuck on a pull, so the original Pod serves through the change.

    A container started in that window, or after the restore before kubelet refreshed the
    ConfigMap volume, loads the merged mapping though its Pod has the original
    pod-template-hash and leads. Only its "Configuration loaded" log entry tells.
    """
    result, _ = _run(tmp_path, stuck=stuck, rotated=stuck == "none")
    out = result.stdout

    assert result.returncode == 1, out
    assert seen in out[out.index("=== restore ==="):]
    merged_fail = "FAIL: controller not Ready with the merged mapping after 300s"
    if stale_pod is None:
        assert _fails(out) == [merged_fail]
        assert "Kueue configuration: restored" in out
    else:
        assert _fails(out) == [merged_fail, f"FAIL: restore: {stale_pod} {STALE}"]
        assert ALL_CLEAN not in out
        assert f"kubectl -n kueue-system delete pod {stale_pod}" in _advice(out)


READ_ERROR = "could not read its log: error: error from server (InternalError)"
ROTATED = "kubelet rotates a container log at"
ROTATED_WHY = "containerLogMaxSize (10Mi by default) and kubectl logs reads only the current"
ALL_CLEAN = "PASS: restore: every controller container ran before the change or logged"


def test_a_controller_log_that_cannot_be_read_after_the_restore_is_not_a_missing_entry(tmp_path):
    result, _ = _run(tmp_path, stuck="late_unreadable")
    out = result.stdout
    restore = out[out.index("=== restore ==="):]

    assert result.returncode == 1, out
    assert f"{XVSW8}: {READ_ERROR}" in restore
    assert "no Configuration loaded entry" not in restore
    assert ALL_CLEAN not in restore
    assert _fails(out) == [
        "FAIL: controller not Ready with the merged mapping after 300s",
        f"FAIL: restore: could not read the log of {XVSW8} so its mappings are unknown",
    ]
    advice = _advice(out)
    assert f"kubectl -n kueue-system logs {XVSW8} -c manager | grep -m1" in advice
    assert f"delete pod {XVSW8}" not in advice


@pytest.mark.parametrize(
    ("log_before", "said"),
    [
        ("none", f"{XVSW8}: no Configuration loaded entry in its log; nothing will be changed."),
        ("merged", "not the live ConfigMap's; nothing will be changed"),
        ("garbled", "Configuration loaded entry unparseable: JSONDecodeError, not the live"),
        ("unreadable", f"{XVSW8}: {READ_ERROR}"),
    ],
)
def test_a_controller_whose_log_cannot_show_its_mappings_changes_nothing(
    tmp_path, log_before, said
):
    """Kueue logs the entry once at start at V(1). Without it, as below --zap-log-level=1 or
    after the log rotated, the restore check could not pass."""
    result, calls = _run(tmp_path, log_before=log_before)
    out = result.stdout

    assert result.returncode == 1, out
    assert said in out
    assert _fails(out) == ["FAIL: preconditions not met; nothing was changed"]
    assert _patches(calls) == []
    # The rotation advice is for a log read whole that lacks the entry, not a failed read.
    assert (ROTATED in out) == (log_before == "none")
    assert (ROTATED_WHY in out) == (log_before == "none")
    assert (f"kubectl -n kueue-system delete pod {XVSW8}" in out) == (log_before == "none")


def _advice(out: str) -> str:
    """The advice after a failed restore, which always names the Pods and the lease holder."""
    advice = out[out.index("Kueue configuration: NOT restored"):]
    assert "controller Pods, ReplicaSet 7d7b79c7b5 wanted alone:" in advice
    assert "lease c1f6bfd2.kueue.x-k8s.io holder: kueue-controller-manager-" in advice
    return advice


def test_a_restore_whose_pull_fails_says_what_it_saw_and_how_to_watch(tmp_path):
    """The merged-mapping Pod keeps running and leading while the restored Pod cannot pull."""
    result, _ = _run(
        tmp_path, restore_leaves_merged=True, back_pod=PULL_ERROR, lease_restored=NEW_POD
    )
    out = result.stdout

    assert result.returncode == 1, out
    assert _fails(out) == [NOT_BACK + " after 300s"]
    # The spec and data checks alone would have called this restored.
    assert "PASS: restore: the live configmap data equals the backup" in out
    assert "PASS: restore: the live deployment spec equals the backup" in out
    advice = _advice(out)
    assert "Both patches were applied" in advice
    assert f"{BACK_POD} ReplicaSet {ORIG} Ready=False waiting ErrImagePull: 503" in advice
    assert f"{NEW_POD} ReplicaSet {NEW} Ready=True" in advice
    assert f"holder: {NEW_POD}_" in advice
    assert "get pods -l control-plane=controller-manager -w" in advice
    # Its JSON test expects the merged text, which the ConfigMap no longer holds.
    assert "restore-configmap.json" not in advice
    assert "restore-deployment.json" not in advice


@pytest.mark.parametrize("deploy_fails", [False, True])
def test_a_configmap_that_cannot_be_restored_keeps_the_deployment(tmp_path, deploy_fails):
    """A controller rolled back onto the merged ConfigMap would load the merged mapping."""
    result, calls = _run(
        tmp_path, restore_cm_patch_fails=True, restore_deploy_patch_fails=deploy_fails
    )
    out = result.stdout

    assert result.returncode == 1, out
    assert _patches(calls) == ["configmap"] * 6
    assert _fails(out) == [
        "FAIL: restore: the ConfigMap is not restored, so the controller was left on the"
        " merged mapping",
        "FAIL: restore: the live configmap data differs from the backup",
        "FAIL: restore: the live deployment spec differs from the backup",
    ]
    advice = _advice(out)
    assert f"{NEW_POD} ReplicaSet {NEW} Ready=True" in advice
    cm = advice.index("patch configmap kueue-manager-config --type=json --patch-file")
    deploy = advice.index("patch deployment kueue-controller-manager --type=json --patch-file")
    restart = advice.index("delete pod -l control-plane=controller-manager")
    assert cm < deploy < restart
    assert "get pods -l control-plane=controller-manager -w" not in advice


def test_a_configmap_patch_that_fails_once_is_retried(tmp_path):
    result, calls = _run(tmp_path, restore_cm_patch_fails=1)

    assert result.returncode == 0, result.stdout
    assert _patches(calls) == ["configmap", "configmap", "configmap", "deployment"]
    assert "Kueue configuration: restored" in result.stdout


def test_a_failed_apply_is_restored_through_the_backup_comparison(tmp_path):
    """The restore patch's JSON test fails on a ConfigMap the apply never changed."""
    result, calls = _run(tmp_path, apply_cm_patch_fails=True)
    out = result.stdout

    assert result.returncode == 1, out
    assert _fails(out) == ["FAIL: could not apply the change"]
    assert _patches(calls) == ["configmap"] * 6 + ["deployment"]
    assert "Kueue configuration: restored" in out


def test_a_failed_deployment_patch_leaves_the_merged_controller_and_says_so(tmp_path):
    result, calls = _run(tmp_path, restore_deploy_patch_fails=True)
    out = result.stdout

    assert result.returncode == 1, out
    assert _patches(calls) == ["configmap", "configmap"] + ["deployment"] * 5
    assert _fails(out) == [
        "FAIL: restore: the Deployment is not patched back, so the controller was left on the"
        " merged mapping",
        "FAIL: restore: the live deployment spec differs from the backup",
    ]
    advice = _advice(out)
    assert f"{NEW_POD} ReplicaSet {NEW} Ready=True" in advice
    assert "The ConfigMap is restored, but the controller started on the merged mapping" in advice
    assert "patch deployment kueue-controller-manager --type=json --patch-file" in advice
    assert "restore-configmap.json" not in advice
    assert "get pods -l control-plane=controller-manager -w" not in advice


def test_a_configmap_changed_by_someone_else_needs_a_controller_restart(tmp_path):
    result, _ = _run(tmp_path, cm_drift=True)
    out = result.stdout

    assert result.returncode == 1, out
    assert _fails(out) == ["FAIL: restore: the live configmap data differs from the backup"]
    advice = _advice(out)
    assert f"{BACK_POD} ReplicaSet {ORIG} Ready=True" in advice
    assert "after correcting it, restart the controller:" in advice
    assert "delete pod -l control-plane=controller-manager" in advice
    assert "restore-configmap.json" not in advice


@pytest.mark.parametrize(
    ("scenario", "running"),
    [
        ({"usage": "zero"}, 4),
        ({"usage": "pending"}, 4),
        # 10 is not 1.
        ({"usage": "ten"}, 4),
        # Usage at 1 on every read, but the Pod moved Pending to Running across the first
        # reading and Running to Succeeded across the second.
        ({"usage": "always", "phases": ["Pending", "Running", "Running", "Succeeded"]}, 0),
    ],
)
def test_usage_must_read_one_while_the_pod_runs(tmp_path, scenario, running):
    result, _ = _run(tmp_path, **scenario)
    usage_fails = [f for f in _fails(result.stdout) if "showed dra.accelerator=1" in f]

    assert result.returncode == 1, result.stdout
    assert [f.split(":")[1] for f in usage_fails] == [" probe A", " probe B"]
    assert all(f"none of {running} readings while the Pod ran" in f for f in usage_fails)


def test_a_pod_that_never_runs_records_the_scheduler_message(tmp_path):
    result, _ = _run(tmp_path, phases=["Pending"])
    out = result.stdout

    assert result.returncode == 1, out
    assert "probe-pod-1 PodScheduled: Unschedulable: 0/2 nodes are available" in out
    assert "probe-pod-2 PodScheduled: Unschedulable: 0/2 nodes are available" in out


@pytest.mark.parametrize(
    ("key", "device", "failed"),
    [
        ("device_a", "dra.cpu", "FAIL: probe A: GPU free: the Pod's device is from dra.cpu,"
         " not gpu.nvidia.com"),
        ("device_b", "gpu.nvidia.com", "FAIL: probe B: GPU held by a Pod outside Kueue: the"
         " Pod's device is from gpu.nvidia.com, not dra.cpu"),
    ],
)
def test_a_pod_on_the_wrong_device_fails_its_probe(tmp_path, key, device, failed):
    result, _ = _run(tmp_path, **{key: device})

    assert result.returncode == 1, result.stdout
    assert _fails(result.stdout) == [failed]


def test_a_leftover_object_ends_a_passing_run_at_exit_3(tmp_path):
    result, _ = _run(tmp_path, leak=True)
    out = result.stdout

    assert result.returncode == 3, out
    assert "cleanup: still present: clusterqueue.kueue.x-k8s.io/" in out
    assert "RESULT: PASS, CLEANUP FAILED" in out
