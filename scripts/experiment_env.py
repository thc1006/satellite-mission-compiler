#!/usr/bin/env python3
"""Print the stack a live-cluster experiment ran on, as `label : value` lines.

The harnesses run it inside their environment block and list it among their
inputs, so its digest is checked like theirs. What it cannot read prints as
unknown; host-only facts are read only when a node is this host. With the
argument `opa` it prints only the opa line, for harnesses with their own block.
"""

from __future__ import annotations

import glob
import json
import os
import shutil
import socket
import subprocess
import sys
import tomllib
from pathlib import Path

import yaml

UNKNOWN = "unknown"
_WORDS = {1: "one", 2: "two", 3: "three"}


def _run(*argv: str) -> str | None:
    try:
        proc = subprocess.run(argv, capture_output=True, text=True, timeout=30)
    except (OSError, subprocess.TimeoutExpired):
        return None
    return proc.stdout if proc.returncode == 0 else None


def _kubectl_json(*args: str) -> dict | None:
    out = _run("kubectl", *args, "-o", "json")
    try:
        return json.loads(out) if out else None
    except json.JSONDecodeError:
        return None


def count_words(n: int, noun: str) -> str:
    """`one node`, `two GPUs`: the scope line is read by people, not parsed."""
    return f"{_WORDS.get(n, n)} {noun}{'' if n == 1 else 's'}"


def scope(nodes: list[dict], slices: list[dict]) -> str:
    gpus = sum(
        len(s["spec"].get("devices", []))
        for s in slices
        if s["spec"].get("driver") == "gpu.nvidia.com"
    )
    numa: dict[str, set] = {}
    for s in slices:
        for d in s["spec"].get("devices", []):
            attrs = d.get("attributes", {})
            for key in ("resource.kubernetes.io/numaNode", "dra.cpu/numaNodeID"):
                if key in attrs:
                    numa.setdefault(s["spec"].get("nodeName", ""), set()).add(attrs[key].get("int"))
    counts = {len(ids) for ids in numa.values()}
    if not numa:
        per_node = "NUMA nodes not published"
    elif len(counts) == 1:
        per_node = count_words(counts.pop(), "NUMA node") + (" per node" if len(nodes) > 1 else "")
    else:
        per_node = "NUMA nodes " + ", ".join(f"{n}: {len(ids)}" for n, ids in sorted(numa.items()))
    return ", ".join([count_words(len(nodes), "node"), count_words(gpus, "GPU"), per_node])


def device_class_mappings(config_text: str) -> str:
    conf = yaml.safe_load(config_text) or {}
    found = (conf.get("resources") or {}).get("deviceClassMappings") or []
    return " ".join(f"{m['name']}={','.join(m['deviceClassNames'])}" for m in found) or "none"


def _helm_release(chart_prefix: str) -> str:
    if not shutil.which("helm"):
        return "helm not on PATH"
    releases = json.loads(_run("helm", "list", "-A", "-o", "json") or "[]")
    for r in releases:
        if r.get("chart", "").startswith(chart_prefix + "-"):
            values = _run("helm", "get", "values", r["name"], "-n", r["namespace"], "-o", "json")
            return f"chart {r['chart']}, values {(values or UNKNOWN).strip()}"
    return "no helm release"


def _image(selector: str) -> str:
    pods = _kubectl_json("get", "pods", "-A", "-l", selector) or {"items": []}
    return pods["items"][0]["spec"]["containers"][0]["image"] if pods["items"] else UNKNOWN


def _merge(base: dict, over: dict) -> dict:
    out = dict(base)
    for key, value in over.items():
        both = isinstance(value, dict) and isinstance(out.get(key), dict)
        out[key] = _merge(out[key], value) if both else value
    return out


def runc_binary(configs: list[dict]) -> str:
    """The binary containerd's default runtime runs; later configs override earlier ones."""
    merged: dict = {}
    for conf in configs:
        merged = _merge(merged, conf)
    plugins = merged.get("plugins", {})
    # Config version 3 and later (this host has 4) name the CRI table as below; 2 as the fallback.
    cri = plugins.get("io.containerd.cri.v1.runtime") or plugins.get(
        "io.containerd.grpc.v1.cri", {}
    )
    runtime = cri.get("containerd", {})
    name = runtime.get("default_runtime_name") or "runc"
    options = runtime.get("runtimes", {}).get(name, {}).get("options", {})
    return options.get("BinaryName") or "runc"


def _runc() -> str:
    main_conf = Path("/etc/containerd/config.toml")
    try:
        first = tomllib.loads(main_conf.read_text(encoding="utf-8"))
        imports = [
            Path(p)
            for pattern in first.get("imports", [])
            # containerd reads a relative import against the main config's directory.
            for p in sorted(glob.glob(str(main_conf.parent / pattern)))
        ]
        configs = [first, *(tomllib.loads(p.read_text(encoding="utf-8")) for p in imports)]
    except (OSError, tomllib.TOMLDecodeError) as exc:
        return f"{UNKNOWN} ({exc})"
    binary = runc_binary(configs)
    version = (_run(binary, "--version") or UNKNOWN).splitlines()[0]
    return f"{binary}: {version}"


def opa_version() -> str:
    """The Version line of `opa version` and the binary it came from, resolved.

    The same as provenance.opa_version; this script runs without the package on
    sys.path, so it keeps its own copy.
    """
    binary = shutil.which("opa")
    if binary is None:
        return "not on PATH"
    real = os.path.realpath(binary)
    try:
        proc = subprocess.run([binary, "version"], capture_output=True, text=True, timeout=30)
    except (OSError, subprocess.SubprocessError) as exc:
        return f"unknown ({exc}) ({real})"
    if proc.returncode != 0:
        return f"unknown (opa version exited {proc.returncode}) ({real})"
    for line in proc.stdout.splitlines():
        if line.startswith("Version:"):
            return f"{line.split(':', 1)[1].strip()} ({real})"
    return f"unknown (no Version line) ({real})"


def _host_gpu() -> str:
    fields = "name,uuid,driver_version,clocks.gr,clocks.max.gr,clocks.mem,clocks.max.mem"
    out = _run("nvidia-smi", f"--query-gpu={fields}", "--format=csv,noheader")
    return out.strip().replace("\n", "; ") if out else "no nvidia-smi output"


def main(argv: list[str]) -> None:
    if argv == ["opa"]:
        print(f"  {'opa':<15}: {opa_version()}")
        return
    if argv:
        raise SystemExit(f"usage: experiment_env.py [opa], got {' '.join(argv)}")
    version = _kubectl_json("version") or {}
    nodes = (_kubectl_json("get", "nodes") or {"items": []})["items"]
    slices = (_kubectl_json("get", "resourceslices") or {"items": []})["items"]
    kueue = _kubectl_json("get", "deployment", "-n", "kueue-system", "kueue-controller-manager")
    manager = (
        next(
            (c for c in kueue["spec"]["template"]["spec"]["containers"] if c["name"] == "manager"),
            {},
        )
        if kueue
        else {}
    )
    config = _kubectl_json("get", "configmap", "-n", "kueue-system", "kueue-manager-config")
    argo = (_kubectl_json("get", "deployments", "-n", "argo") or {"items": []})["items"]
    on_host = any(n["metadata"]["name"] == socket.gethostname() for n in nodes)

    rows = [
        ("kubectl client", version.get("clientVersion", {}).get("gitVersion", UNKNOWN)),
        ("kube-apiserver", version.get("serverVersion", {}).get("gitVersion", UNKNOWN)),
        (
            "nodes",
            "; ".join(
                f"{n['metadata']['name']}={i['kubeletVersion']}, {i['containerRuntimeVersion']}, "
                f"kernel {i['kernelVersion']}, {i['osImage']}, cpu {n['status']['capacity']['cpu']}"
                for n in nodes
                for i in [n["status"]["nodeInfo"]]
            )
            or UNKNOWN,
        ),
        ("scope", scope(nodes, slices) if nodes else UNKNOWN),
        ("runc", _runc() if on_host else "not read: no node is this host"),
        ("kueue image", manager.get("image", UNKNOWN)),
        ("kueue args", " ".join(manager.get("args", [])) or "none"),
        (
            "kueue deviceClassMappings",
            device_class_mappings(config["data"].get("controller_manager_config.yaml", ""))
            if config
            else UNKNOWN,
        ),
        (
            "argo controller",
            " ".join(
                f"{d['metadata']['name']}={d['spec']['template']['spec']['containers'][0]['image']}"
                for d in argo
            )
            or UNKNOWN,
        ),
        (
            "gpu DRA driver",
            f"{_image('app.kubernetes.io/name=dra-driver-nvidia-gpu')}, "
            f"{_helm_release('dra-driver-nvidia-gpu')}",
        ),
        (
            "cpu DRA driver",
            f"{_image('app.kubernetes.io/name=dra-driver-cpu')}, {_helm_release('dra-driver-cpu')}",
        ),
        (
            "devices",
            " ".join(
                f"{s['spec']['driver']}:{d['name']}"
                for s in slices
                for d in s["spec"].get("devices", [])
            )
            or "none",
        ),
        ("GPU driver", _host_gpu() if on_host else "not read: no node is this host"),
        ("opa", opa_version()),
    ]
    for label, value in rows:
        print(f"  {label:<15}: {value}")


if __name__ == "__main__":
    main(sys.argv[1:])
