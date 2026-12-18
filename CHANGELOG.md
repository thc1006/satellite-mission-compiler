# Changelog

## Unreleased

### Fixed

- The kind job installs Helm v4.3.3 itself, checksum-verified, instead of using the
  runner's. Helm v4.3.3 rejects an OCI chart reference with both a tag and a digest
  on install (helm/helm#33052), which failed the job once the runner image moved from
  v4.3.2; the job now pulls the dra-example-driver chart by digest, checks the
  archive's sha256 and installs the file.
- `install-dra-driver-cpu.sh` failed the same way under Helm v4.3.3. It now pulls
  the chart by its digest, checks the archive against `CHART_SHA256` (a different
  `CHART` needs its own value; empty skips the check) and installs the file. Helm v3.22.2, which the dev host
  runs, accepted the old form.

## v0.6.0 (2026-12-17)

DOI: 10.5281/zenodo.25323680.

Upgrades from v0.5.0 are most likely to break in four places. `compile`,
`render-argo` and `render-kueue` run the policy before they write anything: a
denied plan exits 1 and writes nothing, and without `opa` on `PATH` they exit 2.
A render refuses to replace output that this release did not write, including
v0.5.0 output, so render into an empty directory. The plan loader and schema
refuse input v0.5.0 accepted, such as duplicate keys and unknown fields. Python
3.12 or newer is required. The Changed list names the other changes in
behaviour.

The DRA, Kueue and Argo experiments run on a live cluster through
`scripts/run_experiments.py`, most with a pass condition written before the run.
The latest transcripts, from Kubernetes v1.38.0, Kueue v0.21.1, Argo Workflows
v4.1.7 and OPA v1.23.3, are in `docs/experiments/results/` and
`manifests/k8s/kueue/*/results/`. `docs/experiments/results/README.md` indexes
them.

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
  denied as OMP-004. The Rego bundle also denies input whose events, services
  or steps are missing, null or not lists; v0.5.0 denied nothing for
  `{"mission_id": "x"}`. The CLI validates a plan before OPA sees it, so the
  second change matters to callers that send OPA their own JSON.
- A step that names neither `command` nor `args` renders with neither, so the
  image's entrypoint runs. v0.5.0 gave it `sh -c 'echo "run <step>"'`, and the
  image's own program never ran. A step that names only `command` no longer
  gets that echo as `args`, and one that names only `args` keeps the image's
  entrypoint instead of `sh -c`. This holds for the Argo and the Kueue render.
  `demo_gpu_no_fallback.yaml` and `demo_gpu_fallback_fixed.yaml` now carry the
  demo command and render as before.
- A render refuses to replace a file in the output directory that this release
  did not write for the same mission. That includes v0.5.0 output, which has
  none of the ownership labels described below, and a symlink at an artifact's
  path, which v0.5.0 followed and wrote through. Missions `foo_bar` and
  `foo.bar` render to the same file name; in v0.5.0 the second replaced the
  first, and now it is refused. `render-argo` and `render-kueue` exit 2 with
  `reason: not-owned`. Render into an empty directory, or remove the v0.5.0
  files first.
- `render-kueue` builds its output in a staging directory beside the output
  directory and renames it into place, so the parent must be writable and on
  the same filesystem. Where it is not, the command exits 2 with
  `staging_unavailable` and writes nothing; v0.5.0 wrote into the directory
  directly. `--staging-dir` names another directory on the output's
  filesystem. `render-argo --argo-lint` stages the same way.
- `render-kueue` reports `status: "projected"` with `complete_service: false`,
  where v0.5.0 reported `ok`, when a service has more steps than the one
  container a Kueue Job carries. The Job runs the primary step, as in v0.5.0,
  and now says so: the annotations `orbital/executed-step`,
  `orbital/steps-not-in-this-job` and
  `orbital/kueue-artifact-role: standalone-primary-step`, a `step_projection`
  field in the output, and a warning. The Job is a workload of its own: it
  reserves quota for itself, does not gate the Argo Workflow, and applying both
  artifacts runs the primary step twice. Kueue's own Argo integration works the
  other way round, admitting each Pod Argo creates via a queue-name label, and
  is per-Pod rather than whole-workflow atomic.
- The plan loader refuses a key written twice in one mapping; v0.5.0 kept the
  last value. That includes a key repeated inside the mapping a `<<:` merges
  in, where a step shared through an anchor could carry `resource_class` twice
  and load as the second one, reading as GPU and running as CPU. `<<` written
  twice in one mapping, and a mapping that merges itself, are refused for the
  same reason. A merge key followed by an explicit key is an override, as YAML
  defines it, and still loads.
- Mission-plan models reject unknown fields. Pydantic ignores them by default,
  so in v0.5.0 `execution_mod: parallel` left the service sequential and
  `fallback_resource_clas: cpu` left an accelerator step with no fallback, and
  the plan was still reported schema-valid.
- The plan schema refuses values v0.5.0 read as something the author did not
  write. `priority` and `orbit` refuse a boolean: `priority: true` was 1, the
  lowest ORCHIDE tier, and `orbit: true` was orbit 1. `needs_acceleration` and
  `ground_visibility` take only a YAML boolean; `"yes"` and `1` were true. A
  quoted number must be a plain decimal: `priority: "50"` loads, and `"1_0"`,
  which Python reads as ten, is refused. `timestamp: 0` was 1970-01-01 and is
  refused. `duration_seconds: .inf` and other non-finite numbers are refused;
  with `.inf` the timeline analysis reported a conflict with an event months
  away.
- The plan schema refuses blank identifiers and malformed Kubernetes values. A
  `service_id`, step `name` or `image` that is empty or only spaces, and an
  acquisition event's `instrument` that is only spaces, is refused; v0.5.0
  accepted them. So is a node-selector key or value that is not a Kubernetes
  label, such as the key `/foo` or the value `bad value!`, which v0.5.0 also
  accepted.
- `metadata` must be JSON data, with YAML dates also accepted: string keys at
  every depth, and no sets, binary values, NaN, infinity or a container that
  holds itself. It may be at most 32 levels deep and hold at most 10000 values.
  v0.5.0 refused only a non-string top-level key. A set had no stable order and
  NaN reached the policy as null, so the policy could judge data the plan did
  not contain.
- `render-kueue --namespace` and `--queue` are checked before anything is
  written: a namespace as a DNS label, a queue name as a DNS subdomain of at
  most 63 characters. v0.5.0 copied them into the manifest, so `--queue
  Bad_Queue` rendered and failed at apply. A bad value, or a bad
  `--priority-class-prefix`, exits 2 with `"reason": "argument_invalid"` on
  stderr.
  `render_kueue_job` checks `cpu_request` and `memory_request` against the
  documented `resource.Quantity` grammar and refuses a negative value; v0.5.0
  checked only that they were not empty.
- The MCP tools apply the policy. `validate_plan` reports
  `status: "policy_denied"` for a schema-valid plan the policy denies, where
  v0.5.0 reported `validated`, and adds `policy_allowed` and `violations`.
  `compile_plan` and `render_argo` return `status: "denied"` with the
  violations and render nothing, and `policy_engine_unavailable` when the
  engine cannot run. Their `unsafe_skip_policy` argument works only on a
  server started with `ORBITAL_MCP_ALLOW_POLICY_BYPASS=1`. `render_argo`
  returns the rendered YAML under `manifests`; in v0.5.0 it returned the names
  of files in a temporary directory it had already removed. A plan path that is
  a directory is refused like any other bad path; in v0.5.0 the loader raised.
- Python 3.12 or newer is required; it was 3.10, which reached end of life in
  October 2026. PyYAML is 6.0.4, pydantic 2.14.4 (2.12.5's pydantic-core has no
  3.15 wheel), fastmcp 4.2.7 and mypy 2.4.1. `uv.lock` records the full set, and
  `uv sync --locked --extra dev --extra mcp` installs it. The suite passes on
  3.12, 3.13, 3.14 and 3.15. PyYAML 6.0.4 matches merged keys by string
  identity, so `<<: [*a, *b]` would take a's `p` but b's `priority`; the plan
  loader resolves merge keys itself and loads plans as 6.0.2 did.
- `scripts/bootstrap_local.sh` and `scripts/run_eval.sh` are removed. The first
  made a venv, ran `pip install -e ".[dev]"` and `scripts/verify.py`; the
  README's install step replaces it. The second ran what `make eval` runs.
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
- Every Workflow, Kueue Job and ResourceClaimTemplate carries the labels
  `app.kubernetes.io/managed-by`, `orbital/mission-fingerprint`,
  `orbital/renderer`, `orbital/owner-scope`, `orbital/artifact-role` and
  `orbital/ownership-schema`, and the annotations `orbital/raw-mission-id` and
  `orbital/owner-id`. The WorkloadPriorityClass objects carry the same labels
  except `orbital/mission-fingerprint`, and only `orbital/owner-id`, which
  holds the `--priority-class-prefix`. `--prune` and the overwrite check decide
  ownership from them. A render is refused when an object's annotations would
  exceed 262144 bytes, the API server's limit, rather than failing at apply; a
  client-side `kubectl apply` also stores the object in a last-applied
  annotation, which is not counted.
- A GPU claim template for a long workflow name keeps a hash of the full name.
  `render-kueue` on `sample_parallel_services.yaml` names it
  `...-2029-11-02t12-1adaff7b`, where v0.5.0 named it
  `...-2029-11-02t12-00-00z-g`.
- An input file the commands cannot use is reported as JSON on stderr. A file
  that cannot be read exits 2 with `input_unreadable`; one that is not YAML or
  not a valid plan exits 1 with `input_invalid`. In v0.5.0 each was a Python
  traceback with exit 1.
- `render-kueue` lists the files `kubectl apply` can take under `apply` and the
  files that need `kubectl create` under `create`. The Job uses `generateName`,
  so `kubectl apply -f <dir>` refuses it after applying everything else in the
  directory.
- Files are written to a temporary file beside the destination and renamed into
  place, with the mode the umask gives.
- `eval_policy` refuses input with NaN or infinity and returns exit 1 without
  running OPA; v0.5.0 sent it to OPA. An `opa` binary that is gone by the time
  it runs also gives a result instead of an exception.
- `render-kueue --dra-fallback` writes the scheduler-route `firstAvailable`
  claim to its own `*-scheduler-fallback.yaml` instead of the `*-kueue.yaml`
  bundle. The Job is admitted on the `exactly` claim and never references the
  `firstAvailable` one, so a single file read as though the admitted Job falls
  back, and applying it created a claim template nothing in the bundle
  consumed. Each rendered template now carries an `orbital/dra-route` label
  (`scheduler` or `kueue`).
- `scripts/argo_smoke.sh` lints with `argo lint --offline`, fails when the
  render produced no manifest, and with `REQUIRE_ARGO_LINT=1` fails when the
  Argo CLI is missing. v0.5.0 ran `argo lint` without `--offline`, which needs
  a cluster, and skipped it when the CLI was missing.
- CI installs `uv.lock` with uv and runs the suite with pytest-xdist on Python
  3.12, with coverage, and on 3.15; v0.5.0 ran `pip install -e ".[dev]"` on
  3.12. It installs the MCP extra and fails if an MCP test skips: v0.5.0 did
  not install the extra, so the MCP tests skipped themselves. It installs the
  Argo CLI v4.1.7 and the Argo smoke runs with `REQUIRE_ARGO_LINT=1`: in v0.5.0
  the smoke printed "argo CLI not found; skipped argo lint" and passed. CI runs
  on pull requests to any base branch, not only `main`. Actions are pinned to
  commits, the token is read-only and not kept in the checkout, and a new push
  to a pull request cancels its older run. A weekly run adds 3.13, 3.14 and a
  run without xdist.
- The dev extra pins ruff 0.17.6, pytest 9.2.0, pytest-cov 7.1.0 and build
  1.6.1. Ruff selects E4, E7, E9 and F, its 0.15 default, so the upgrade does
  not change what is checked.
- `make` runs `.venv/bin/python` when it exists, and `python3` otherwise;
  v0.5.0 always ran `python3`.
- CI, the kind job and the install docs use OPA v1.23.3;
  v0.5.0 used v1.15.1. The Rego bundle passes `opa check --strict`, `opa fmt`
  and `opa test` (37 of 37) on v1.23.3 unchanged, and every plan and fixture
  gets the same decision as on v1.15.1. CI installs `opa_linux_amd64`, which
  is statically linked; v1.22.0 deprecated the `_static` asset.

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
- Every cluster harness that renders through the CLI passes
  `--policy-engine opa`, and the library path of `validate_dra_quota_cascade.sh`
  passes `engine="opa"`, so the harness checksum pins the engine; a successful
  render does not say which engine judged the plan. `scripts/experiment_env.py`
  prints the `opa version` Version line and the resolved path of the binary,
  and `experiment_env.py opa` prints that line alone for
  `validate_dra_unified.sh`, `validate_dra_drivers.sh` and
  `validate_kueue_priority.sh`, which keep their own environment blocks.
  `validate_kueue_priority.sh` rendered with the baseline engine and now needs
  `opa`. `validate_kueue_compiled_jobs.sh` prints the engine behind the
  `demo_gpu_no_fallback.yaml` denial; the CLI's denial report does not name one.
- `validate_live_cluster.sh` passes the Argo step only when every DAG task has a
  Succeeded Pod node, and prints the digest of its plan.
- `scripts/validate_dra_unified.sh` runs the dra-unified demos 1-3 and the
  compiler's `--dra-fallback` output as one run with a pass condition each,
  under run-specific names. A failed teardown ends it at exit 3 with `RESULT:
  PASS, CLEANUP FAILED`. `run_experiments.py --only dra-unified` runs it.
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
- `scripts/benchmark_scaling.py` and `scripts/benchmark_policy_engines.py` run
  `--warmup` untimed iterations (default 3) before the timed ones and print the
  count in their header. Neither had a warm-up, so the first iterations were
  timed with the rest. Each transcript also records the CPU affinity, the
  scaling governor and current frequency of each allowed CPU, the load average
  before and after timing, and, when kubectl can read the cluster, each
  allocated dra.cpu claim; otherwise that line says "not read". The runner does
  not pin CPUs. dra-driver-cpu can give any unreserved CPU to a claim, so a
  timing run is meant to have none allocated.
- The scaling benchmark's transcript names the opa build its policy column
  timed, as the policy-engine benchmark, the ablation and the MCP demo do; it
  said only "available". All four read it the same way, with the binary's
  resolved path. The runner now refuses a scaling transcript without that line,
  and for all four an opa line that does not start with a version number.
- CI checks the Rego bundle with `opa check --strict` and `opa fmt`, rendered
  manifests and `manifests/k8s` with kubeconform, and the workflows with
  actionlint and zizmor. Dependabot proposes action and `uv.lock` updates once
  a release is 7 days old.
- `render-argo --argo-lint`, an opt-in gate that renders into a staging
  directory, lints the set the output directory will hold, and publishes only if
  the linter accepts. The set linted is what the directory holds afterwards:
  what is there now, less what `--prune` is about to remove, plus what this
  render produces. The lock is taken before the directory is read rather than
  just before it is written, so the state the verdict describes is the state
  that gets published. Publishing rolls back on a filesystem error it can catch:
  displaced files are kept aside until the whole set lands and are restored if
  it does not. It is not crash-atomic to an external reader: a process killed
  mid-publish still leaves a mixed directory, and a reader, which takes no lock,
  can observe one. A rejection by the linter exits 1. Exit 2 is everything else,
  which is two situations and not one. One is a gate that never reached a
  verdict: CLI absent, timeout, signal, an exit status that is not a verdict,
  nothing rendered to lint, no `fcntl` on this platform, or a destination that
  could not be read. The other is a gate whose verdict was a pass but whose
  publish step did not finish, such as an interrupted rollback or a prune that
  stopped part-way. The second leaves the output directory changed, so the
  report carries `lint` and `output_modified` and a caller reads those rather
  than the exit status alone.
- A file the linter cannot parse is a failed verdict, not a pass. `argo lint`
  logs it and carries on, exiting 0 as long as anything else in the target
  lints, which is always, because the gate stages its own manifests
  alongside. So the exit status alone said "these manifests are valid" about a
  set containing one the linter never read, and `kubectl apply -f <dir>` would
  choke on it. Measured on v4.0.1, v4.0.8 and v4.1.7.
- The publish lock file is created with mode 0666, set explicitly rather than
  left to the umask, so any user can open it, not only the one who created it. A
  lock file that cannot be opened is reported as `publish-lock-unavailable`, and
  a destination that cannot be listed is an error, not an empty directory.
- When `--argo-lint` leaves the output directory changed, the report says how.
  `rollback-incomplete` lists the displaced files it could not restore and the
  new files it could not remove. `prune-failed` says the publish succeeded and
  the prune stopped part way, naming what it removed and what it did not.
- `--prune` on `render-argo` and `render-kueue`. A render writes what the plan
  describes; it does not empty the output directory, so after a plan shrinks the
  manifests for what is gone stay behind and `kubectl apply -f <dir>` redeploys
  them. They are reported under `stale` and removed only when asked, and only
  when they carry this tool's own labels and belong to a mission the plan names,
  including one for which it renders nothing. A mission is identified by a
  fingerprint of its raw id, because the sanitized `mission-id` label is lossy:
  `foo_bar` and `foo.bar` both become `foo-bar`. A hand-written file is never
  removed, and the WorkloadPriorityClass file only with `--prune-global`.
- `render-argo --namespace` and `--service-account` set `metadata.namespace`
  and `spec.serviceAccountName` on the rendered objects. Without `--namespace`
  a Workflow has no namespace, as in v0.5.0. The service account is for the
  kubectl path: `argo submit --serviceaccount` cannot be used on the
  `--dra-fallback` file, because `argo submit` drops the ResourceClaimTemplate
  document. A namespace is checked as a DNS label and an account name as a DNS
  subdomain; a bad value exits 2 with `"reason": "argument_invalid"` on stderr
  before the output directory is created.
- `render-argo --dra-fallback --argo-resource-claims` declares the step's claim
  in the template's `resourceClaims` field, which Argo Workflows added in
  v4.1.0, instead of `podSpecPatch`. It is off by default because v4.0.x has no
  such field: `argo lint --offline` v4.0.1 rejects it as unknown, and v4.1.7
  accepts it.
- `render-argo` and `render-kueue` take `--dra-cpu-device-class` and
  `--dra-cpu-capacity-key` with `--dra-fallback`, and the library renderers a
  `dra_cpu` argument. They set the DeviceClass and the capacity key of the
  claim's CPU leg. dra-driver-cpu 0.4.0 renames them from `dra.cpu` and
  `dra.cpu/cpu` to `cpu.kubernetes.io` and `cpu`
  (kubernetes-sigs/dra-driver-cpu#422). The defaults stay the 0.3.x names, and
  output without the flags is unchanged. A class that is not a DNS subdomain,
  or a key that is not a qualified name, is a usage error.
- `render-kueue --priority-class` labels each Job with
  `kueue.x-k8s.io/priority-class`, so Kueue sorts and preempts by mission
  priority. The four ORCHIDE tiers map to the WorkloadPriorityClasses
  `orbital-mission-critical`, `-high`, `-normal` and `-low`, with values 400,
  300, 200 and 100. `--emit-priority-classes` writes the four classes to
  `workload-priority-classes.yaml`, and `--priority-class-prefix` replaces the
  `orbital-` prefix. The Job and the classes carry
  `orbital/priority-mapping-version: v2`. In v0.5.0 priority was only a label
  and annotation that Kueue does not read. Apply the classes first. On Kueue
  v0.21.1 a Job that names a class that does not exist is created and stays
  suspended with no Workload until the class exists.
  `validate_kueue_missing_priority_class.sh` checks that the Workload then
  appears within 2 s by the API server's one-second timestamps.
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
  and the `message`. `deny` is the list of messages, as before. The CLI and
  the MCP tools report these entries. `_rule_meta` gives each rule's severity
  and provenance.
- The MCP `explain_policy` tool adds `violations` and `denied` to OPA's raw
  output. `ORBITAL_MCP_POLICY_ENGINE` chooses the engine the tools use
  (`baseline` by default, or `opa`), and `ORBITAL_MCP_PLAN_ROOT` the directory
  they read plans from.
- The Rego bundle ships in the package, and the default `--bundle` points at
  it. `configs/policies` is a link to it.
- `scripts/run_experiments.py` runs the cluster and benchmark experiments. It
  files a transcript only when it names HEAD, the tree was clean before and
  after the run, it carries the harness checksum, and it records the
  environment the result depends on: the apiserver version for a cluster
  experiment, the CPU or the OPA build for a benchmark. Any other transcript is
  kept as `<name>.rejected.txt` and the run exits 2. A result goes under a path
  named for the UTC day it ran and, for a cluster experiment, the Kubernetes and
  Kueue versions the transcript read; a path that already holds a result is
  refused. `--list` shows the experiments, and `--only` can be repeated. On
  Ctrl-C it waits for the harness to clean up, keeps its output as
  `<name>.interrupted.txt` and exits 130.
- `scripts/validate_kueue_priority.sh`, with the manifests in
  `manifests/k8s/kueue/priority-ordering/`, checks on a cluster that a Job
  rendered with `--priority-class` is admitted ahead of a lower-priority Job
  submitted before it, and that without the flag the earlier Job wins. Each arm
  runs `REPS` races (5 by default). All objects carry a run id and are removed
  at the end; a leak exits 3.
- `scripts/validate_dra_drivers.sh` checks that `nvidia-smi` in a
  `gpu.nvidia.com` claim sees the allocated GPU and that a `dra.cpu` claim pins
  one CPU. `scripts/validate_dra_quota_cascade.sh` checks that two GPU Jobs
  under a quota of 1 are admitted one at a time. Both are registered in the
  runner.
- `validate_dra_drivers.sh` (`dra-drivers`) has a third check, a CUDA kernel
  on the GPU. Check 1 runs only `nvidia-smi`, which shows that the container
  sees the GPU, not that it computes. Check 3 deletes the check-2 Pod that holds
  the GPU and runs NVIDIA's vectorAdd sample
  (`nvcr.io/nvidia/k8s/cuda-sample:vectoradd-cuda12.5.0-ubuntu22.04`, pinned by
  digest) in a `gpu.nvidia.com` claim. It passes when the Pod Succeeded, its log
  has a `Test PASSED` line and no line containing "no kernel image", "error" or
  "fail" in any case, and the claim, read while the Pod still runs, is on the
  driver and device check 1 found in the ResourceSlice. The transcript prints
  the claim, the Pod phase and the log. A passing run reads PASS 6. The harness
  now deletes its namespace before the result line, and a namespace left
  behind, or one it could not look up, ends a passing run at exit 3. The
  harness has not run check 3 on a cluster yet.
- `scripts/explore_kueue_merged_mapping.sh` maps `gpu.nvidia.com` and `dra.cpu`
  to one Kueue resource, submits the dra-unified demo 3 Job, and restores the
  Kueue configuration on exit. It changes the cluster's Kueue configuration,
  so the runner starts it only with `--only kueue-merged-mapping`.
- `scripts/validate_kueue_missing_priority_class.sh`, registered as
  `kueue-missing-priority-class`. A CPU-only Job names a WorkloadPriorityClass
  that does not exist. It passes when the Job gets no Workload, stays
  suspended and has a `WorkloadPriorityClassNotFound` event for 90 s, and when,
  after the class is created, its Workload appears within 2 s by the server's
  timestamps, takes priority 100 from that class and is admitted. It also
  prints the `CreatedWorkload` event's microsecond time, which is not checked
  because it is read by the controller's clock. `OBSERVE` is refused when one
  of Kueue's retries (about 20, 41, 82 and 164 s after the Job) would fall in
  the seconds after the class. `REPS` rounds, default 3, under run-specific
  names.
- `scripts/validate_argo_resource_claims.sh`, registered as
  `argo-resource-claims`. It renders `render-argo --dra-fallback` in both claim
  shapes, lints both offline with the argo CLI on PATH (v4.1 or later; both must
  pass) and with the v4.0.1 CLI `ARGO_V401` names (podSpecPatch passes, the
  template `resourceClaims` field is an unknown field). The runner does not cite
  a run that skipped v4.0.1. It then runs
  `kubectl create --dry-run=server --validate=strict` on both bundles in a
  run-named namespace and passes when the server returns the claim as sent.
  The `--argo-resource-claims` entry above rested on two hand-run scripts.
- `validate_argo_dra_fallback.sh` takes `SHAPE=native`, which renders with
  `--argo-resource-claims` and runs that Workflow on the controller in both
  arms; it is registered as `argo-dra-fallback-native`. In that shape each arm
  has a third check: the Workflow, read back after it finished, and the step
  Pod's `ARGO_TEMPLATE` hold no `podSpecPatch`, and the Pod's
  `spec.resourceClaims` and claim status match the rendered `resourceClaims`.
  The harness refuses `SHAPE=native` unless every `workflow-controller` image
  is tagged v4.1.0 or later. `SHAPE=podSpecPatch`, the default, makes the same
  kubectl calls and render as before; `argo-gpu-real` and `argo-dra-fallback`
  now set it, so a `SHAPE` in the caller's environment cannot switch them. The
  native shape has not been run on a cluster yet.
- `scripts/record_offline_checks.sh`, registered as `offline-checks`. It runs
  the test suite on every Python from 3.12 to 3.15 that uv can find, under
  umask 0002 and 0022, says whether the kubectl parity tests ran or were
  skipped, and names each skipped test with its reason. Then
  `make demo-phase2`, `render-samples` and `compile-sample`, and the OPA and
  Argo smokes over every plan: `demo_gpu_no_fallback.yaml` must be denied for
  OMP-004 alone, and every other plan allowed and linted. Each step prints its
  exit status and a PASS or FAIL line. The environments go in `.venv-3.N`,
  which uv keeps out of git, so the statement that the suite passes on 3.12 to
  3.15 can be checked against a transcript.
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
- `scripts/mcp_agent_demo.py` (`mcp-agent-demo`) checks each tool result and
  exits 1 at the first that does not hold, naming the step and what it got.
  `validate_plan` and `explain_policy` must deny `demo_gpu_no_fallback.yaml`
  for OMP-004 and the missing `fallback_resource_class`, `explain_policy` must
  allow `demo_gpu_fallback_fixed.yaml` with no deny, its own `denied` verdict
  must agree at both steps, and `compile_plan` and `render_argo` must return
  `ok` with at least one intent and one manifest. It printed "plan admitted"
  and exited 0 whatever verdicts the tools returned. The output calls it a
  scripted client and says step 3 uses a corrected plan written in advance.
- `manifests/k8s/kueue/06-sample-job-gpu.yaml` sets the `nvidia.com/gpu` limit.
  Without it the API server refused the Job ("Limit must be set for non
  overcommitable resources").
- The MCP server starts without FastMCP's banner. Before printing it, FastMCP
  asks pypi.org for a newer release with a 2 s timeout and caches only an answer
  it got. Where outbound packets are dropped, every start waited: `tools/list`
  answered after 2.5 s instead of 0.5 s.
- `scripts/ablation_study.py` and `scripts/benchmark_scaling.py` use the CLI's
  default bundle. They passed OPA the relative path `configs/policies` and
  failed when run from anywhere but the repository root.
- `scripts/opa_smoke.sh` evaluates the plan the CLI evaluates: validated, with
  defaults filled in. It sent the raw YAML, so it passed a quoted `priority:
  "0"` and an accelerated step with no `resource_class`, which the CLI denies.
- `scripts/kueue_integration_smoke.sh` checks the Workload of the Job it
  created, found by job uid; any admitted Workload in the namespace used to pass
  it. It also empties its output directory first: it found the Job file by
  pattern and could submit the previous run's plan.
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
- `docs/17_reproducibility.md` states the rule instead of quoting Kueue, and the
  `--dra-fallback` help and warning state it too: Kueue does not admit a
  `firstAvailable` request whose alternatives map to different logical
  resources, as the GPU and CPU legs do. The quoted message was the one Kueue
  v0.17.3, v0.18.3 and v0.19.0 give for any `firstAvailable` request. v0.21
  counts one whose alternatives ask for the same count and map to a single
  resource, and refuses this claim with a different message.
- `render-kueue --dra-fallback` renders a `firstAvailable` claim only for an
  accelerator step that falls back to CPU. v0.5.0 also rendered one for a
  `cpu` step with a `gpu` fallback, a claim that prefers the CPU and falls back
  to the GPU. Two claim templates for a long service name no longer share a
  name: v0.5.0 cut the name after adding `-accel` or `-gpu`, so the second
  template replaced the first on apply.
- Two services in one event whose ids are equal, or equal after Kubernetes
  name normalization (`foo_bar` and `foo.bar`), render to two files; the second
  gets `-2`. In v0.5.0 they shared one file name and the second overwrote the
  first.
- The Kueue Job carries the step's `preferred_node_selector` as a preferred
  node affinity, as the Argo Workflow does. v0.5.0 dropped it.
- `policy` works from any directory. Its default bundle was the relative path
  `configs/policies`, so outside the repository root OPA failed with `stat
  configs/policies: no such file or directory`.
- `render-kueue` renders a service whose GPU step is followed by an FPGA step.
  v0.5.0 refused it as one Pod asking for both, although the Job holds only the
  GPU step. The Job's resources and annotations come from the step it runs, and
  the service-wide hints are kept as `orbital/service-requires-gpu` and
  `orbital/service-requires-fpga`.
- `scripts/explore_kueue_merged_mapping.sh` (E17) checks what its first sweep
  run missed. Before the change it pulls the controller's image in a throwaway
  Pod on the controller's node with `imagePullPolicy: Always` and refuses,
  changing nothing, if the pull fails or yields another digest; the first run
  lost its new controller to a 503 from registry.k8s.io. "Controller Ready",
  before the change, after it and after the restore, now needs every controller
  Pod to come from the expected ReplicaSet, be Ready and not deleting, and one
  of them to hold the leader lease; the restore had passed with a merged-mapping
  Pod still listed and before the restored Pod took the lease. Each probe polls
  ClusterQueue usage, 1 s between readings, while its Pod runs, prints each
  reading with the Pod's phase before and after it, and needs
  `dra.accelerator=1` in a reading with the Pod Running both times; a single
  read had seen 0 for a Workload charged 1. A Pod that never runs gets its
  PodScheduled message recorded. Each probe also checks the device:
  `gpu.nvidia.com` in A, `dra.cpu` in B. The restore patches the ConfigMap
  first, up to 5 tries, and rolls the Deployment back only once the ConfigMap
  holds the original text, because the controller reads it only when it starts.
  After the restore every controller container must be the one that ran before
  the change (same Pod UID and containerID), or its log must hold the
  "Configuration loaded" entry Kueue writes once at start at V(1), so at
  `--zap-log-level=1` or higher, with the backup's deviceClassMappings; a
  missing or unparseable entry fails, and a log `kubectl logs` cannot read is
  reported as such, with its error, and not also as passing. This shows the
  mappings the running container loaded. It is needed because a stuck merged
  rollout leaves the original Pod serving, and a container that restarts, or a
  Pod its ReplicaSet recreates, can load the merged mapping even after the
  restore write: kubelet refreshes a ConfigMap volume only on a later Pod sync
  and binds the subPath after the image pull. Before the change the harness
  refuses unless the running controller's entry shows the live ConfigMap's
  mappings; when the entry is missing it says that kubelet may have rotated the
  log (at containerLogMaxSize, 10Mi by default; `kubectl logs` reads only the
  current file) and that restarting the controller before the run logs it again.
  The transcript ends with whether the Kueue configuration was restored; when it
  was not, it always lists the controller Pods with their ReplicaSet and waiting
  reason and the lease holder, then by case: the ConfigMap and Deployment
  patches in that order when the ConfigMap patch failed, the Deployment patch
  when only it failed, the commands to watch the rollout when both were applied
  and the controller is not back, a delete of each Pod whose container did not
  log the backup's mappings, and a controller restart when it is back but the
  live objects differ from the backups. A leftover object ends a passing run at
  exit 3. A runner timeout sends SIGTERM and SIGKILL 10 s later, before the
  restore's wait of up to 300 s ends, so that transcript can stop before its
  verdict.
- `scripts/kueue_demo_apply.sh` exits 2 with a usage message when given any
  argument. It ignored arguments, so `--help` applied the demo manifests.
- `make render-samples`, `argo-smoke`, `demo-phase2` and `k8s-smoke` pass the
  Makefile's Python to the scripts as `PYTHON_BIN`. The scripts fell back to
  `python3`, which lacks the project's dependencies unless a venv is active.
- `manifests/examples/argo-gpu-cpu-fallback.yaml` is again what `render-argo`
  writes for `sample_gpu_cpu_fallback.yaml`. It lacked the ownership labels and
  had older DAG task names.

### Documentation
- The dev-host docs and the dev-environment-setup skill describe the host as
  rebuilt on 2026-12-12 and moved to Kubernetes v1.38.0 on 2026-12-17 (Calico,
  Kueue v0.21.1, Argo v4.1.7). The Multus section is gone.
- Commands that failed are fixed or removed: `kubectl apply -f
  manifests/k8s/kueue/` (the sample Jobs use generateName), the Docker Compose
  section (the compiler image has no opa binary), `scripts/install_k3s.sh`, and
  the dra-paper-test rollback, which applied a stale backup.
- Statements the code contradicts are corrected, among them the traceability
  claim in the README, the threat model's T7 and T9 rows, and the golden case
  count.
- New: the MCP server's environment variables and start command
  (`docs/10_agents_and_mcp.md`), and a table of the output-directory and lock
  flags in `docs/cli.md`. There is no console script; the CLI runs as
  `python -m orbital_mission_compiler.cli`.
- `docker-compose.yml` is removed. Its compiler service exited 2, because the
  image has no opa binary, and the compiler never called its OPA server.
- The April 2026 planning notes (docs/02, 05, 06 and 14_strategic_analysis)
  moved to `docs/archive/`. `docs/transcript_grounding.md`, a one-line pointer
  to `docs/00_transcript_grounding.md`, and the unreferenced
  `docs/experiments/2026-07-16-arxiv-v2-dev-plan.md` are removed.
- 31 files under `.claude/` (7 agents, 7 commands and 8 skills) were
  unmodified copies of MIT-licensed files from wshobson/agents without the
  license notice. They are
  no longer tracked; `.gitignore` keeps existing local copies out of commits.
- The traceability summary in docs/14_traceability_matrix.md counted 11 enum
  values and 3 author-imposed resource hints; there are 10 and 4. Its totals
  are now 57 items, 41 (72%) from ORCHIDE and 16 (28%) author-imposed.
- docs/15 and docs/16 cite CCSDS 529.0-G-1 (Mission Planning and Scheduling).
  They cited 522.0-B, which is Mission Operations: Common Services.

## v0.5.0 (2026-07-29)

Unified GPU+CPU DRA and a scheduler-level accelerator fallback, re-validated on
Kueue v0.18.3, plus a reproducibility matrix binding the paper's DRA experiments to
exact versions and commits. This is the tag that reproduces the extended arXiv
version (the unified-DRA + scheduler-level-fallback section). It was tagged but not
published as a GitHub release, so Zenodo has no record of it.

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
