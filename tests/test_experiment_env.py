"""The stack lines the live-cluster harnesses print through scripts/experiment_env.py."""

import importlib.util
import sys
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
_spec = importlib.util.spec_from_file_location("_experiment_env", REPO / "scripts" / "experiment_env.py")
env = importlib.util.module_from_spec(_spec)
sys.modules[_spec.name] = env
_spec.loader.exec_module(env)


def _slice(driver: str, *devices: dict) -> dict:
    return {"spec": {"driver": driver, "devices": list(devices)}}


def test_scope_counts_nodes_gpus_and_numa_nodes():
    slices = [
        _slice("gpu.nvidia.com", {"name": "gpu-0"}),
        _slice("dra.cpu", {"name": "cpudevnuma000", "attributes": {
            "dra.cpu/numaNodeID": {"int": 0}, "resource.kubernetes.io/numaNode": {"int": 0}}}),
    ]
    assert env.scope([{}], slices) == "one node, one GPU, one NUMA node"


def test_scope_says_when_no_driver_publishes_numa_nodes():
    slices = [_slice("gpu.nvidia.com", {"name": "gpu-0"}, {"name": "gpu-1"})]
    assert env.scope([{}, {}], slices) == "two nodes, two GPUs, NUMA nodes not published"


def test_device_class_mappings_reads_the_kueue_configuration():
    config = (
        "resources:\n  deviceClassMappings:\n"
        "  - name: dra.gpu.nvidia.com\n    deviceClassNames: [gpu.nvidia.com]\n"
        "  - name: dra.cpu\n    deviceClassNames: [dra.cpu]\n"
    )
    assert env.device_class_mappings(config) == "dra.gpu.nvidia.com=gpu.nvidia.com dra.cpu=dra.cpu"
    assert env.device_class_mappings("health: {}\n") == "none"


def _numa_slice(node: str, *ids: int) -> dict:
    devices = [{"name": f"cpu{i}", "attributes": {"dra.cpu/numaNodeID": {"int": i}}} for i in ids]
    return {"spec": {"driver": "dra.cpu", "nodeName": node, "devices": devices}}


def test_scope_counts_numa_nodes_per_node():
    nodes = [{}, {}]
    assert env.scope(nodes, [_numa_slice("a", 0), _numa_slice("b", 0)]) == (
        "two nodes, 0 GPUs, one NUMA node per node"
    )
    assert env.scope(nodes, [_numa_slice("a", 0, 1), _numa_slice("b", 0)]) == (
        "two nodes, 0 GPUs, NUMA nodes a: 2, b: 1"
    )


def test_runc_binary_is_the_default_runtimes():
    v3 = "io.containerd.cri.v1.runtime"
    base = {"plugins": {v3: {"containerd": {
        "default_runtime_name": "runc",
        "runtimes": {"runc": {"options": {"BinaryName": ""}},
                     "nvidia": {"options": {"BinaryName": "/usr/bin/nvidia-container-runtime"}}},
    }}}}
    assert env.runc_binary([base]) == "runc"
    imported = {"plugins": {v3: {"containerd": {"runtimes": {"runc": {"options": {
        "BinaryName": "/usr/local/libexec/runc/v1.6.0/runc"}}}}}}}
    assert env.runc_binary([base, imported]) == "/usr/local/libexec/runc/v1.6.0/runc"
    v2 = {"plugins": {"io.containerd.grpc.v1.cri": {"containerd": {
        "default_runtime_name": "nvidia",
        "runtimes": {"nvidia": {"options": {"BinaryName": "/usr/bin/nvidia-container-runtime"}}},
    }}}}
    assert env.runc_binary([v2]) == "/usr/bin/nvidia-container-runtime"


def _fake_opa(directory: Path, body: str) -> Path:
    directory.mkdir(parents=True, exist_ok=True)
    exe = directory / "opa"
    exe.write_text(f"#!/bin/sh\n{body}\n", encoding="utf-8")
    exe.chmod(0o755)
    return exe


def test_opa_line_gives_the_version_and_the_resolved_binary(tmp_path, monkeypatch):
    real = _fake_opa(tmp_path / "real", 'echo "Version: 1.15.1"; echo "Build Commit: x"')
    (tmp_path / "bin").mkdir()
    (tmp_path / "bin" / "opa").symlink_to(real)
    monkeypatch.setenv("PATH", str(tmp_path / "bin"))
    assert env.opa_version() == f"1.15.1 ({real})"


def test_opa_line_says_when_there_is_no_opa_or_no_version(tmp_path, monkeypatch):
    monkeypatch.setenv("PATH", str(tmp_path))
    assert env.opa_version() == "not on PATH"
    broken = _fake_opa(tmp_path, "exit 1")
    assert env.opa_version() == f"unknown (opa version exited 1) ({broken})"


def test_the_opa_argument_prints_only_the_opa_line(tmp_path, monkeypatch, capsys):
    def no_cluster(*args):
        raise AssertionError("read the cluster")

    monkeypatch.setattr(env, "_kubectl_json", no_cluster)
    monkeypatch.setattr(env, "opa_version", lambda: "1.15.1 (/opt/opa)")
    env.main(["opa"])
    assert capsys.readouterr().out == "  opa            : 1.15.1 (/opt/opa)\n"


def test_the_full_block_ends_with_the_opa_line(monkeypatch, capsys):
    monkeypatch.setattr(env, "_kubectl_json", lambda *args: None)
    monkeypatch.setattr(env, "_image", lambda selector: "unknown")
    monkeypatch.setattr(env, "_helm_release", lambda chart: "no helm release")
    monkeypatch.setattr(env, "opa_version", lambda: "1.15.1 (/opt/opa)")
    env.main([])
    assert capsys.readouterr().out.splitlines()[-1] == "  opa            : 1.15.1 (/opt/opa)"
