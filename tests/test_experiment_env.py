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
