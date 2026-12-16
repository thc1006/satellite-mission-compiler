# Experiment results

`scripts/run_experiments.py` wrote every transcript here: each starts with the commit, a clean-tree check, the sha256 of the harness and its inputs, and the versions the run read from the cluster. Each pass condition was written before its run, in `pass-conditions/round-1.txt` and `round-2.txt`; the local logs those files compare against are not in the repository.

The cluster runs used one kubeadm node with Kubernetes v1.38.0-rc.1, Kueue v0.21.1, Argo Workflows v4.1.7, the NVIDIA DRA driver chart 0.5.1 and dra-driver-cpu chart 0.3.1, with one GPU (RTX PRO 2000 Blackwell) and one NUMA node. Results about admission order or fallback hold at that size only.

Some runs were made on pull-request branches before they merged. Their commits are in `main`'s history, so `git checkout <commit>` gives the code that ran.

| What it checks | File | Commit | Result |
|---|---|---|---|
| Argo three-step DAG and a Kueue Job on the live cluster, three runs | `live-cluster/run-2026-12-14-…-kueue-0.21.1.txt`, `-2.txt`, `-3.txt` | 0601562 | PASS 12 each, 3/3 Pod nodes Succeeded |
| Priority over arrival order, with a no-class control | `../../../manifests/k8s/kueue/priority-ordering/results/run-2026-12-12-…txt` | 2a95cf8 | PASS 22; HIGH first in 5/5 races, control 0/5 |
| GPU quota 1: two hand-written Jobs admitted one at a time | `../../../manifests/k8s/kueue/dra-paper-test/results/run-2026-12-12-…txt` | 08f26ff | PASS 6; second admitted 1 s (API), 1.009-1.010 s (watch) after the first completed |
| The same with two Jobs from `render-kueue` | `../../../manifests/k8s/kueue/dra-paper-test/results/compiler-jobs-run-2026-12-14-…txt` | 0601562 | PASS 6; 1 s (API), 1.009-1.011 s (watch) |
| CPU quota 4, two 3-CPU Jobs, no priority class | `kueue-quota-gating/run-2026-12-14-…txt` | 0601562 | PASS 6; second admitted 1 s (API), 1.008-1.009 s (watch) after the first completed |
| dra-unified demos 1-3 and the compiler's `--dra-fallback` output | `../../../manifests/k8s/kueue/dra-unified/results/run-2026-12-14-…txt` | 7bcd619 | PASS 5; demo 3 `DRAResourcesUnresolved` |
| Every sample plan's Kueue Job admitted | `kueue-compiled-jobs/run-2026-12-16-…txt` | ca2ac2f | PASS 22; 21 Jobs from 14 plans; `demo_gpu_no_fallback` denied for OMP-004 |
| Argo `--dra-fallback`, GPU free and GPU held | `argo-dra-fallback/run-2026-12-14-…txt` | 0601562 | PASS 4; `PATH=GPU` on gpu-0, then `PATH=CPU-FALLBACK` on dra.cpu |
| A real GPU step through Argo | `argo-dra-fallback/gpu-real-2026-12-14-…txt` | 0601562 | PASS 2; nvidia-smi shows the allocated GPU |
| `kubectl create --dry-run=server` of every rendered kind | `server-dry-run/run-2026-12-16-…txt` | ca2ac2f | PASS 4; 242 documents accepted |
| The README's Kueue demo path and sample Jobs 05 and 06 | `kueue-demo/run-2026-12-16-…txt` | ca2ac2f | PASS 4 |
| nvidia-smi in a DRA claim; CPU pinning by dra.cpu claims | `dra-drivers/run-2026-12-12-…txt` | 08f26ff | PASS 5 |
| Kueue with GPU and CPU merged into one logical resource | `kueue-merged-mapping/run-2026-12-12-…txt` | f24cd4f | PASS 6; admitted with the GPU free and held, charged `dra.accelerator=1`, Pod on gpu-0 then on dra.cpu; configuration restored |
| dra-unified again after that restore | `../../../manifests/k8s/kueue/dra-unified/results/run-2026-12-12-…txt` | f24cd4f | PASS 5 |
| `argo lint` v4.1.7 on an unparseable file | `2026-12-14/argo-lint-unparseable.txt` | 0601562 | exit 1 alone, 0 next to a valid Workflow |
| Scaling (Table V), ablation (Table VI), OPA against the in-process baseline, MCP agent demo | `2026-12-16/` (`host.txt` records CPU governor, frequency and load) | 878723f | ablation rows identical to `ablation.txt`; timings recorded |

The three live-cluster runs share one result name; the runner refuses to overwrite a filed result, so the second and third were filed with `-2` and `-3` added.

## Earlier results

These stay as they were filed. The rows above repeat their checks on the current stack.

| Earlier file | Stack | Repeated by |
|---|---|---|
| `ablation.txt`, `scaling.txt`, `mcp-agent-demo.txt` (commit 18199762) and `policy-engines.txt` (068f0c50) | Intel i5-7400 | `2026-12-16/` |
| `../../../manifests/k8s/kueue/priority-ordering/results/run-k8s-1.36.3-kueue-0.19.0.txt` | Kubernetes 1.36.3, Kueue 0.19.0 | the 2026-12-12 run in the same directory |
| `../../../manifests/k8s/kueue/dra-unified/results-v0.18.3-20260716/` | Kubernetes 1.36.1, Kueue 0.18.3 | `dra-unified/results/run-2026-12-14-…txt` and `dra-paper-test/results/` |
| `../2026-06-09-dra-quota-cascade-output.md` | Kubernetes 1.36.1, Kueue 0.17.3 | `dra-paper-test/results/run-2026-12-12-…txt` |
