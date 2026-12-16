# Changelog

## Unreleased

### Changed
- `compile`, `render-argo` and `render-kueue` run the policy before they render,
  and write nothing for a plan it denies. A denied plan exits 1 and prints
  `{"status": "denied", ...}` with its violations on stderr. In v0.5.0 these
  commands did not run the policy: `render-argo` on `demo_gpu_no_fallback.yaml`
  exited 0 and wrote the Workflow. The default engine is `opa`, which runs the
  Rego bundle. Without `opa` on PATH the three commands exit 2 with
  `policy_engine_unavailable`; v0.5.0 rendered. `--policy-engine baseline` uses
  the in-process copy of the rules, `--bundle` and `--decision` choose the Rego
  bundle and decision, and `--unsafe-skip-policy` renders without the check.
  The library functions `compile_file`, `write_individual_workflows` and
  `render_workflows_for_file` also check by default, with the baseline engine.
- `policy` exits 1 when the policy denies the plan. It exited 0 in v0.5.0
  whatever the decision, so a script could not tell a denial from an allow. It
  still prints OPA's output on stdout, adds the typed violations on stderr, and
  exits 2 when it cannot read a decision. `scripts/opa_smoke.sh` also exits 1
  for a denied plan; it exited 0.
- Policy rule 4 accepts only `cpu` as the fallback of an accelerator step. A
  `gpu` step with `fallback_resource_class: gpu` passed in v0.5.0 and is now
  denied as OMP-004. The Rego bundle also denies input with no events, or with
  events, services or steps that are missing, null or not lists; v0.5.0 denied
  nothing for `{"mission_id": "x"}`. The CLI validates a plan before OPA sees
  it, so the second change matters to callers that send OPA their own JSON.
- A step that names neither `command` nor `args` renders with neither, so the
  image's entrypoint runs. v0.5.0 gave it `sh -c 'echo "run <step>"'`, and the
  image's own program never ran. A step that names only `command` no longer
  gets that echo as `args`, and one that names only `args` keeps the image's
  entrypoint instead of `sh -c`. This holds for the Argo and the Kueue render.
  `demo_gpu_no_fallback.yaml` and `demo_gpu_fallback_fixed.yaml` now carry the
  demo command and render as before.
- A render refuses to replace a file in the output directory that this release
  did not write, and that includes v0.5.0 output, which has none of the
  ownership labels below. `render-kueue` and `render-argo --argo-lint` exit 2
  with `reason: not-owned`; plain `render-argo` exits 1 with a traceback.
  Render into an empty directory, or remove the v0.5.0 files first.
- `render-kueue` builds its output in a staging directory beside the output
  directory and renames it into place, so the parent must be writable and on
  the same filesystem. Where it is not, the command exits 2 with
  `staging_unavailable` and writes nothing; v0.5.0 wrote into the directory
  directly. `--staging-dir` names another directory on the output's
  filesystem. `render-argo --argo-lint` stages the same way.
- The plan schema refuses input v0.5.0 loaded. `needs_acceleration` and
  `ground_visibility` take only a YAML boolean; `"yes"` and `1` were read as
  true. A node-selector key with an empty prefix, such as `/foo`, is refused.
  `metadata` must be JSON data at every depth: string keys, and no sets,
  binary values, NaN, infinity or a container that holds itself. A set had no
  stable order and NaN reached the policy as null, so the policy could judge
  data the plan did not contain.
- The MCP `compile_plan` and `render_argo` tools return `status: "denied"` with
  the violations for a plan the policy denies, and render nothing. Their
  `unsafe_skip_policy` argument works only on a server started with
  `ORBITAL_MCP_ALLOW_POLICY_BYPASS=1`. `render_argo` returns the rendered YAML
  under `manifests`; in v0.5.0 it returned the names of files in a temporary
  directory it had already removed.
- Python 3.12 or newer is required; it was 3.10, which reached end of life in
  October 2026. PyYAML is 6.0.4, pydantic 2.14.4 (2.12.5's pydantic-core has no
  3.15 wheel), fastmcp 4.2.7 and mypy 2.4.1. `uv.lock` records the full set, and
  `uv sync --locked --extra dev --extra mcp` installs it. The suite passes on
  3.12, 3.13, 3.14 and 3.15. PyYAML 6.0.4 matches merged keys by string
  identity, so `<<: [*a, *b]` would take a's `p` but b's `priority`; the plan
  loader resolves merge keys itself and loads plans as 6.0.2 did.
- `install_argo.sh` installs Argo Workflows v4.1.7 and `install_kueue.sh` Kueue
  v0.21.1; both wait until the controller is available. They were v4.0.1 and
  v0.17.0. Neither has been run on the dev host.
- `install-dra-driver-cpu.sh` installs dra-driver-cpu v0.3.1, pinned by chart
  digest, with `helm upgrade --install`. It sets the chart's `kubeletRootDir`
  instead of patching the DaemonSet's hostPath, which v0.2.0 needed, and
  `--reset-then-reuse-values` keeps values such as `reservedCPUs` on a rerun.
  It ran `helm install` without a chart version, so a rerun failed and a new
  run took whatever chart was latest.
- The two `00-kueue-configuration-patch.yaml` files are gone. Each replaced
  the whole `kueue-manager-config` with a v0.17-era configuration, so applying
  one dropped every other setting, and applying the dra-paper-test file after
  the dra-unified one removed the `dra.cpu` mapping.
- `scripts/run_experiments.py` files a result under a path named for the day it
  ran and, for cluster experiments, the Kubernetes and Kueue versions the
  transcript read, and refuses to overwrite one already filed. The paths were
  fixed, so rerunning an experiment replaced the transcript a paper cites.
- CI is one job. It installs `uv.lock` on Python 3.12 and 3.15, runs the suite
  on both with pytest-xdist (coverage on 3.12), and runs the MCP checks that had
  a job of their own. Actions are pinned to commits, the token is read-only and
  not kept in the checkout, and a new push to a pull request cancels its older
  run. A weekly run adds 3.13, 3.14 and a run without xdist. The Argo CLI in CI
  is v4.1.7 (was v4.0.1).
- A YAML merge key followed by an explicit key is accepted again. Scanning for
  duplicates after the merge source was flattened in conflated an override with a
  key written twice, and rejected a document whose meaning YAML defines. The
  source a `<<:` pulls from is scanned in its own right, since it is a mapping
  the author wrote and is spliced in without ever being constructed: a step
  shared through an anchor could carry `resource_class` twice and load as the
  second one, reading as GPU and running as CPU. `<<` written twice in one
  mapping, and a mapping that merges itself, are refused for the same reason.
- Rendered objects are refused when their annotations would exceed the 262144
  bytes the API server accepts, rather than failing at apply.
- Files are published by renaming a sibling temporary file into place. Writing
  the destination directly follows a symlink, which redirects the write outside
  the output directory and past the ownership check; a symlink at a planned path
  is now refused outright, including one whose target does not exist yet --
  `Path.exists()` follows the link, so such a path read as free space. The
  published file keeps the mode the umask would have given it, because `mkstemp`
  creates 0600 and a rename keeps it, which would have narrowed every artifact
  to the user that rendered it.
- A quoted number must read as the number it becomes. `priority: "50"` is how a
  templated plan writes fifty and stays legal, but pydantic coerces a string with
  Python's numeric grammar, which is wider than the one a reader applies: `'1_0'`
  is ten, `'6e2'` is six hundred. That is the ambiguity the strict loader refuses
  a repeated key for, so it is refused here too.
- Every rendered Kubernetes object is held to the annotation budget. The two
  ResourceClaimTemplate renderers wrote the raw mission id without it, so a
  direct library call could build an object the API server refuses for size
  while the Workflow and Job for the same intent were refused. The budget is the
  API server's own object limit; a client-side `kubectl apply` additionally
  stores the object in a last-applied annotation, which is not counted here.
- A directory entry that cannot be read no longer reads as absent.
  `Path.glob` swallows the error scandir raises, so an unreadable output
  directory came back empty: nothing stale, and a `--prune` that reported
  nothing to do. Reading an artifact also refuses anything that is not a regular
  file -- a fifo named `*.yaml` blocked the read until someone wrote to it, and
  that read happens while the publish lock is held.
- The OPA input is serialised with `allow_nan=False`, and a payload that cannot
  be serialised, or an executable that has gone away since it was found, is a
  fail-closed engine result rather than an exception. The schema path already
  rejects a non-finite number, but `eval_policy` also takes a plain dict.
- The MCP tools require the plan path to be a file. A directory passed
  `exists()` and then failed inside the loader, escaping as a raw tool exception
  instead of the structured error every other rejection produces.
- A boolean is no longer read as an orbit or a duration, and a number is no
  longer read as a timestamp. `orbit: true` became orbit 1 and `timestamp: 0`
  became 1970-01-01, both of which name artifacts after something nobody wrote.
- `render-kueue` reports `status: "projected"` with `complete_service: false`
  when a service has more steps than the one container a Kueue Job carries, so
  automation keying on status does not treat an admission probe as the service.
- `--prune` and the overwrite check identify a mission by a fingerprint of its raw
  id, not by the sanitized `mission-id` label. Sanitizing is lossy: `foo_bar` and
  `foo.bar` both become `foo-bar`, so one mission could prune the other's
  artifacts, and with the same service and timestamp the second render replaced
  the first outright. A render now refuses to overwrite a file it does not own.
- The Kueue Job derives its resources and its own annotations from the step it
  runs. They came from the whole service, so a GPU step followed by an FPGA step
  was rejected as one Pod asking for both, although the Job holds only the GPU
  step. That service is legal and the Argo render expresses it as separate Pods.
- `render-argo` leaves an ordinary Workflow namespace-less again, so the
  namespace is chosen at `argo submit -n` or `kubectl apply -n` time.
  `--dra-fallback` still stamps one, because a claim template is namespaced and
  the Workflow that references it has to match.
- Mission-plan models reject non-finite numbers, and blank mission, service and
  instrument identifiers. `duration_seconds: .inf` is valid YAML, satisfies
  `ge=0`, and made the timeline analysis report a conflict with an event months
  away.
- Mission-plan models reject unknown fields. Pydantic ignores them by default, so
  `execution_mod: parallel` left the service sequential and
  `fallback_resource_clas: cpu` left an accelerator step with no fallback, and the
  plan was still reported schema-valid. `priority` also rejects a boolean, since
  YAML reads `yes`/`on` as one and Python reads it as 1, the lowest ORCHIDE tier.
- The Kueue Job is labelled `standalone-primary-step`, not `admission-proxy`. It
  is a workload of its own: it reserves quota for itself, does not gate the Argo
  Workflow, and applying both artifacts runs the primary step twice. Kueue's own
  Argo integration works the other way round, admitting each Pod Argo creates via
  a queue-name label, and is per-Pod rather than whole-workflow atomic.
- `--prune` deletes only artifacts belonging to the missions the current render
  wrote, identified by a `managed-by` label this tool stamps rather than by the
  `orbital/` prefix an operator may also use. Another mission's output in the
  same directory, the cluster-scoped priority classes, and a hand-written file
  are all out of scope.
- `render-argo --namespace` is stamped on the Workflow in every mode. It was
  applied only when a DRA claim template was also emitted, so a plain render
  accepted the flag and produced a namespace-less manifest.
- A resource request may not be negative, a ServiceAccount name is validated
  label by label, and step images, names and node-selector keys and values are
  checked when the plan loads.
- The Kueue Job records the step it runs and the steps it does not. A Kueue Job
  carries one container, so a multi-step service is admitted as its primary step;
  that projection is now on the object (`orbital/executed-step`,
  `orbital/steps-not-in-this-job`), in the CLI output, and in what the live
  validation reports, instead of a complete-looking artifact.
- A ServiceAccount name is validated as a DNS subdomain and a queue name as a
  subdomain capped at a label value's 63 characters. Both were checked as DNS
  labels, which rejects the dots and lengths the API server accepts (verified
  against a live API server).
- `render-kueue --dra-fallback` writes the scheduler-route `firstAvailable` claim
  to its own `*-scheduler-fallback.yaml` instead of the `*-kueue.yaml` bundle. The
  Job is admitted on the `exactly` claim and never references the `firstAvailable`
  one, so a single file read as though the admitted Job falls back, and applying it
  created a claim template nothing in the bundle consumed. Each rendered template
  now carries an `orbital/dra-route` label (`scheduler` or `kueue`).
- Workflow names are deduplicated after Kubernetes name normalization. Service ids
  that differ only in characters normalization drops (`foo_bar` vs `foo.bar`)
  previously produced one object name and one file, losing all but one service.
- A mission plan with a duplicate YAML mapping key is rejected rather than resolved
  to the last value.
- Operator-supplied `--namespace`, `--queue`, `--service-account` and the Kueue
  cpu/memory requests are validated before rendering, instead of being copied into
  the manifest and failing at `kubectl apply`. See the name-class entry above for
  which class each one is checked against.

- Every rendered object carries the labels `app.kubernetes.io/managed-by`,
  `orbital/mission-fingerprint`, `orbital/renderer`, `orbital/owner-scope`,
  `orbital/artifact-role` and `orbital/ownership-schema`, and the annotations
  `orbital/raw-mission-id` and `orbital/owner-id`. `--prune` and the overwrite
  check decide ownership from them. A leftover file that `--prune` cannot
  attribute to the renderer running is reported under `stale_not_ours` and
  kept.
- An input file the commands cannot use is reported as JSON on stderr. A file
  that cannot be read exits 2 with `input_unreadable`; one that is not YAML or
  not a valid plan exits 1 with `input_invalid`. In v0.5.0 each was a Python
  traceback with exit 1.
- `render-kueue` lists the files `kubectl apply` can take under `apply` and the
  files that need `kubectl create` under `create`. The Job uses `generateName`,
  so `kubectl apply -f <dir>` refuses it after applying everything else in the
  directory.
- The dev extra pins ruff 0.17.6, pytest 9.2.0, pytest-cov 7.1.0 and build
  1.6.1. Ruff selects E4, E7, E9 and F, its 0.15 default, so the upgrade does
  not change what is checked.
- CI runs on pull requests to any base branch. It ran only for pull requests
  into `main`, so a pull request stacked on another branch got no checks.
  `make` uses `.venv/bin/python` when it exists.

### Added
- Experiment harnesses for the compiler's output on a live cluster, each
  registered in `scripts/run_experiments.py`: `validate_kueue_compiled_jobs.sh`
  (every plan's `render-kueue` Jobs admitted and charged what they request),
  `validate_argo_dra_fallback.sh` (the `--dra-fallback` Workflow on the GPU, and
  on `dra.cpu` with the GPU held), `validate_server_dry_run.sh` (every rendered
  document through `kubectl create --dry-run=server`), `validate_kueue_demo.sh`
  (`kueue_demo_apply.sh`, the Kueue smoke and sample Jobs 05 and 06) and
  `check_argo_lint_unparseable.sh` (offline). `validate_dra_quota_cascade.sh`
  takes `JOB_SOURCE=compiler` for rendered GPU Jobs and `JOB_SOURCE=library` for
  two 3-CPU Jobs under a CPU quota of 4. `scripts/experiment_env.py` prints the
  stack lines these and `validate_live_cluster.sh` record: containerd, runc,
  kernel, driver charts and values, GPU driver and Kueue's deviceClassMappings.
- `validate_live_cluster.sh` passes the Argo step only when every DAG task has a
  Succeeded Pod node, and prints the digest of its plan.
- `scripts/validate_dra_unified.sh` runs the dra-unified demos 1-3 and the
  compiler's `--dra-fallback` output as one run with a pass condition each, under
  run-specific names. A failed teardown ends it at exit 3 with
  `RESULT: PASS, CLEANUP FAILED`. `run_experiments.py --only dra-unified` runs it.
- `scripts/kueue_device_class_mappings.py` adds `resources.deviceClassMappings`
  entries to `kueue-manager-config` and keeps the rest; comments outside the
  `resources` block survive whenever the edit parses back. It refuses a
  DeviceClass already mapped to another name, which Kueue v0.21.1 rejects at
  startup. `--apply` replaces the live ConfigMap and restarts the
  controller only when the merge changed it; without it the merge runs offline.
- `.github/workflows/kind.yml` runs `validate_live_cluster.sh`,
  `validate_kueue_priority.sh` (`REPS=2`), `validate_dra_unified.sh` and the 24
  kubectl parity tests on a kind v1.37.0 node with Kueue v0.21.1, Argo v4.1.7
  and dra-example-driver v0.5.0 serving `gpu.nvidia.com` and `dra.cpu`. It runs
  nightly, on demand and on pull requests labelled `kind`, and is not a
  required check. It cannot show NVIDIA driver behaviour, real CPU pinning or
  timing.
- pytest-xdist in the dev extra; `pytest -n 4` runs the suite in parallel.
- `scripts/benchmark_scaling.py` also prints Table V: Render (argo + kueue),
  Total (all phases summed per iteration) and parse share.
- CI checks the Rego bundle with `opa check --strict` and `opa fmt`, rendered
  manifests and `manifests/k8s` with kubeconform, and the workflows with
  actionlint and zizmor. Dependabot proposes action and `uv.lock` updates once
  a release is 7 days old.
- `render-argo --argo-lint`, an opt-in gate that renders into a staging directory,
  lints the set the output directory will hold, and publishes only if the linter
  accepts. The set linted is what the directory holds afterwards: what is there
  now, less what `--prune` is about to remove, plus what this render produces.
  The lock is taken before the directory is read rather than just before it is
  written, so the state the verdict describes is the state that gets published.
  Publishing rolls back on a filesystem error it can catch: displaced files are
  kept aside until the whole set lands and are restored if it does not. It is
  not crash-atomic to an external reader -- a process killed mid-publish still
  leaves a mixed directory, and a reader or a plain `render-argo` that does not
  take the lock can observe one. A rejection by the linter exits 1. Exit 2 is
  everything else, which is two situations and not one: a gate that never
  reached a verdict -- CLI absent, timeout, signal, an exit status that is not a
  verdict, nothing rendered to lint, no `fcntl` on this platform, or a
  destination that could not be read -- and a gate whose verdict was a pass but
  whose publish step did not finish, such as an interrupted rollback or a prune
  that stopped part-way. The second leaves the output directory changed, so the
  report carries `lint` and `output_modified` and a caller reads those rather
  than the exit status alone.
- A file the linter cannot parse is a failed verdict, not a pass. `argo lint`
  logs it and carries on, exiting 0 as long as anything else in the target
  lints -- which is always, because the gate stages its own manifests
  alongside. So the exit status alone said "these manifests are valid" about a
  set containing one the linter never read, and `kubectl apply -f <dir>` would
  choke on it. Measured on v4.0.1, v4.0.8 and v4.1.7.
- A destination that cannot be listed is an error rather than an empty
  directory, and a lock file that cannot be opened is `publish-lock-unavailable`
  rather than a traceback. The lock lives at a derivable path in the shared temp
  directory and is created 0666, because whoever renders first would otherwise
  own a 0600 file that every later user is refused on -- a permanent lockout of
  everyone but the first. The mode is set explicitly rather than left to the
  umask, which strips the group and other write bits on most defaults.
- The gate distinguishes the ways it can leave the output directory modified,
  because the caller can only act on the difference. `rollback-incomplete`
  lists both the displaced files it could not restore and the newly published
  files it could not remove; the second used to be swallowed, so a new artifact
  could survive a failed publish while the command reported the directory as
  rolled back. `prune-failed` says publication succeeded and pruning stopped
  part-way, naming what it removed and what it did not, instead of reporting a
  successful publish as a failed one that had been rolled back.
- `--prune` on `render-argo` and `render-kueue`. A render writes what the plan
  describes; it does not empty the output directory, so after a plan shrinks the
  manifests for what is gone stay behind and `kubectl apply -f <dir>` redeploys
  them. They are now reported under `stale` and removed only when asked, and only
  when they carry this tool's own labels.
- `render-argo --service-account`, for the kubectl-apply path: `argo submit
  --serviceaccount` cannot be used on the multi-doc `--dra-fallback` bundle,
  because `argo submit` drops the ResourceClaimTemplate document.
- `render-argo --dra-fallback --argo-resource-claims` declares the step's claim
  in the template's `resourceClaims` field, which Argo Workflows added in v4.1.0,
  instead of `podSpecPatch`. It is off by default because v4.0.x has no such
  field: `argo lint --offline` v4.0.1 rejects it as unknown, and v4.1.7 accepts
  it.

- `render-kueue --priority-class` labels each Job with
  `kueue.x-k8s.io/priority-class`, so Kueue sorts and preempts by mission
  priority. The four ORCHIDE tiers map to the WorkloadPriorityClasses
  `orbital-mission-critical`, `-high`, `-normal` and `-low`, with values 400,
  300, 200 and 100. `--emit-priority-classes` writes the four classes to
  `workload-priority-classes.yaml`, and `--priority-class-prefix` replaces the
  `orbital-` prefix. The Job and the classes carry
  `orbital/priority-mapping-version: v2`. In v0.5.0 priority was only a label
  and annotation that Kueue does not read.
- `render-argo --dra-fallback` writes the Workflow and a `firstAvailable`
  ResourceClaimTemplate into one file. The step that falls back requests the
  claim, and `podSpecPatch` adds it to the Pod. Both documents get a namespace,
  `orbital-demo` unless `--namespace` names another, because a Pod finds a
  claim template only in its own namespace. `argo submit` drops the template,
  so apply the file with `kubectl create` or `kubectl apply`.
- `render-argo` and `render-kueue` take a lock before they publish into the
  output directory. `--lock-timeout` bounds the wait, 150 s by default, and a
  timeout exits 2. The lock file is under `/tmp`; `--lock-dir` puts it in
  another absolute directory, which must have the sticky bit if other users can
  write it. `--lock-key` names the destination when writers reach one volume
  by different paths.
- `render-kueue --prune --prune-global` also removes the
  WorkloadPriorityClass file that this `--priority-class-prefix` wrote. A plain
  `--prune` leaves it, since other missions' Jobs may still name the classes.
- `render-argo --argo-bin` chooses the Argo CLI that `--argo-lint` runs.
- The Rego decision has a `violations` set. Each entry gives `rule`, a stable
  `rule_id` (`OMP-001` to `OMP-010`, and `OMP-STRUCTURAL` for malformed
  input), `severity` (T1 to T4), `provenance` (A or D), a JSON Pointer `path`
  and the `message`. `deny` is the list of messages, as before. The CLI and the
  MCP tools report these entries.
- The MCP `validate_plan` tool reports the policy verdict (`policy_allowed`,
  `violations`, `status: "policy_denied"`) as well as the schema check, and
  `explain_policy` adds `violations` and `denied` to OPA's raw output.
  `ORBITAL_MCP_POLICY_ENGINE` chooses the engine the tools use (`baseline` by
  default, or `opa`), and `ORBITAL_MCP_PLAN_ROOT` the directory they read plans
  from.
- The Rego bundle ships in the package, and the default `--bundle` points at
  it. `configs/policies` is a link to it.
- `scripts/run_experiments.py` runs the cluster and benchmark experiments and
  files a transcript only when it names HEAD, the tree was clean before and
  after the run, and it carries the harness checksum and the apiserver version.
  Any other transcript is kept as `<name>.rejected.txt` and the run exits 2.
  `--list` shows the experiments, and `--only` can be repeated. On Ctrl-C it
  waits for the harness to clean up, keeps its output as
  `<name>.interrupted.txt` and exits 130.
- `scripts/validate_kueue_priority.sh`, with the manifests in
  `manifests/k8s/kueue/priority-ordering/`, checks on a cluster that a Job
  rendered with `--priority-class` is admitted ahead of a lower-priority Job
  submitted before it, and that without the flag the earlier Job wins. Each arm runs `REPS` races (5 by default). All objects
  carry a run id and are removed at the end; a leak exits 3.
- `scripts/validate_dra_drivers.sh` checks that `nvidia-smi` in a
  `gpu.nvidia.com` claim sees the allocated GPU and that a `dra.cpu` claim pins
  one CPU. `scripts/validate_dra_quota_cascade.sh` checks that two GPU Jobs
  under a quota of 1 are admitted one at a time. Both are registered in the
  runner.
- `scripts/explore_kueue_merged_mapping.sh` maps `gpu.nvidia.com` and `dra.cpu`
  to one Kueue resource, submits the dra-unified demo 3 Job, and restores the
  Kueue configuration on exit. It changes the cluster's Kueue configuration,
  so the runner starts it only with `--only kueue-merged-mapping`.
- `scripts/benchmark_policy_engines.py` times the baseline and OPA engines on
  the same plans. It needs `opa`.
- `validate_live_cluster.sh` prints the commit, whether the tree was clean, its
  own checksum and the versions it reads from the cluster. It renders through
  `render-argo --argo-lint` and submits only when the lint passed. Every
  kubectl call has a request timeout, and an interrupt cleans up and exits 130
  or 143.
- `tests/rego/mission_plan_test.rego` tests each policy rule with `opa test`.
  CI runs it with `--fail-on-empty`, and `make rego-test` runs it locally.

### Fixed
- `manifests/k8s/kueue/06-sample-job-gpu.yaml` sets the `nvidia.com/gpu` limit.
  Without it the API server refused the Job ("Limit must be set for non
  overcommitable resources").
- The MCP server starts without FastMCP's banner. Before printing it, FastMCP
  asks pypi.org for a newer release with a 2 s timeout and caches only an answer
  it got. Where outbound packets are dropped, every start waited: `tools/list`
  answered after 2.5 s instead of 0.5 s.
- `scripts/ablation_study.py` and `scripts/benchmark_scaling.py` use the CLI's
  default bundle. They passed OPA the relative path `configs/policies` and failed
  when run from anywhere but the repository root.
- `scripts/opa_smoke.sh` evaluates the plan the CLI evaluates: validated, with
  defaults filled in. It sent the raw YAML, so it passed a quoted `priority: "0"`
  and an accelerated step with no `resource_class`, which the CLI denies.
- `scripts/kueue_integration_smoke.sh` checks the Workload of the Job it created,
  found by job uid; any admitted Workload in the namespace used to pass it. It
  also empties its output directory first: it found the Job file by pattern and
  could submit the previous run's plan.
- `orbital-demo-cq` covers `dra.gpu.nvidia.com`, which is what Kueue counts a
  compiled GPU claim as once `deviceClassMappings` maps `gpu.nvidia.com` to it,
  so the smoke's default GPU plan is admitted. It was not before
  (`NoMatchingFlavor`).
- `scripts/demo_phase2.sh` no longer ignores a failed OPA smoke.
- The CPU leg of a `--dra-fallback` claim requests one CPU (`dra.cpu/cpu: 1`).
  Without a count it took every unreserved CPU of the NUMA-node device. On a
  node with one NUMA node that leaves no CPU for other containers, which
  dra-driver-cpu v0.3.0 and later refuse to prepare, so the Pod stayed in
  ContainerCreating. With `cpuDeviceMode: individual` the leg now matches no
  device. The `dra-unified` templates had the same problem.
- The MCP `render_argo` tool reads the plan once. It judged the file and then
  handed the path to the writer, which read it again, so a file replaced between
  the two reads was rendered under a verdict reached on the content it replaced.
- Kubernetes quantity validation follows the documented `resource.Quantity`
  grammar rather than a character class, which accepted `.`, `1..2`, `1e`,
  `1.2.3` and `1K`. Checked differentially against `resource.ParseQuantity`;
  the harness is not in this repository.
- The MCP `render_argo` tool now fails closed with `policy_engine_unavailable`
  like the other tools, instead of calling the renderer directly and surfacing a
  raw exception.
- A required CI job installs the MCP extra and runs the MCP tests, treating a skip
  as a failure. FastMCP is in a separate extra that CI did not install, and the
  MCP test modules skip themselves without it, so the MCP surface was never
  exercised by the required check.
- CI installs the pinned Argo CLI and lints with it. The Argo smoke previously
  printed "argo CLI not found; skipped argo lint" and still passed, so its only
  real gate never ran.
- The `--dra-fallback` help and warning, the README and the DRA docs state the
  rule instead of quoting Kueue: Kueue does not admit a `firstAvailable` request
  whose alternatives map to different logical resources, as the GPU and CPU legs
  do. The quoted message was the one Kueue v0.17.3, v0.18.3 and v0.19.0 give for
  any `firstAvailable` request. v0.21 counts one whose alternatives ask for the
  same count and map to a single resource, and refuses this claim with a
  different message.
- The README said Kueue rejects a Job whose `kueue.x-k8s.io/priority-class` names
  a WorkloadPriorityClass that does not exist. On Kueue v0.21.1 the Job is
  created and stays suspended with no Workload; in three runs the Workload
  appeared 0.51 to 1.04 s after `kubectl create` of the class started.

- `render-kueue --dra-fallback` renders a `firstAvailable` claim only for an
  accelerator step that falls back to CPU. v0.5.0 also rendered one for a
  `cpu` step with a `gpu` fallback, a claim that prefers the CPU and falls back
  to the GPU. Two claim templates for a long service name no longer share a
  name: v0.5.0 cut the name after adding `-accel` or `-gpu`, so the second
  template replaced the first on apply.
- Two services with the same `service_id` in one event render to two files;
  the second gets `-2`. In v0.5.0 they had the same file name and the second
  overwrote the first.
- The Kueue Job carries the step's `preferred_node_selector` as a preferred
  node affinity, as the Argo Workflow does. v0.5.0 dropped it.
- `policy` works from any directory. Its default bundle was the relative path
  `configs/policies`, so outside the repository root OPA failed with `stat
  configs/policies: no such file or directory`.

### Documentation
- The dev-host docs and the dev-environment-setup skill describe the host as
  rebuilt on 2026-12-12 (Kubernetes v1.38.0-rc.1, Calico, Kueue v0.21.1, Argo
  v4.1.7). The Multus section is gone.
- Commands that failed are fixed or removed: `kubectl apply -f
  manifests/k8s/kueue/` (the sample Jobs use generateName), the Docker Compose
  section (the compiler image has no opa binary), `scripts/install_k3s.sh`, and
  the dra-paper-test rollback, which applied a stale backup.
- Statements the code contradicts are corrected, among them the traceability
  claim in the README, the threat model's T7 and T9 rows, and the golden case
  count.
- New: the MCP server's environment variables and start command
  (`docs/10_agents_and_mcp.md`), and a README table of the output-directory and
  lock flags. There is no console script; the CLI runs as
  `python -m orbital_mission_compiler.cli`.

## v0.5.0 (2026-07-29)

Unified GPU+CPU DRA and a scheduler-level accelerator fallback, re-validated on
Kueue v0.18.3, plus a reproducibility matrix binding the paper's DRA experiments to
exact versions and commits. This is the public release that reproduces the extended
arXiv version (the unified-DRA + scheduler-level-fallback section).

### Added
- `manifests/k8s/kueue/dra-unified/`: the unified GPU+CPU Kueue Configuration
  (`deviceClassMappings` for `gpu.nvidia.com` + `dra.cpu`), ResourceClaimTemplates
  (`firstAvailable` + `exactly`), the three demonstrations (CPU quota cascade,
  `firstAvailable` scheduler fallback, `firstAvailable`-under-Kueue rejection), and a
  dra-driver-cpu install script carrying the kubelet-root-dir workaround.
- `results-v0.18.3-20260716/`: captured live-cluster output for every DRA claim
  (K8s v1.36.1, Kueue v0.18.3, Quadro K2200).
- Compiler `--dra-fallback`: renders a scheduler-route `firstAvailable` RCT and a
  Kueue-route `exactly` RCT; unit + end-to-end CLI guard tests.
- `docs/17_reproducibility.md`: version/commit matrix + paper-claim-to-artifact map.

### Changed
- `render_kueue_job` never emits a `firstAvailable` claim (Kueue rejects it as
  Inadmissible); it uses the `exactly` `gpu.nvidia.com` claim, which Kueue
  quota-counts. Stale manifest/comment predictions corrected to the observed rejection.

## v0.4.2 (2026-07-07)

Camera-ready correctness + adversarial-review pass for the IEEE SMC-IT/SCC
2026 paper. Fixes two latent policy bugs found by review and adds the
experiments the camera-ready describes.

### Fixed
- **OPA Rule 4** (accelerator fallback): now fires on any `gpu`/`fpga` step
  that lacks a `fallback_resource_class`, independent of the optional
  `needs_acceleration` flag. Previously a GPU step that omitted the flag (it
  defaults to `false`) silently bypassed the check, and FPGA steps were not
  covered at all.
- **OPA Rule 10** (landscape_type): guards on `is_string()`, so a
  Pydantic-normalized `null`/absent value is permitted (the field is
  optional); previously Rego null-truthiness denied every plan that omitted
  it, including three shipped samples. A second clause rejects a present
  non-string value on the raw-JSON bypass path (defense-in-depth).
- **benchmark_scaling.py**: the `parse` phase now measures the real
  `yaml.safe_load` + `model_validate` load path, matching the paper's
  "parse (YAML + Pydantic)" figure.

### Added
- `baseline_validator.py` + tests: an in-process Python re-implementation of
  the ten deny rules, proven to reproduce OPA's accept/reject decision on the
  ablation corpus. The §V-B performance baseline.
- `scripts/mcp_agent_demo.py` + two demo plans + golden fixtures: an
  end-to-end demonstration of the MCP tool surface (§IV).
- `docs/experiments/2026-07-07-*.md`: OPA-vs-baseline, MCP demo, and
  30-iteration performance-scaling backing data (Table V).

## v0.4.1 (2026-06-16)

Camera-ready metadata sync. Same code surface as v0.4.0, but
CITATION.cff / README / pyproject.toml internally consistent with the
v0.4.1 version label. Repo metadata now references the Zenodo
**concept DOI** (10.5281/zenodo.19389694) which always resolves to the
latest published version. The paper itself cites the version-specific
DOI for this release (assigned by Zenodo at deposit time).

### Why a patch release
v0.4.0 archive contained `version: "0.3.0"` strings inside CITATION.cff
and pyproject.toml because those files were synced AFTER the v0.4.0 tag.
v0.4.1 closes that gap so the deposited archive is metadata-consistent.

## v0.4.0 (2026-06-16)

Camera-ready release for the IEEE SMC-IT/SCC 2026 paper. DOI:
10.5281/zenodo.20801470.

### Added
- `manifests/k8s/kueue/dra-paper-test/` reproducibility set (6 files)
  for the §V-E DRA Quota Cascade experiment: Kueue Configuration
  patch, ClusterQueue+LocalQueue+ResourceFlavor, ResourceClaimTemplate,
  two-Job test workload, README with apply order and rollback.
- `docs/experiments/2026-06-09-dra-quota-cascade-output.md` — captured
  live-cluster output (host kubeadm K8s v1.36.1 + Kueue v0.17.3 + NVIDIA
  DRA driver + NVIDIA GeForce GT 1030 single-GPU node).

### Notes
- v0.3.0 (the prior tag) is preserved as the §V-D RTX 5080 reference
  point. v0.4.0 adds the §V-E GT 1030 cascade artifacts on top.

## v0.3.0 (2026-04-05)

Tagged release used as the reference artifact for the IEEE SMC-IT/SCC 2026
paper submission (DOI: 10.5281/zenodo.19391965).

### Features
- Real GPU DRA (Dynamic Resource Allocation) experiments: live K8s 1.35 +
  Argo v4.0.1 + Kueue v0.17.0 validation with NVIDIA RTX 5080 against
  `gpu.nvidia.com` DeviceClass.
- Ablation harness (`scripts/ablation_study.py`) producing schema-only,
  policy-only, and combined detection rates across 12 error categories.
- Phase-wise scaling benchmark (`scripts/benchmark_scaling.py`) covering
  parse, OPA, compile, Argo render, and Kueue render at 10–1000 events.

### Testing
- 422 tests across 34 modules (419 passing, 3 skipped pending live cluster
  in author's local environment; 394 passing, 28 skipped in fresh
  environments without OPA binary, k3s, and Argo CLI installed).
- 13 golden translation evaluations comparing rendered IR against
  expected JSON.

### Documentation
- Traceability matrix mapping each schema field, Rego rule, and rendered
  artifact back to ORCHIDE slide references.
- Architecture documentation aligned with paper §III.

## v0.2.1 (2026-04-03)

### Features
- MCP tool expansion: `diff_plans` (structural diff between two mission
  plans) and `check_timeline_conflicts` (interval overlap detection).

### Code quality
- `cli.py` coverage 67% → 99%; total coverage 78% → 84%.

### Documentation
- README counts updated (155 tests, 6 MCP tools at the time).
- Added EUPL-1.2 license badge.

## v0.2.0 (2026-04-03)

### Security
- **S-H1**: MCP tools now validate file paths — reject traversal, absolute paths, directory components (CWE-22)
- **S-H2**: OPA subprocess has 30s timeout with `OPA_TIMEOUT_SECONDS` constant (CWE-400)
- **S-H3**: OPA stderr no longer leaked to caller (CWE-209)
- **S-M6**: opa_smoke.sh uses mktemp + trap cleanup (CWE-377)
- .gitignore adds .env exclusion

### Features
- **Parallel rendering**: `execution_mode: parallel` now produces fan-out DAG (no depends)
- Execution mode annotation (`orbital/execution-mode`) in rendered workflows

### Code quality
- **H-1**: policy.py stdout/stderr handling fixed
- **H-2**: workflow_name sanitized at creation time (unified truncation)
- **H-3**: `sanitize_k8s_name` renamed to public API (no underscore)
- **H-4**: eval_runner uses `__file__`-based paths (CWD-independent)
- `mcp/__init__.py` added, `MissionPlan.events` enforces min_length=1
- Priority range documented (0-100 vs ORCHIDE 1-4)

### Infrastructure
- GitHub Actions CI pipeline with coverage + OPA cache
- Docker image: non-root user, .dockerignore, smoke tests
- Makefile PYTHONPATH fixed (`make test` works for fresh clones)

### Testing
- 142+ tests (up from 98 in v0.1.0)
- MCP smoke tests (5 tools via async API)
- Docker smoke tests (3 tests, skip when no daemon)
- Security tests: path traversal (6), OPA timeout (3), policy output (4)
- Coverage ~78% (up from 57%)

### Documentation
- Strategic analysis document (docs/14_strategic_analysis.md)
- Full-review Phase 1-3 reports in .full-review/

## v0.1.1 (2026-04-02)

### Changes since v0.1.0
- Fix #8: compiler logs skipped non-acquisition events
- Fix #14: eval_runner auto-discovers golden cases via glob
- Fix schema gaps: orbit Field(ge=0), duration_seconds Field(ge=0), mission_id not empty
- Coverage 57% → 74%, compilation summary logging
- CI: pytest --cov, OPA cache, smoke all plans, pytest-cov==6.0.0

## v0.1.0 (2026-04-02)

First release of the ground-side ORCHIDE-aligned mission plan compiler.

### Core
- **Mission plan schema** aligned with ORCHIDE KubeCon EU 2026 slide 9: orbit, duration_seconds, landscape_type, StepPhase (preprocessing/ai/postprocessing), ExecutionMode (sequential/parallel).
- **Policy guardrails**: 10 OPA/Rego deny rules covering mission_id, events, services, GPU fallback, zero priority, acceleration coherence, download constraints, empty steps, landscape type.
- **Custom translation layer**: `compile_plan_to_intents()` produces `WorkflowIntent` IR with computed resource_hints (9 fields including execution_mode).
- **Argo Workflow renderer**: DAG-based workflows with phase annotations, priority metadata, resource hints, RFC 1123 name sanitization. Passes `argo lint` v4.0.1.
- **Kueue Job renderer**: optional admission mapping with GPU resource requests, nodeSelector, tolerations. Cluster admission confirmed via integration smoke test.

### Contracts (interface definitions only — no runtime)
- `contracts/simulation.py`: 5 models (AcquisitionReplayEvent, DownloadWindowEvent, WorkflowTrigger, SimulationTimeline, SimulationResult)
- `contracts/packaging.py`: 6 models (ApplicationIdentity, ApplicationInput/Output, RuntimePreference, PolicyHints, PackageManifest)
- `contracts/storage.py`: 3 models (FileRegistration, FileQuery, FileRecord)
- `contracts/monitor.py`: 3 models (MetricPoint, LogEntry, HealthStatus)
- `contracts/communication.py`: 2 models + 1 enum (DownlinkRequest, UplinkAck, UplinkStatus)
- `contracts/security.py`: 2 models (AuthToken, IntegrityCheck)

### Agent tooling
- Claude Code settings.json (defaultMode: plan, PostToolUse hook)
- 12 agents, 10 commands, 8 skills (includes wshobson/agents selection)
- Market positioning document with cross-validated competitive analysis

### Documentation
- 28 .md files aligned with ORCHIDE-complementary mission statement
- Source-to-ORCHIDE-slide mapping table in docs/04_architecture.md
- Validation layering table (schema vs policy defense-in-depth)

### Testing
- 98 tests across 8 test files
- 2 golden eval cases
- OPA smoke, Argo lint, Kueue integration smoke all passing
