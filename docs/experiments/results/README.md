# Experiment results

`scripts/run_experiments.py` wrote every transcript in the first two tables below. Each starts with the commit, a clean-tree check, the sha256 of the harness and its inputs, and the versions the run read from the cluster or the host. Results the cluster harnesses keep next to their manifests, under `manifests/k8s/kueue/*/results/`, are listed here too.

Each of those transcripts has a pass condition written before its run, in [`pass-conditions/round-1.txt`](pass-conditions/round-1.txt) (2026-12-12), [`round-2.txt`](pass-conditions/round-2.txt) (2026-12-13, with an E15 amendment on 2026-12-14 and reruns registered on 2026-12-15) or [`round-3.txt`](pass-conditions/round-3.txt) (2026-12-16, with four amendments). Round 3 refers back to the first two for conditions it does not restate. Some conditions compare against local logs that are not in the repository.

The cluster runs used one kubeadm node with Kubernetes v1.38.0-rc.1, Kueue v0.21.1, Argo Workflows v4.1.7, the NVIDIA DRA driver chart 0.5.1 and dra-driver-cpu chart 0.3.1, with one GPU (RTX PRO 2000 Blackwell) and one NUMA node. Results about admission order or fallback hold at that size only. Kubernetes v1.38.0 was released at 2026-12-16T16:26Z, during the round-3 sweep; the host stayed on v1.38.0-rc.1, and no run here used v1.38.0.

## Round 3: 2026-12-16, commit 98db60c

Every experiment ran again at 98db60c (`main` after #111), from a clean worktree, one `run_experiments.py --only NAME` call each, in the order of the run numbers below. Each round-3 file supersedes the file named in the last column, which stays as filed. Runs 01 to 22 and 24 meet their round-3 conditions. Run 23 failed and is filed as a result, as amendment 3 says.

| Run | File | What it checks | Result | Supersedes |
|---|---|---|---|---|
| 01 | [`2026-12-16/scaling.txt`](2026-12-16/scaling.txt) | E4 scaling, in the Table V layout | recorded; not citable under the runner at 4cdafe6, see below | `scaling.txt` |
| 02 | [`2026-12-16/ablation.txt`](2026-12-16/ablation.txt) | E4 ablation: schema only, policy only, both | recorded; table identical to `ablation.txt` | `ablation.txt` |
| 03 | [`2026-12-16/policy-engines.txt`](2026-12-16/policy-engines.txt) | E4 OPA against the in-process baseline | recorded | `policy-engines.txt` |
| 04 | [`2026-12-16/offline-checks.txt`](2026-12-16/offline-checks.txt) | E1/E2 pytest on Python 3.12 to 3.15 under umask 0002 and 0022, three make targets, OPA and Argo smoke tests | PASS 42 | none |
| 05 | [`2026-12-16/mcp-agent-demo.txt`](2026-12-16/mcp-agent-demo.txt) | E3 MCP agent demo | exit 0; OMP-004 reported, the fixed plan allowed and rendered | `mcp-agent-demo.txt` |
| 06 | [`2026-12-16/argo-lint-unparseable.txt`](2026-12-16/argo-lint-unparseable.txt) | `argo lint` v4.1.7 on an unparseable file | PASS 1; exit 1 alone, 0 next to a valid Workflow; `render-argo --argo-lint` rejects the directory | `2026-12-14/argo-lint-unparseable.txt` |
| 07 | [`server-dry-run/run-2026-12-16-…`](server-dry-run/run-2026-12-16-k8s-1.38.0-rc.1-kueue-0.21.1.txt) | E14 `kubectl create --dry-run=server` of every rendered kind | PASS 4; 242 documents accepted | none |
| 08 | [`live-cluster/run-2026-12-16-…`](live-cluster/run-2026-12-16-k8s-1.38.0-rc.1-kueue-0.21.1.txt) | E5 Argo three-step DAG and a Kueue Job | PASS 12; 3/3 Pod nodes Succeeded | `live-cluster/run-2026-12-14-…` |
| 09 | [`…-2.txt`](live-cluster/run-2026-12-16-k8s-1.38.0-rc.1-kueue-0.21.1-2.txt) | E5, second run | PASS 12; 3/3 | `…-2.txt` of 2026-12-14 |
| 10 | [`…-3.txt`](live-cluster/run-2026-12-16-k8s-1.38.0-rc.1-kueue-0.21.1-3.txt) | E5, third run | PASS 12; 3/3 | `…-3.txt` of 2026-12-14 |
| 11 | [`kueue-demo/run-2026-12-16-…`](kueue-demo/run-2026-12-16-k8s-1.38.0-rc.1-kueue-0.21.1.txt) | E15 the README's Kueue demo path and sample Jobs 05 and 06 | PASS 4 | none |
| 12 | [`kueue-compiled-jobs/run-2026-12-16-…`](kueue-compiled-jobs/run-2026-12-16-k8s-1.38.0-rc.1-kueue-0.21.1.txt) | E9 every sample plan's Kueue Job admitted | PASS 22; 21 Jobs from 14 plans; `demo_gpu_no_fallback` denied through opa | none |
| 13 | [`priority-ordering/results/run-2026-12-16-…`](../../../manifests/k8s/kueue/priority-ordering/results/run-2026-12-16-k8s-1.38.0-rc.1-kueue-0.21.1.txt) | E6 priority over arrival order, with a no-class control | PASS 22; HIGH first in 5/5 races, control 0/5 | `run-2026-12-12-…` there |
| 14 | [`kueue-missing-priority-class/run-2026-12-16-…`](kueue-missing-priority-class/run-2026-12-16-k8s-1.38.0-rc.1-kueue-0.21.1.txt) | A Job naming a WorkloadPriorityClass that does not exist yet | PASS 9; in each of 3 rounds no Workload for 90 s, then one 1 s after the class, priority 100, admitted | none |
| 15 | [`argo-resource-claims/run-2026-12-16-…`](argo-resource-claims/run-2026-12-16-k8s-1.38.0-rc.1.txt) | Two claim shapes through `argo lint` v4.1.7 and v4.0.1 and a server dry run | PASS 6; v4.0.1 rejects the template `resourceClaims` field | none |
| 16 | [`dra-drivers/run-2026-12-16-…`](dra-drivers/run-2026-12-16-k8s-1.38.0-rc.1.txt) | E18 nvidia-smi in a DRA claim; CPU pinning by dra.cpu claims | PASS 5 | `dra-drivers/run-2026-12-12-…` |
| 17 | [`dra-paper-test/results/run-2026-12-16-…`](../../../manifests/k8s/kueue/dra-paper-test/results/run-2026-12-16-k8s-1.38.0-rc.1-kueue-0.21.1.txt) | E7 GPU quota 1, two hand-written Jobs | PASS 6; second admitted 1 to 2 s (API), 1.009 to 1.010 s (watch) after the first completed | `run-2026-12-12-…` there |
| 18 | [`dra-paper-test/results/compiler-jobs-run-2026-12-16-…`](../../../manifests/k8s/kueue/dra-paper-test/results/compiler-jobs-run-2026-12-16-k8s-1.38.0-rc.1-kueue-0.21.1.txt) | E7b the same with two Jobs from `render-kueue` | PASS 6; 1 s (API), 1.009 to 1.015 s (watch) | `compiler-jobs-run-2026-12-14-…` there |
| 19 | [`kueue-quota-gating/run-2026-12-16-…`](kueue-quota-gating/run-2026-12-16-k8s-1.38.0-rc.1-kueue-0.21.1.txt) | E13 CPU quota 4, two 3-CPU Jobs, no priority class | PASS 6; 1 s (API), 1.008 to 1.009 s (watch); see below | `kueue-quota-gating/run-2026-12-14-…` |
| 20 | [`argo-dra-fallback/gpu-real-2026-12-16-…`](argo-dra-fallback/gpu-real-2026-12-16-k8s-1.38.0-rc.1.txt) | E11 a real GPU step through Argo | PASS 2; nvidia-smi shows the allocated GPU | `gpu-real-2026-12-14-…` there |
| 21 | [`argo-dra-fallback/run-2026-12-16-…`](argo-dra-fallback/run-2026-12-16-k8s-1.38.0-rc.1.txt) | E10 Argo `--dra-fallback`, GPU free and GPU held | PASS 4; `PATH=GPU` on gpu-0, then `PATH=CPU-FALLBACK` on dra.cpu | `run-2026-12-14-…` there |
| 22 | [`dra-unified/results/run-2026-12-16-…`](../../../manifests/k8s/kueue/dra-unified/results/run-2026-12-16-k8s-1.38.0-rc.1-kueue-0.21.1.txt) | E8 dra-unified demos 1 to 3 and the compiler's `--dra-fallback` output | PASS 5; demo 3 QuotaReserved=False, `DRAResourcesUnresolved` | `results-v0.18.3-20260716/` there |
| 23 | [`kueue-merged-mapping/run-2026-12-16-…`](kueue-merged-mapping/run-2026-12-16-k8s-1.38.0-rc.1-kueue-0.21.1.txt) | E17 GPU and CPU merged into one Kueue resource, run 1 | FAIL: PASS 5, FAIL 1, on probe B's usage reading; see below | none |
| 24 | [`dra-unified/results/…-2.txt`](../../../manifests/k8s/kueue/dra-unified/results/run-2026-12-16-k8s-1.38.0-rc.1-kueue-0.21.1-2.txt) | E8 again after run 23's restore | PASS 5; demo 3 as in run 22 | `run-2026-12-12-…` there |

Where two runs share a result name, the runner would refuse to overwrite the first, so the second and third were filed with `-2` and `-3` added.

E4 has no pass condition. The two timed runs, scaling and policy-engines, ran under `taskset -c 2-7` with no dra.cpu claim allocated, and record the CPU (Intel Core Ultra 7 265), governor, frequency and load. The scaling transcript prints `opa : available` instead of the opa build. PR #112, merged as 4cdafe6, makes the harness print the build, and the runner at 4cdafe6 refuses a scaling transcript without it, so this one would not be citable there. It stays filed as what ran at 98db60c, and scaling is to be rerun. Its policy column (7.09, 9.46, 11.63, 29.34 and 50.42 ms for 10 to 1000 events) is within 4% of the OPA column of the policy-engine run, which started 1 s after the scaling run ended and records opa 1.15.1. [`2026-12-16/e4-comparison.md`](2026-12-16/e4-comparison.md) lists every value against the 878723f runs and Table V. Against 878723f every value is within 4.1% except compile at 10 and 1000 events; against Table V, measured on an Intel i5-7400, every phase takes 50% to 73% less time. The ablation table is identical to both earlier runs. The MCP demo's rendered Workflow has four more labels, in a different order, and one more annotation than in `mcp-agent-demo.txt` (18199762); the tool results are otherwise the same.

E13's five watch gaps were 1.008 to 1.009 s, so 0 of 5 are within 1.0 s. The claim that the second Job is admitted "within 1 s" after the first finishes does not hold as written; "about 1 s", as round-2.txt restates it, does. The round-2 run at 0601562 read the same range.

E17 run 23 mapped gpu.nvidia.com and dra.cpu to one Kueue resource, `dra.accelerator`, and probed with the GPU free (A) and held by a Pod outside Kueue (B). Both probes were admitted with one charge on `dra.accelerator=1`; the Pod ran on gpu.nvidia.com in A and on dra.cpu, with `dra.cpu/cpu=1`, in B. A read ClusterQueue usage `dra.accelerator=1`. B read 0 for every resource after the Pod was Ready, which the harness counts as a failure. The harness reads the usage after `kubectl wait --for=condition=Ready` on the Pod, and prints "not Ready" if that wait times out; the transcript has no such line. The `PodsReady=False` line in B is printed before that wait. The harness reads the usage only once, and the review of the sweep attributes the 0 to that read racing the 20 s Job. The restore checks passed, and run 24 confirmed the controller maps the two device classes separately again. The round-1 run at f24cd4f, which passed all 6 checks, agrees with run 23 on admission, charge and placement, and stays as the E17 result until E17 runs again.

Two E17 attempts are not filed. The first attempt at run 23 failed before either probe: the controller Pod with the merged mapping could not pull `registry.k8s.io/kueue/kueue:v0.21.1`, the harness restored the backup, and amendment 2 records it as no result. Run 25, E17 run 2, was refused at its preconditions on purpose, with nothing changed (amendment 4). E17 runs 2 and 3 were withheld until the harness checks the image pull before the change and the restored controller after it, and polls the usage; E17 then runs three times on Kubernetes v1.38.0 under a new entry.

The sweep stopped once before run 14, because a namespace that E6 had deleted without waiting was still terminating; amendment 1 records it, and runs 01 to 13 stand as run. Earlier commits on this branch held E4, E8, E9, E14 and E15 runs that had no condition written before them; the round-3 runs replaced them.

## Rounds 1 and 2: 2026-12-12 to 2026-12-14

Same stack as round 3. Some of these ran on pull-request branches before they merged; their commits are in `main`'s history, so `git checkout <commit>` gives the code that ran.

| File | What it checks | Date | Commit | Result | Supersedes | Superseded by |
|---|---|---|---|---|---|---|
| [`live-cluster/run-2026-12-14-…`](live-cluster/run-2026-12-14-k8s-1.38.0-rc.1-kueue-0.21.1.txt), [`-2.txt`](live-cluster/run-2026-12-14-k8s-1.38.0-rc.1-kueue-0.21.1-2.txt), [`-3.txt`](live-cluster/run-2026-12-14-k8s-1.38.0-rc.1-kueue-0.21.1-3.txt) | E5, three runs | 2026-12-14 | 0601562 | PASS 12 each; 3/3 Pod nodes Succeeded | none | runs 08 to 10 |
| [`priority-ordering/results/run-2026-12-12-…`](../../../manifests/k8s/kueue/priority-ordering/results/run-2026-12-12-k8s-1.38.0-rc.1-kueue-0.21.1.txt) | E6 | 2026-12-12 | 2a95cf8 | PASS 22; HIGH first in 5/5 races, control 0/5 | `run-k8s-1.36.3-kueue-0.19.0.txt` there | run 13 |
| [`dra-paper-test/results/run-2026-12-12-…`](../../../manifests/k8s/kueue/dra-paper-test/results/run-2026-12-12-k8s-1.38.0-rc.1-kueue-0.21.1.txt) | E7 | 2026-12-12 | 08f26ff | PASS 6; 1 s (API), 1.009 to 1.010 s (watch) | `../2026-06-09-dra-quota-cascade-output.md` | run 17 |
| [`dra-paper-test/results/compiler-jobs-run-2026-12-14-…`](../../../manifests/k8s/kueue/dra-paper-test/results/compiler-jobs-run-2026-12-14-k8s-1.38.0-rc.1-kueue-0.21.1.txt) | E7b | 2026-12-14 | 0601562 | PASS 6; 1 s (API), 1.009 to 1.011 s (watch) | none | run 18 |
| [`kueue-quota-gating/run-2026-12-14-…`](kueue-quota-gating/run-2026-12-14-k8s-1.38.0-rc.1-kueue-0.21.1.txt) | E13 | 2026-12-14 | 0601562 | PASS 6; 1 s (API), 1.008 to 1.009 s (watch) | none | run 19 |
| [`argo-dra-fallback/run-2026-12-14-…`](argo-dra-fallback/run-2026-12-14-k8s-1.38.0-rc.1.txt) | E10 | 2026-12-14 | 0601562 | PASS 4 | none | run 21 |
| [`argo-dra-fallback/gpu-real-2026-12-14-…`](argo-dra-fallback/gpu-real-2026-12-14-k8s-1.38.0-rc.1.txt) | E11 | 2026-12-14 | 0601562 | PASS 2 | none | run 20 |
| [`dra-drivers/run-2026-12-12-…`](dra-drivers/run-2026-12-12-k8s-1.38.0-rc.1.txt) | E18 | 2026-12-12 | 08f26ff | PASS 5 | none | run 16 |
| [`kueue-merged-mapping/run-2026-12-12-…`](kueue-merged-mapping/run-2026-12-12-k8s-1.38.0-rc.1-kueue-0.21.1.txt) | E17, the round-1 rerun | 2026-12-12 | f24cd4f | PASS 6; admitted with the GPU free and held, charged `dra.accelerator=1`, Pod on gpu-0 then on dra.cpu; configuration restored | none | not yet; see run 23 |
| [`dra-unified/results/run-2026-12-12-…`](../../../manifests/k8s/kueue/dra-unified/results/run-2026-12-12-k8s-1.38.0-rc.1-kueue-0.21.1.txt) | E8 after that E17 restore | 2026-12-12 | f24cd4f | PASS 5 | none | run 24 |
| [`2026-12-14/argo-lint-unparseable.txt`](2026-12-14/argo-lint-unparseable.txt) | `argo lint` v4.1.7 on an unparseable file | 2026-12-14 | 0601562 | PASS 1; exit 1 alone, 0 next to a valid Workflow | none | run 06 |

## Earlier results

These ran before the host was rebuilt and stay as they were filed.

| File | Commit | Stack | Superseded by |
|---|---|---|---|
| [`scaling.txt`](scaling.txt) | 18199762 | Intel i5-7400, Python 3.12.3 | run 01 |
| [`ablation.txt`](ablation.txt) | 18199762 | opa 1.15.1, Python 3.12.3; no CPU recorded | run 02 |
| [`policy-engines.txt`](policy-engines.txt) | 068f0c50 | Intel i5-7400, opa 1.15.1, Python 3.12.3 | run 03 |
| [`mcp-agent-demo.txt`](mcp-agent-demo.txt) | 18199762 | opa 1.15.1, Python 3.12.3; no CPU recorded | run 05 |
| [`priority-ordering/results/run-k8s-1.36.3-kueue-0.19.0.txt`](../../../manifests/k8s/kueue/priority-ordering/results/run-k8s-1.36.3-kueue-0.19.0.txt) | f3107700 | Kubernetes 1.36.3, Kueue 0.19.0 | the 2026-12-12 run, then run 13 |
| [`dra-unified/results-v0.18.3-20260716/`](../../../manifests/k8s/kueue/dra-unified/results-v0.18.3-20260716/) | not recorded | Kubernetes 1.36.1, Kueue 0.18.3 | runs 22 and 17 |
| [`../2026-06-09-dra-quota-cascade-output.md`](../2026-06-09-dra-quota-cascade-output.md) | not recorded | Kubernetes 1.36.1, Kueue 0.17.3 | the 2026-12-12 E7 run, then run 17 |
