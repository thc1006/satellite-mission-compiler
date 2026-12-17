"""A kubectl for scripts/validate_argo_dra_fallback.sh that never reaches a cluster.

It logs each call to $STUB_LOG and answers as the API server and an Argo v4.1.7
controller would for the bundle the harness created: the Workflow as sent, and a step
Pod built from its step template. $STUB_STATE holds what earlier calls changed.
$STUB_SCENARIO, a JSON object, makes one property false; the helpers read its keys.
"""

import json
import os
import sys
import time

import yaml

STEP = "step-1-gpu-detect"
HOLDER_CLAIM = "gpu-holder-gpu-x7k2p"
CONTROLLERS = [
    "quay.io/argoproj/argocli:v4.1.7",
    "quay.io/argoproj/workflow-controller:v4.1.7",
    "registry.k8s.io/pause:3.10",
]
ALLOCATION = {
    "free": "gpu.nvidia.com gpu-0 ",
    "held": 'dra.cpu cpudevnuma000 {"dra.cpu/cpu":"1"}',
}
SMI = """+-----------------------------------------------------------------------------------------+
| NVIDIA-SMI 595.112.07             Driver Version: 595.112.07     CUDA Version: 13.2     |
|=========================================+========================+======================|
|   0  NVIDIA RTX PRO 2000 Blac...    On  |   00000000:02:00.0 Off |                  Off |
+-----------------------------------------+------------------------+----------------------+
"""
SLICES = {
    "items": [
        {"spec": {"driver": "gpu.nvidia.com", "devices": [{"name": "gpu-0", "attributes": {
            "productName": {"string": "NVIDIA RTX PRO 2000 Blackwell"},
            "resource.kubernetes.io/pciBusID": {"string": "0000:02:00.0"},
        }}]}},
        {"spec": {"driver": "dra.cpu", "devices": [{"name": "cpudevnuma000"}]}},
    ]
}


def arm(s: dict) -> str:
    return "held" if s["holder"] else "free"


def sent_workflow(s: dict) -> dict:
    with open(s["bundle"], encoding="utf-8") as f:
        return next(d for d in yaml.safe_load_all(f) if d and d["kind"] == "Workflow")


def step_template(wf: dict) -> dict:
    return next(t for t in wf["spec"]["templates"] if t["name"] == STEP)


def created_workflow(s: dict, sc: dict, read: bool = True) -> dict:
    """The Workflow as the server returns it; `stored` changes where it keeps the claim.
    "rewritten" and "rewritten_container" change it before the controller builds the Pod,
    "edited" only after, so only the harness's read sees it."""
    wf = sent_workflow(s)
    t = step_template(wf)
    claims = t.get("resourceClaims") or yaml.safe_load(t["podSpecPatch"])["resourceClaims"]
    stored = sc.get("stored")
    if stored == "rewritten" or (stored == "edited" and read):
        t["resourceClaims"] = [{"name": "compute", "resourceClaimTemplateName": "other"}]
    elif stored == "rewritten_container":
        t["container"]["resources"]["claims"] = [{"name": "compute", "request": "gpu"}]
    if stored in ("podSpecPatch", "pruned", "workflow_claims"):
        t.pop("resourceClaims", None)
    if stored == "podSpecPatch":
        t["podSpecPatch"] = yaml.safe_dump({"resourceClaims": claims})
    elif stored == "workflow_patch":
        wf["spec"]["podSpecPatch"] = yaml.safe_dump({"resourceClaims": claims})
    elif stored == "workflow_claims":
        wf["spec"]["resourceClaims"] = claims
    name = wf["metadata"]["name"]
    nodes = {f"{name}-{i}": {"type": "Pod", "phase": "Succeeded"} for i in range(3)}
    nodes[name] = {"type": "DAG", "phase": "Succeeded"}
    wf["status"] = {"phase": "Succeeded", "nodes": nodes}
    return wf


def pod(s: dict, sc: dict) -> dict:
    """The step Pod as workflowpod.go builds it: the template's claims replace the Workflow's,
    and a podSpecPatch goes over both. ARGO_TEMPLATE is the template it was built from."""
    wf = created_workflow(s, sc, read=False)
    t = step_template(wf)
    built = json.loads(json.dumps(t))
    claims = t.get("resourceClaims") or wf["spec"].get("resourceClaims")
    if sc.get("argo_template") == "podSpecPatch" and "resourceClaims" in built:
        built["podSpecPatch"] = yaml.safe_dump({"resourceClaims": built.pop("resourceClaims")})
    elif sc.get("argo_template") == "both":
        built["podSpecPatch"] = yaml.safe_dump({"resourceClaims": claims})
    elif sc.get("argo_template") == "other_claims":
        built["resourceClaims"] = [{"name": "compute", "resourceClaimTemplateName": "other"}]
    for patch in (wf["spec"].get("podSpecPatch"), t.get("podSpecPatch")):
        if patch:
            claims = yaml.safe_load(patch)["resourceClaims"]
    if sc.get("pod_claims") == "missing":
        claims = None
    elif sc.get("pod_claims") == "other_template":
        claims = [{"name": "compute", "resourceClaimTemplateName": "other"}]
    resources = {} if sc.get("main_claims") == "missing" else t["container"]["resources"]
    spec = {
        "initContainers": [
            {"name": "init", "env": [{"name": "ARGO_TEMPLATE", "value": json.dumps(built)}]}
        ],
        "containers": [
            {"name": "wait", "env": [{"name": "ARGO_CONTAINER_NAME", "value": "wait"}]},
            {"name": "main", "resources": resources},
        ],
    }
    status: dict = {}
    if claims:
        spec["resourceClaims"] = claims
        if sc.get("claim_status") != "missing":
            status["resourceClaimStatuses"] = [
                {"name": c["name"], "resourceClaimName": f"step-claim-{arm(s)}"} for c in claims
            ]
    return {"metadata": {"name": pod_name(s)}, "spec": spec, "status": status}


def pod_name(s: dict) -> str:
    return f"{sent_workflow(s)['metadata']['name']}-{STEP}-3810280721"


def wait_for(marker: str) -> str:
    """The contents of $STUB_STATE.<marker> once another call writes it, which takes it."""
    path = f"{os.environ['STUB_STATE']}.{marker}"
    for _ in range(1000):
        if os.path.exists(path):
            with open(path, encoding="utf-8") as f:
                text = f.read()
            os.remove(path)
            return text
        time.sleep(0.01)
    raise SystemExit(f"stub: no {marker} marker after 10 s")


def mark(marker: str, text: str = "") -> None:
    path = f"{os.environ['STUB_STATE']}.{marker}"
    with open(path + ".tmp", "w", encoding="utf-8") as f:
        f.write(text)
    os.replace(path + ".tmp", path)


def watch(sc: dict) -> str:
    """The claims the namespace holds once the bundle is created; the phase read waits on it."""
    s = json.loads(wait_for("created"))
    lines = []
    if s["holder"]:
        lines.append(f"{HOLDER_CLAIM}|{ALLOCATION['free']}")
    for st in pod(s, sc)["status"].get("resourceClaimStatuses", []):
        alloc = sc.get("alloc", {}).get(arm(s), ALLOCATION[arm(s)])
        lines += [f"{st['resourceClaimName']}|", f"{st['resourceClaimName']}|{alloc}"]
    sys.stdout.write("".join(line + "\n" for line in lines))
    sys.stdout.flush()
    mark("watched")
    return ""


def logs(s: dict, sc: dict) -> str:
    """nvidia-smi finds the GPU only when the main container uses an allocated GPU claim."""
    spec = pod(s, sc)["spec"]
    main = next(c for c in spec["containers"] if c["name"] == "main")
    if arm(s) == "free" and spec.get("resourceClaims") and main["resources"].get("claims"):
        return "[gpu-detect] PATH=GPU\n" + SMI
    return "[gpu-detect] PATH=CPU-FALLBACK (no GPU device)\n"


def get(args: list[str], s: dict, sc: dict) -> tuple[int, str]:
    text = " ".join(args)
    if "-o" in args and args[args.index("-o") + 1] == "name":
        return 0, f"{args[args.index('get') + 1]}\n" if sc.get("leak") else ""
    if "deviceclass" in args:
        return 0, ""
    if "resourceclaims" in args:
        return 0, watch(sc) if "--watch" in args else ""
    if "pods" in args and "-A" in args and ".image" in text:
        return 0, "".join(image + "\n" for image in sc.get("controllers", CONTROLLERS))
    if "resourceslices" in args:
        return 0, json.dumps(SLICES)
    if "gpu-holder" in args:
        return 0, HOLDER_CLAIM
    if HOLDER_CLAIM in args:
        return 0, "gpu.nvidia.com gpu-0"
    if "workflow" in args:
        if "{.status.phase}" in text:
            wait_for("watched")
            return 0, "Succeeded"
        if "{.spec.serviceAccountName}" in text:
            return 0, sent_workflow(s)["spec"]["serviceAccountName"]
        return 0, json.dumps(created_workflow(s, sc))
    if "workflows.argoproj.io/workflow=" in text:
        return 0, pod_name(s)
    if "pod" in args and s["bundle"] and pod_name(s) in args:
        p = pod(s, sc)
        if "json" in args:
            return 0, json.dumps(p)
        statuses = p["status"].get("resourceClaimStatuses", [])
        return 0, statuses[0]["resourceClaimName"] if statuses else ""
    return 1, ""


def answer(args: list[str], s: dict, sc: dict) -> tuple[int, str]:
    if "get" in args:
        return get(args, s, sc)
    if "logs" in args:
        return 0, logs(s, sc)
    if "-f" in args and args[args.index("-f") + 1] == "-":
        body = sys.stdin.read()
        if "gpu-holder" in body and "create" in args:
            s["holder"] = True
        return 0, ""
    if "create" in args and "-f" in args:
        s["bundle"] = args[args.index("-f") + 1]
        mark("created", json.dumps(s))
        return 0, sent_workflow(s)["metadata"]["name"] + "\n"
    if "delete" in args and "gpu-holder" in args:
        s["holder"] = False
    return 0, ""


def main() -> int:
    args = sys.argv[1:]
    path = os.environ["STUB_STATE"]
    try:
        with open(path, encoding="utf-8") as f:
            state = json.load(f)
    except FileNotFoundError:
        state = {"holder": False, "bundle": ""}
    scenario = json.loads(os.environ.get("STUB_SCENARIO", "{}"))
    with open(os.environ["STUB_LOG"], "a", encoding="utf-8") as f:
        f.write(json.dumps({"arm": arm(state), "args": args}) + "\n")
    code, out = answer(args, state, scenario)
    if "--watch" not in args:
        # The watch runs beside other calls, so only the foreground ones write the state.
        with open(path + ".tmp", "w", encoding="utf-8") as f:
            json.dump(state, f)
        os.replace(path + ".tmp", path)
    sys.stdout.write(out)
    return code


if __name__ == "__main__":
    sys.exit(main())
