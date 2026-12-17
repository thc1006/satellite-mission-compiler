"""A kubectl for scripts/explore_kueue_merged_mapping.sh that never reaches a cluster.

It logs each call to $STUB_LOG and answers from objects shaped like Kueue v0.21.1's on
a two-node cluster, the controller on node-1. $STUB_STATE holds what earlier calls
changed. $STUB_SCENARIO, a JSON object, makes one property false; answer() reads its keys.
"""

import json
import os
import sys

NODE, OTHER_NODE = "node-1", "node-2"
ORIG, NEW = "7d7b79c7b5", "57cf96f574"
ORIG_POD = f"kueue-controller-manager-{ORIG}-xvsw8"
NEW_POD = f"kueue-controller-manager-{NEW}-h97tn"
BACK_POD = f"kueue-controller-manager-{ORIG}-znhd9"
IMAGE_ID = "registry.k8s.io/kueue/kueue@sha256:" + "2e8b" * 16
OTHER_ID = "registry.k8s.io/kueue/kueue@sha256:" + "9f00" * 16
PULL_ERROR = "|ErrImagePull|failed to pull: 503 Service Unavailable"
# startedAt values, node clock, around a restore at 01:00:00; printed, not judged.
MERGED_WINDOW, AFTER_RESTORE = "2026-12-17T00:55:00Z", "2026-12-17T01:05:00Z"
# uid, containerID, startedAt, and which mappings the container logged at start.
CONTAINERS = {
    ORIG_POD: ("u-xvsw8", "c-xvsw8-1", "2026-12-12T07:43:00Z", "orig"),
    NEW_POD: ("u-h97tn", "c-h97tn-1", "2026-12-17T00:50:30Z", "merged"),
    BACK_POD: ("u-znhd9", "c-znhd9-1", "2026-12-17T01:00:30Z", "orig"),
}
# A rollout stuck on the new Pod leaves the original running; then it may restart. A start
# after the write can still bind the merged file: kubelet refreshes the volume on a later sync.
RECREATED = f"kueue-controller-manager-{ORIG}-q2w8r"
STUCK = {
    "none": (ORIG_POD, CONTAINERS[ORIG_POD]),
    "restarted": (ORIG_POD, ("u-xvsw8", "c-xvsw8-2", MERGED_WINDOW, "merged")),
    "recreated": (RECREATED, ("u-q2w8r", "c-q2w8r-1", MERGED_WINDOW, "merged")),
    "late_merged": (ORIG_POD, ("u-xvsw8", "c-xvsw8-2", AFTER_RESTORE, "merged")),
    "late_restored": (ORIG_POD, ("u-xvsw8", "c-xvsw8-2", AFTER_RESTORE, "orig")),
    "late_no_entry": (ORIG_POD, ("u-xvsw8", "c-xvsw8-2", AFTER_RESTORE, "none")),
    "late_garbled": (ORIG_POD, ("u-xvsw8", "c-xvsw8-2", AFTER_RESTORE, "garbled")),
    "late_unreadable": (ORIG_POD, ("u-xvsw8", "c-xvsw8-2", AFTER_RESTORE, "unreadable")),
}
# Kueue's "Configuration loaded" entry prints the decoded config with sorted keys.
LOADED_MAPPINGS = {
    "orig": "  - deviceClassNames:\n    - gpu.nvidia.com\n    name: dra.gpu.nvidia.com\n"
            "  - deviceClassNames:\n    - dra.cpu\n    name: dra.cpu\n",
    "merged": "  - deviceClassNames:\n    - gpu.nvidia.com\n    - dra.cpu\n"
              "    name: dra.accelerator\n",
}
MAPPINGS = """resources:
  deviceClassMappings:
  - name: dra.gpu.nvidia.com
    deviceClassNames:
    - gpu.nvidia.com
  - name: dra.cpu
    deviceClassNames:
    - dra.cpu
"""
MERGED = """resources:
  deviceClassMappings:
  - name: dra.accelerator
    deviceClassNames:
    - gpu.nvidia.com
    - dra.cpu
"""
HEAD = """apiVersion: config.kueue.x-k8s.io/v1beta2
kind: Configuration
leaderElection:
  leaderElect: true
  resourceName: c1f6bfd2.kueue.x-k8s.io
"""
MANAGER = {
    "name": "manager",
    "image": "registry.k8s.io/kueue/kueue:v0.21.1",
    "imagePullPolicy": "Always",
    "args": ["--config=/controller_manager_config.yaml", "--zap-log-level=2"],
}
USAGE = {
    "one": "cpu=100m dra.accelerator=1 memory=64Mi ",
    "zero": "cpu=0 dra.accelerator=0 memory=0 ",
    "ten": "cpu=100m dra.accelerator=10 memory=64Mi ",
}
ALLOCATION = {
    "gpu.nvidia.com": "gpu.nvidia.com compute/gpu gpu-0 ",
    "dra.cpu": 'dra.cpu compute/cpu cpudevnuma000 {"dra.cpu/cpu":"1"}',
}
PHASES = ["Pending"] * 2 + ["Running"] * 8 + ["Succeeded"]


def pod_line(name: str, hash_: str, over: dict | None = None, ids: tuple | None = None) -> str:
    """One controller Pod as the harness's jsonpath prints it; `over` changes its fields."""
    p = {"ready": "True", "deleting": False, "reason": "", "message": "", **(over or {})}
    ts = "2026-12-16T23:34:00Z" if p["deleting"] else ""
    uid, cid, started, _ = ids or CONTAINERS[name]
    if p["reason"]:
        image_id, cid, started = "", "", ""
    else:
        image_id, cid = IMAGE_ID, f"containerd://{cid}"
    return (f"{name}|{hash_}|{p['ready']}|{NODE}|{image_id}|{ts}|{uid}|{cid}|{started}"
            f"|{p['reason']}|{p['message']}\n")


def stuck(sc: dict) -> tuple | None:
    return STUCK[sc["stuck"]] if "stuck" in sc else None


def controller_pods(s: dict, sc: dict) -> str:
    phase = s["phase"]
    if phase == "before" or (phase == "changed" and sc.get("no_new_rs")):
        return pod_line(ORIG_POD, ORIG)
    new = pod_line(NEW_POD, NEW, sc.get("new_pod"))
    if phase == "changed" and stuck(sc):
        return pod_line(ORIG_POD, ORIG) + pod_line(NEW_POD, NEW, {"ready": "False",
                                                                 "reason": "ErrImagePull"})
    if phase == "restored" and stuck(sc):
        name, ids = STUCK[sc["stuck"]]
        return pod_line(name, ORIG, ids=ids)
    if phase == "changed":
        s["changed_reads"] += 1
        old = pod_line(ORIG_POD, ORIG, {"deleting": True}) if s["changed_reads"] == 1 else ""
        return old + new
    return pod_line(BACK_POD, ORIG, sc.get("back_pod")) + (
        new if sc.get("restore_leaves_merged") else ""
    )


def pull_status(s: dict, sc: dict) -> str:
    """The kubelet's view of the pull Pod: the image is cached on both nodes."""
    body = s["pull_body"]
    node = OTHER_NODE
    for line in body.splitlines():
        if line.strip().startswith("nodeName:"):
            node = line.split(":", 1)[1].strip()
    always = "imagePullPolicy: Always" in body
    pull = sc.get("pull", "ok")
    if not always:
        return f"{IMAGE_ID}||"
    if pull == "outage" or (pull == "controller_node" and node == NODE):
        return PULL_ERROR
    return f"{OTHER_ID if pull == 'digest' else IMAGE_ID}||"


def deployment(s: dict, sc: dict, text: str) -> str:
    if "observedGeneration" in text:
        gen = {"before": 10, "changed": 11, "restored": 12}[s["phase"]]
        if s["phase"] == "changed" and sc.get("no_new_rs"):
            return "10 10 10"
        if s["phase"] == "changed" and s["stale_reads"] < sc.get("stale_reads", 1):
            s["stale_reads"] += 1
            return f"{gen} {gen - 1} {gen - 1}"
        return f"{gen} {gen} {gen}"
    if "imagePullPolicy" in text:
        return f"{MANAGER['image']} {MANAGER['imagePullPolicy']}"
    annotations = {"kubectl.kubernetes.io/restartedAt": s["restarted"]}
    return json.dumps(
        {"spec": {"template": {"metadata": {"annotations": annotations},
                               "spec": {"containers": [MANAGER]}}}}
    )


def probe_pod(s: dict, sc: dict, pod: str, text: str) -> str:
    if "resourceClaimStatuses" in text:
        return f"claim-{s['jobs']}"
    if "PodScheduled" in text:
        return "Unschedulable: 0/2 nodes are available: 2 cannot allocate all claims."
    phases = sc.get("phases", PHASES)
    n = s["phase_reads"].get(pod, 0)
    s["phase_reads"][pod] = n + 1
    s["last_phase"] = phases[min(n, len(phases) - 1)]
    return s["last_phase"]


def usage(s: dict, sc: dict) -> str:
    """Usage at a moment between two phase reads, judged by the earlier one."""
    kind = sc.get("usage", "running")
    one = (
        kind == "always"
        or (kind == "running" and s["last_phase"] == "Running")
        or (kind == "pending" and s["last_phase"] == "Pending")
    )
    if kind == "ten" and s["last_phase"] == "Running":
        return USAGE["ten"]
    return USAGE["one"] if one else USAGE["zero"]


def fails(s: dict, sc: dict, key: str) -> bool:
    """Whether the scenario fails this call: true always, a number the first n times."""
    want = sc.get(key)
    s[key] = s.get(key, 0) + 1
    return want is True or (isinstance(want, int) and s[key] <= want)


def mutate(args: list[str], s: dict, sc: dict) -> tuple[int, str, str]:
    text = " ".join(args)
    unavailable = "the server is currently unable to handle the request"
    # Paths hold test names, so the object and the patch file name decide.
    target = args[args.index("patch") + 1] if "patch" in args else ""
    patch_file = os.path.basename(args[args.index("--patch-file") + 1]) if target else ""
    if target.startswith("configmap"):
        # Each patch starts with a JSON test of the text it replaces.
        apply = patch_file == "apply-configmap.json"
        if fails(s, sc, "apply_cm_patch_fails" if apply else "restore_cm_patch_fails"):
            return 1, "", unavailable
        if s["cm"] != ("orig" if apply else "merged"):
            return 1, "", "error: testing value /data/controller_manager_config.yaml failed"
        s["cm"] = "merged" if apply else "edited" if sc.get("cm_drift") else "orig"
    elif target.startswith("deployment"):
        if fails(s, sc, "restore_deploy_patch_fails"):
            return 1, "", unavailable
        s["phase"], s["restarted"] = "restored", "2026-12-12"
    elif "rollout" in args and "restart" in args:
        s["phase"], s["restarted"] = "changed", "2026-12-17"
    elif "create" in args and "-f" in args and "--dry-run=server" not in text:
        body = sys.stdin.read()
        if "kind: Job" in body:
            s["jobs"] += 1
            return 0, "dra-unified-firstavailable-job", ""
        if "kueue-image-pull" in body:
            s["pull_body"] = body
    return 0, "", ""


def log(pod: str, s: dict, sc: dict) -> str | None:
    """The controller container's log with Kueue's "Configuration loaded" entry; None if
    the read fails."""
    if stuck(sc) and s["phase"] == "restored":
        loaded = STUCK[sc["stuck"]][1][3]
    elif pod in CONTAINERS:
        loaded = CONTAINERS[pod][3]
    else:
        return ""
    if s["phase"] == "before" and sc.get("log_before"):
        loaded = sc["log_before"]
    if s["phase"] != "before" and sc.get("rotated") and pod == ORIG_POD:
        loaded = "none"
    if loaded == "unreadable":
        return None
    start = '{"level":"info","ts":"2026-12-17T01:00:31Z","logger":"setup","msg":"Starting"}\n'
    if loaded == "none":
        return start
    if loaded == "garbled":
        return start + '{"level":"debug","msg":"Configuration loaded","config":"resources: [\n'
    config = HEAD + "resources:\n  deviceClassMappings:\n" + LOADED_MAPPINGS[loaded]
    entry = {"level": "debug", "ts": "2026-12-17T01:00:31Z", "logger": "setup",
             "caller": "app/server.go:734", "msg": "Configuration loaded", "config": config}
    return start + json.dumps(entry) + "\n"


def answer(args: list[str], s: dict, sc: dict) -> tuple[int, str, str]:
    if "logs" in args:
        out = log(args[args.index("logs") + 1], s, sc)
        if out is None:
            return 1, "", ('error: error from server (InternalError): Internal error occurred:'
                           ' unable to retrieve container logs\n')
        return 0, out, ""
    if "get" not in args:
        return mutate(args, s, sc)
    text = " ".join(args)
    if "-o" in args and args[args.index("-o") + 1] == "name":
        leak = f"clusterqueue.kueue.x-k8s.io/merged-cq-{s['jobs']}\n"
        return 0, leak if sc.get("leak") else "", ""
    if "deviceclass" in args or "resourceclaims" in args:
        return 0, "", ""
    if "configmap" in args:
        config = HEAD + (MERGED if s["cm"] == "merged" else MAPPINGS)
        config += "# edited\n" if s["cm"] == "edited" else ""
        return 0, json.dumps({"data": {"controller_manager_config.yaml": config}}), ""
    if "deployment" in args:
        return 0, deployment(s, sc, text), ""
    if "replicasets" in args:
        rev = {"before": f"10 {ORIG}\n9 {NEW}\n", "changed": f"10 {ORIG}\n11 {NEW}\n",
               "restored": f"12 {ORIG}\n11 {NEW}\n"}
        return 0, rev[s["phase"]], ""
    if "control-plane=controller-manager" in args:
        return 0, controller_pods(s, sc), ""
    if "lease" in args:
        holder = {"before": ORIG_POD, "changed": NEW_POD, "restored": BACK_POD}[s["phase"]]
        if s["phase"] == "changed" and sc.get("no_new_rs"):
            holder = ORIG_POD
        if stuck(sc):
            holder = ORIG_POD if s["phase"] != "restored" else STUCK[sc["stuck"]][0]
        return 0, sc.get(f"lease_{s['phase']}", holder) + "_e14df692", ""
    if "kueue-image-pull" in args:
        return 0, pull_status(s, sc), ""
    if "job" in args:
        return 0, f"uid-{s['jobs']}", ""
    if "workloads" in args:
        if "Admitted" in text:
            return 0, "True", ""
        if "resourceUsage" in text:
            return 0, '{"cpu":"100m","dra.accelerator":"1","memory":"64Mi"}', ""
        if "conditions[*]" in text:
            return 0, "QuotaReserved=True QuotaReserved: ok\nAdmitted=True Admitted: ok\n", ""
        return 0, "", ""
    if "batch.kubernetes.io/job-name" in text:
        return 0, f"probe-pod-{s['jobs']}", ""
    if "gpu-holder" in args:
        return 0, "holder-claim", ""
    if f"probe-pod-{s['jobs']}" in args:
        return 0, probe_pod(s, sc, f"probe-pod-{s['jobs']}", text), ""
    if "clusterqueue" in args:
        return 0, usage(s, sc), ""
    if "resourceclaim" in args:
        if "holder-claim" in args:
            return 0, ALLOCATION["gpu.nvidia.com"], ""
        key = "device_a" if s["jobs"] == 1 else "device_b"
        default = "gpu.nvidia.com" if s["jobs"] == 1 else "dra.cpu"
        return 0, ALLOCATION[sc.get(key, default)], ""
    return 1, "", ""


def main() -> int:
    args = sys.argv[1:]
    path = os.environ["STUB_STATE"]
    try:
        with open(path, encoding="utf-8") as f:
            state = json.load(f)
    except FileNotFoundError:
        state = {"phase": "before", "cm": "orig", "restarted": "2026-12-12", "jobs": 0,
                 "changed_reads": 0, "stale_reads": 0, "phase_reads": {}, "last_phase": "",
                 "pull_body": ""}
    scenario = json.loads(os.environ.get("STUB_SCENARIO", "{}"))
    with open(os.environ["STUB_LOG"], "a", encoding="utf-8") as f:
        f.write(json.dumps({"phase": state["phase"], "args": args}) + "\n")
    code, out, err = answer(args, state, scenario)
    with open(path, "w", encoding="utf-8") as f:
        json.dump(state, f)
    sys.stdout.write(out)
    sys.stderr.write(err)
    return code


if __name__ == "__main__":
    sys.exit(main())
