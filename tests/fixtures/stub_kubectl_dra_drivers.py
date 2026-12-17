"""A kubectl for scripts/validate_dra_drivers.sh that never reaches a cluster.

It logs each call, with what it read from stdin, to $STUB_LOG and answers as a node with
one GPU (gpu-0) and one dra.cpu device would. A Pod is allocated when it is created: the
GPU if it asks for one and the GPU is free, else dra.cpu for the fallback template, else
nothing. $STUB_STATE holds what earlier calls changed; $STUB_SCENARIO, a JSON object,
makes one property false.
"""

import json
import os
import sys

import yaml

UUID = "GPU-6f688ee8-c24c-1c16-8021-41bc8da67148"
CPU = 'dra.cpu cpudevnuma000 {"dra.cpu/cpu":"1"}'
SMI = f"GPU 0: NVIDIA RTX PRO 2000 Blackwell (UUID: {UUID})\n"
# Cpus_allowed_list at start and now, as the busybox Pods of check 2 print them.
CPUS = {"fallback-1": ("0-17", "2-17"), "fallback-2": ("0", "0"), "exactly-cpu": ("1", "1")}
VECTOR_ADD = [
    "[Vector addition of 50000 elements]",
    "Copy input data from the host memory to the CUDA device",
    "CUDA kernel launch with 196 blocks of 256 threads",
]
LOGS = {
    "passed": VECTOR_ADD
    + ["Copy output data from the CUDA device to the host memory", "Test PASSED", "Done"],
    "no_kernel_image": VECTOR_ADD
    + [
        "Failed to launch vectorAdd kernel (error code no kernel image is available for "
        "execution on the device)!"
    ],
    "cuda_error": VECTOR_ADD[:2]
    + [
        "Failed to allocate device vector A (error code CUDA driver version is insufficient "
        "for CUDA runtime version)!"
    ],
    "error_after_pass": VECTOR_ADD
    + [
        "Copy output data from the CUDA device to the host memory",
        "Test PASSED",
        'CUDA error at vectorAdd.cu:155 code=700(cudaErrorIllegalAddress) "cudaFree(d_A)"',
    ],
    "test_failed": VECTOR_ADD + ["Test FAILED", "Test PASSED", "Done"],
    "verification_failed": VECTOR_ADD
    + ["Result verification failed at element 7!", "Test PASSED", "Done"],
    "bare_no_kernel_image": VECTOR_ADD
    + ["no kernel image is available for execution on the device", "Test PASSED", "Done"],
    "no_verdict": VECTOR_ADD,
}


def slices(sc: dict) -> dict:
    gpu = {"name": "gpu-0", "attributes": {"uuid": {"string": UUID}}}
    if sc.get("slices") == "no_uuid":
        gpu["attributes"] = {}
    return {
        "items": [
            {"spec": {"driver": sc.get("gpu_driver", "gpu.nvidia.com"), "devices": [gpu]}},
            {"spec": {"driver": "dra.cpu", "devices": [{"name": "cpudevnuma000"}]}},
        ]
    }


def schedule(name: str, template: str, s: dict, sc: dict) -> str:
    """The allocation the scheduler gives a new Pod, or "" when it stays Pending."""
    if template != "single-cpu" and s["gpu"] is None:
        s["gpu"] = name
        alloc = f"{sc.get('gpu_driver', 'gpu.nvidia.com')} gpu-0 "
    elif template != "single-gpu":
        alloc = CPU
    else:
        alloc = ""
    if name == "cuda-check":
        alloc = sc.get("sample_alloc", alloc)
    return alloc


def create(body: str, s: dict, sc: dict) -> int:
    doc = yaml.safe_load(body)
    if doc["kind"] != "Pod":
        return 0
    spec = doc["spec"]
    name = doc["metadata"]["name"]
    template = spec["resourceClaims"][0]["resourceClaimTemplateName"]
    alloc = schedule(name, template, s, sc)
    missing = name == "cuda-check" and sc.get("sample_claim") == "missing"
    s["pods"][name] = {
        "claim": "" if missing else f"{name}-dev-x7k2p",
        "alloc": alloc,
        "phase_reads": 0,
    }
    return 0


def sample_phase(p: dict, sc: dict) -> str:
    """cuda-check runs until the harness first reads its phase, and has ended by the next read."""
    if not p["alloc"]:
        return "Pending"
    if p["phase_reads"] < 1:
        return "Running"
    log = sc.get("sample_log", "passed")
    return sc.get("sample_phase", "Succeeded" if log == "passed" else "Failed")


def done(name: str, s: dict, sc: dict) -> bool:
    p = s["pods"].get(name)
    return name == "cuda-check" and p is not None and sample_phase(p, sc) in ("Succeeded", "Failed")


def get_pod(args: list[str], s: dict, sc: dict) -> tuple[int, str]:
    name = args[args.index("pod") + 1]
    p = s["pods"].get(name)
    if p is None:
        return 1, ""
    path = next(a for a in args if a.startswith("jsonpath="))
    if "{.status.phase}" in path:
        phase = "Running" if p["alloc"] else "Pending"
        if name == "cuda-check":
            phase = sample_phase(p, sc)
        p["phase_reads"] += 1
        return 0, phase
    if "resourceClaimStatuses" in path:
        return 0, p["claim"]
    if "PodScheduled" in path:
        return 0, "0/1 nodes are available: 1 cannot allocate all claims."
    return 1, ""


def get_claim(name: str, s: dict, sc: dict) -> tuple[int, str]:
    """A claim made from a template is gone once its Pod is done."""
    for pod, p in s["pods"].items():
        if name and p["claim"] == name and p["alloc"] and not done(pod, s, sc):
            return 0, p["alloc"]
    return 1, ""


def get(args: list[str], s: dict, sc: dict) -> tuple[int, str]:
    text = " ".join(args)
    if "version" in args:
        return 0, json.dumps({"serverVersion": {"gitVersion": "v1.38.0-rc.1"}})
    if "deviceclass" in args:
        return 0, ""
    if "resourceclaims" in args:
        return 0, "gpu.nvidia.com\n" if sc.get("held") else ""
    if "resourceclaim" in args:
        return get_claim(args[args.index("resourceclaim") + 1], s, sc)
    if "resourceslices" in args:
        if "json" in args:
            return 0, json.dumps(slices(sc))
        return 0, 'dra.cpu:cpudevnuma000{"dra.cpu/cpu":{"value":"18"}}, gpu.nvidia.com:gpu-0, '
    if "events" in args:
        return 0, ""
    if any(a.startswith("namespace/") for a in args):
        left = sc.get("left")
        if left == "unknown" or not (left or "--ignore-not-found" in args):
            return 1, ""
        return 0, f"{args[1]}\n" if left else ""
    if "pod" in args:
        return get_pod(args, s, sc)
    if "nodes" in args:
        return 0, "node-1=v1.38.0-rc.1,containerd://2.4.3,kernel 7.0.0,cpu 20 "
    if "-A" in args and "-l" in args:
        return 0, f"stub {text.split('app.kubernetes.io/name=')[1].split()[0]}"
    return 1, ""


def answer(args: list[str], body: str, s: dict, sc: dict) -> tuple[int, str]:
    verb = args[0]
    if verb == "get" or verb == "version":
        return get(args, s, sc)
    if verb == "create" and "-f" in args:
        return create(body, s, sc), ""
    if verb in ("create", "apply"):
        return 0, ""
    if verb == "wait":
        name = args[2].split("/", 1)[1]
        return (0, "") if s["pods"].get(name, {}).get("alloc") else (1, "")
    if verb == "logs":
        name = args[-1]
        if name == "gpu-check":
            return 0, SMI
        if name == "cuda-check":
            lines = LOGS[sc.get("sample_log", "passed")] if done(name, s, sc) else VECTOR_ADD[:1]
            return 0, "".join(line + "\n" for line in lines)
        return 0, f"Cpus_allowed_list:\t{CPUS[name][0]}\n"
    if verb == "exec":
        return 0, f"Cpus_allowed_list:\t{CPUS[args[3]][1]}\n"
    if verb == "delete" and args[1] == "pod":
        s["pods"].pop(args[2], None)
        if s["gpu"] == args[2]:
            s["gpu"] = None
        return 0, ""
    if verb == "delete":
        return 0, ""
    return 1, ""


def main() -> int:
    args = sys.argv[1:]
    path = os.environ["STUB_STATE"]
    try:
        with open(path, encoding="utf-8") as f:
            state = json.load(f)
    except FileNotFoundError:
        state = {"pods": {}, "gpu": None}
    scenario = json.loads(os.environ.get("STUB_SCENARIO", "{}"))
    body = sys.stdin.read() if "-f" in args and args[args.index("-f") + 1] == "-" else ""
    with open(os.environ["STUB_LOG"], "a", encoding="utf-8") as f:
        f.write(json.dumps({"args": args, "stdin": body}) + "\n")
    code, out = answer(args, body, state, scenario)
    with open(path + ".tmp", "w", encoding="utf-8") as f:
        json.dump(state, f)
    os.replace(path + ".tmp", path)
    sys.stdout.write(out)
    return code


if __name__ == "__main__":
    sys.exit(main())
