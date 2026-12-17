"""The runner's citability gate, which is the only reason it exists.

Running an experiment is the easy half. The half that matters is refusing to file
a transcript that cannot be cited, because such a transcript sits in a results
directory looking exactly like a usable one.

Every check here is written against the fact that the transcript is produced by
the party being audited: the runner must compare it to something it obtained
itself, not merely search it for a reassuring string.
"""

import importlib.util
import subprocess
import sys
from pathlib import Path

import pytest

REPO = Path(__file__).resolve().parent.parent

# The recipe from the importlib docs, "Importing a source file directly". The
# sys.modules registration before exec_module is not optional here: the runner
# uses @dataclass under `from __future__ import annotations`, and dataclasses
# resolves those string annotations by looking the module up in sys.modules.
_spec = importlib.util.spec_from_file_location("_runner", REPO / "scripts" / "run_experiments.py")
runner = importlib.util.module_from_spec(_spec)
sys.modules[_spec.name] = runner
_spec.loader.exec_module(runner)

HEAD = "0123456789abcdef0123456789abcdef01234567"
DIGEST = "a" * 64


@pytest.fixture
def exp() -> "runner.Experiment":
    return runner.Experiment(name="t", script=Path("scripts/run_experiments.py"))


def _transcript(**overrides) -> str:
    parts = {
        "commit": f"  compiler commit: {HEAD}",
        "tree": "  working tree   : clean",
        "checksum": f"  harness sha256 : {DIGEST}",
        "module": f"  compiler module: {REPO}/src/orbital_mission_compiler/compiler.py",
        "env": "  kube-apiserver : v1.36.3",
    }
    parts.update(overrides)
    return "\n".join(v for v in parts.values() if v is not None)


INPUTS_DIGEST = "b" * 64


def _problems(
    exp, transcript, *, head=HEAD, digest=DIGEST, clean_after=True, inputs_sha=None
):
    return runner.citability_problems(
        transcript, exp, head, digest, clean_after, inputs_sha
    )


def test_a_complete_transcript_is_citable(exp):
    assert _problems(exp, _transcript()) == []


@pytest.mark.parametrize(
    "field,replacement,expected",
    [
        ("commit", None, "no 'compiler commit' line"),
        ("commit", "  compiler commit: " + "b" * 40, "but the run was at"),
        ("commit", "  compiler commit: unknown", "but the run was at"),
        ("tree", None, "no 'working tree' line"),
        ("tree", "  working tree   : DIRTY -- cannot be rebuilt", "reports the working tree as"),
        ("tree", "  working tree   : dirty", "reports the working tree as"),
        ("tree", "  working tree   : unknown", "reports the working tree as"),
        ("checksum", None, "no 'harness sha256' line"),
        ("checksum", "  harness sha256 : " + "f" * 64, "edited while it ran"),
        ("env", None, "the apiserver version"),
        ("env", "  kube-apiserver : unknown", "the apiserver version"),
        ("module", None, "no 'compiler module' line"),
        ("module", "  compiler module: /elsewhere/orbital_mission_compiler/compiler.py",
         "not in this repository"),
    ],
    ids=[
        "no-commit", "wrong-commit", "commit-unknown",
        "no-tree-state", "tree-DIRTY", "tree-lowercase-dirty", "tree-unknown",
        "no-checksum", "wrong-checksum",
        "no-environment", "environment-unknown",
        "no-module", "module-from-another-tree",
    ],
)
def test_each_missing_guarantee_is_reported(exp, field, replacement, expected):
    """One transcript, one guarantee removed at a time.

    Removing them one at a time rather than all together is what shows each check
    is load-bearing on its own: a gate that only fires when everything is missing
    would pass the realistic case, which is a transcript that is complete except
    for the one thing that matters.

    `tree-lowercase-dirty` and `tree-unknown` are here because the first version
    tested `"DIRTY" in transcript`, which accepted every other way of saying the
    same thing and also failed an honest run whose cluster output happened to
    contain the word.
    """
    problems = _problems(exp, _transcript(**{field: replacement}))
    assert any(expected in p for p in problems), problems


def test_the_fields_are_read_as_fields_not_found_as_substrings(exp):
    """A transcript that mentions the values in prose is not a transcript that has them.

    The first version searched the whole transcript for the commit SHA and the
    digest, so a failure dump quoting either -- or a sentence saying the commit was
    reverted -- satisfied the check that exists to establish the opposite.
    """
    prose = (
        f"note: the commit {HEAD} was reverted before this run\n"
        "warning: the working tree may be stale\n"
        f"debug: expected harness sha256 {DIGEST} but verification was skipped\n"
        "TODO: kube-apiserver : v1.99 is untested\n"
    )
    problems = _problems(exp, prose)
    assert len(problems) >= 3, problems


@pytest.fixture
def exp_with_inputs() -> "runner.Experiment":
    """An experiment whose meaning lives in files other than the script.

    The DRA harness is the real case: the queue sizing and the two claim shapes
    are in its templates, and the script only submits them.
    """
    return runner.Experiment(
        name="t",
        script=Path("scripts/run_experiments.py"),
        inputs=("manifests/**/harness-*.yaml",),
    )


def test_an_experiment_without_declared_inputs_needs_no_inputs_line(exp):
    """Most harnesses apply nothing but themselves; they must not be asked for it."""
    assert _problems(exp, _transcript()) == []


def test_a_declared_input_set_must_be_accounted_for(exp_with_inputs):
    """A template is half of what such a run does, so an unchecked one is a hole.

    Digesting the entry point alone was the original behaviour, and under it an
    edited template produced a different experiment under an unchanged digest --
    every citability check still passed.
    """
    problems = _problems(
        exp_with_inputs, _transcript(), inputs_sha=INPUTS_DIGEST
    )
    assert any("no 'inputs sha256' line" in p for p in problems), problems


def test_an_edited_template_is_caught_the_way_an_edited_script_is(exp_with_inputs):
    transcript = _transcript(inputs=f"  inputs sha256  : {'c' * 64}")
    problems = _problems(exp_with_inputs, transcript, inputs_sha=INPUTS_DIGEST)
    assert any("a template was edited while it ran" in p for p in problems), problems


def test_a_matching_template_digest_is_accepted(exp_with_inputs):
    transcript = _transcript(inputs=f"  inputs sha256  : {INPUTS_DIGEST}")
    assert _problems(exp_with_inputs, transcript, inputs_sha=INPUTS_DIGEST) == []


def test_declaring_inputs_that_match_no_file_is_a_problem(exp_with_inputs):
    """Otherwise the check passes by being empty.

    `inputs_digest(())` is a fixed value -- the hash of a single newline -- so every
    experiment whose glob went stale would agree with every other, and the run
    would report that its templates were unchanged because it found none.
    """
    transcript = _transcript(inputs=f"  inputs sha256  : {INPUTS_DIGEST}")
    problems = _problems(exp_with_inputs, transcript, inputs_sha=None)
    assert any("none of the patterns matched a file" in p for p in problems), problems


def test_the_inputs_digest_does_not_depend_on_where_the_checkout_lives(tmp_path):
    """Two clones of the same files must produce the same figure.

    sha256sum prints paths, so folding its output in wholesale gives a digest that
    changes on `git clone` to another directory -- which is exactly the comparison
    the digest exists to support.
    """
    contents = {"harness-00.yaml": b"kind: Namespace\n", "harness-01.yaml": b"kind: Job\n"}
    digests = []
    for clone in ("one", "two/deeper"):
        root = tmp_path / clone
        root.mkdir(parents=True)
        paths = []
        for name, body in contents.items():
            (root / name).write_bytes(body)
            paths.append(root / name)
        digests.append(runner.inputs_digest(paths))
    assert digests[0] == digests[1]


def test_the_inputs_digest_does_not_depend_on_the_order_they_are_listed(tmp_path):
    """glob order is filesystem order, and it differs between machines."""
    a, b = tmp_path / "harness-00.yaml", tmp_path / "harness-01.yaml"
    a.write_bytes(b"kind: Namespace\n")
    b.write_bytes(b"kind: Job\n")
    assert runner.inputs_digest([a, b]) == runner.inputs_digest([b, a])


def test_an_edited_template_changes_the_inputs_digest(tmp_path):
    """The check is only worth having if the digest actually moves."""
    template = tmp_path / "harness-00.yaml"
    template.write_bytes(b'nominalQuota: "1"\n')
    before = runner.inputs_digest([template])
    template.write_bytes(b'nominalQuota: "2"\n')
    assert runner.inputs_digest([template]) != before


def test_a_tree_dirtied_during_the_run_is_caught(exp):
    """The transcript's own line is printed at the start and cannot know.

    The worktree check used to run only before the experiment, and a long run --
    the priority proof takes twenty minutes -- is exactly when an edit lands.
    """
    problems = _problems(exp, _transcript(), clean_after=False)
    assert any("while the experiment was running" in p for p in problems), problems


def test_git_failing_is_not_an_answer(tmp_path, monkeypatch):
    """A repository git cannot read must not read as a clean one at commit "".

    This is the failure the whole gate turned on. `_git` returned stdout and
    ignored the exit status, so any git failure produced the empty string: the
    worktree looked clean, the resolved commit was "", and the substring search for
    "" matched every transcript. A transcript whose own text said
    `compiler commit: unknown` was filed as a result.
    """
    fake = tmp_path / "norepo"
    (fake / "scripts").mkdir(parents=True)
    script = fake / "scripts" / "x.sh"
    script.write_text(
        "#!/bin/sh\n"
        "echo '  compiler commit: unknown'\n"
        "echo '  working tree   : clean'\n"
        "echo '  kube-apiserver : v1.36.3'\n",
        encoding="utf-8",
    )
    monkeypatch.setattr(runner, "REPO", fake)
    outcome, detail = runner.run(
        runner.Experiment(name="x", script=Path("scripts/x.sh")), fake / "out"
    )
    assert outcome == "not-citable", (outcome, detail)
    assert "not a git repository" in detail or "failed" in detail


def test_stderr_reaches_the_transcript(tmp_path, monkeypatch):
    """The lines that matter most were the ones being discarded.

    The priority harness names the cluster-scoped objects it could not delete on
    stderr, and the live-cluster script rejects a bad argument there before it has
    printed anything at all. Capturing stdout only turned the second into four
    complaints about an empty transcript and lost the first entirely.
    """
    repo = tmp_path / "repo"
    (repo / "scripts").mkdir(parents=True)
    subprocess.run(["git", "init", "-q", str(repo)], check=True)
    subprocess.run(["git", "-C", str(repo), "config", "user.email", "t@t"], check=True)
    subprocess.run(["git", "-C", str(repo), "config", "user.name", "t"], check=True)
    script = repo / "scripts" / "x.sh"
    script.write_text("#!/bin/sh\necho 'to stderr, and it matters' >&2\nexit 9\n", encoding="utf-8")
    (repo / ".gitignore").write_text("out/\n", encoding="utf-8")
    subprocess.run(["git", "-C", str(repo), "add", "-A"], check=True)
    subprocess.run(["git", "-C", str(repo), "commit", "-qm", "x"], check=True)

    monkeypatch.setattr(runner, "REPO", repo)
    outcome, detail = runner.run(
        runner.Experiment(name="x", script=Path("scripts/x.sh")), repo / "out"
    )
    kept = (repo / "out" / "x.rejected.txt").read_text(encoding="utf-8")
    assert "to stderr, and it matters" in kept
    # Both problems are reported: the exit status and why it cannot be cited.
    assert outcome == "not-citable" and "exit 9" in detail, (outcome, detail)


def _tiny_repo(tmp_path, body: str) -> Path:
    repo = tmp_path / "repo"
    (repo / "scripts").mkdir(parents=True)
    subprocess.run(["git", "init", "-q", str(repo)], check=True)
    subprocess.run(["git", "-C", str(repo), "config", "user.email", "t@t"], check=True)
    subprocess.run(["git", "-C", str(repo), "config", "user.name", "t"], check=True)
    (repo / "scripts" / "x.sh").write_text(body, encoding="utf-8")
    (repo / ".gitignore").write_text("out/\n", encoding="utf-8")
    subprocess.run(["git", "-C", str(repo), "add", "-A"], check=True)
    subprocess.run(["git", "-C", str(repo), "commit", "-qm", "x"], check=True)
    return repo


def test_a_citable_result_is_not_written_into_the_tree_until_the_end(tmp_path, monkeypatch):
    """Because the NEXT experiment's harness reads the tree with a plain git status.

    The runner forgives paths it filed itself, and it can only ever forgive them
    for its own check: a harness prints its own `working tree:` line and cannot be
    told. So filing between experiments made every experiment after the first
    report DIRTY and have its transcript rejected -- for a file this runner had
    just created, in the same invocation.
    """
    repo = _tiny_repo(
        tmp_path,
        "#!/bin/sh\n"
        "echo '  compiler commit: '$(git -C \"$(dirname \"$0\")/..\" rev-parse HEAD)\n"
        "echo '  working tree   : clean'\n"
        "echo '  harness sha256 : '$(sha256sum \"$0\" | cut -d' ' -f1)\n"
        "echo \"  compiler module: $REPO_MARKER\"\n"
        "echo '  kube-apiserver : v1.36.3'\n",
    )
    monkeypatch.setattr(runner, "REPO", repo)
    exp = runner.Experiment(
        name="x",
        script=Path("scripts/x.sh"),
        env={"REPO_MARKER": str(repo / "src" / "orbital_mission_compiler" / "compiler.py")},
        result_path=Path("docs/results/x.txt"),
    )
    pending: list = []
    outcome, _ = runner.run(exp, repo / "out", set(), pending)

    assert outcome == "ok", outcome
    assert not (repo / "docs" / "results" / "x.txt").exists(), (
        "the result must still be queued, not in the tree"
    )
    assert [p for p, _ in pending] == [Path("docs/results/x.txt")]

    runner.file_results(pending)
    assert (repo / "docs" / "results" / "x.txt").exists()


def test_a_rejected_run_does_not_leave_the_previous_result_in_place(tmp_path, monkeypatch):
    """Otherwise a regression keeps yesterday's passing transcript on disk."""
    repo = tmp_path / "repo"
    (repo / "scripts").mkdir(parents=True)
    subprocess.run(["git", "init", "-q", str(repo)], check=True)
    subprocess.run(["git", "-C", str(repo), "config", "user.email", "t@t"], check=True)
    subprocess.run(["git", "-C", str(repo), "config", "user.name", "t"], check=True)
    (repo / "scripts" / "x.sh").write_text("#!/bin/sh\nexit 0\n", encoding="utf-8")
    # As in the repository: the results directory is ignored, because a runner that
    # dirties the tree makes its own next run uncitable. Without this the run is
    # refused before it starts and this test never reaches what it is about.
    (repo / ".gitignore").write_text("out/\n", encoding="utf-8")
    subprocess.run(["git", "-C", str(repo), "add", "-A"], check=True)
    subprocess.run(["git", "-C", str(repo), "commit", "-qm", "x"], check=True)

    results = repo / "out"
    results.mkdir()
    stale = results / "x.txt"
    stale.write_text("RESULT: PASS  (from a previous, better day)\n", encoding="utf-8")

    monkeypatch.setattr(runner, "REPO", repo)
    runner.run(runner.Experiment(name="x", script=Path("scripts/x.sh")), results)
    assert not stale.exists(), "a rejected run must not leave the last good result behind"


def test_a_result_is_named_after_the_stack_the_transcript_read():
    exp = runner.Experiment(
        name="x",
        script=Path("scripts/x.sh"),
        result_path=Path("r/run-{date}-k8s-{k8s}-kueue-{kueue}.txt"),
    )
    transcript = (
        "  kube-apiserver : v1.38.0-rc.1\n"
        "  kueue image    : registry.k8s.io/kueue/kueue:v0.21.1@sha256:abc\n"
    )
    assert runner.result_target(exp, transcript, "2026-12-12") == (
        Path("r/run-2026-12-12-k8s-1.38.0-rc.1-kueue-0.21.1.txt"), ""
    )

    target, why = runner.result_target(exp, "  kube-apiserver : v1.38.0\n", "2026-12-12")
    assert target is None and "kueue image" in why

    unread = "  kube-apiserver : unknown\n  kueue image    : x:v0.21.1\n"
    target, why = runner.result_target(exp, unread, "2026-12-12")
    assert target is None and "kube-apiserver" in why


def test_a_filed_result_is_never_overwritten(tmp_path, monkeypatch):
    """The old transcripts are what the papers cite; a rerun must land beside them."""
    repo = _tiny_repo(
        tmp_path,
        "#!/bin/sh\n"
        "echo '  compiler commit: '$(git -C \"$(dirname \"$0\")/..\" rev-parse HEAD)\n"
        "echo '  working tree   : clean'\n"
        "echo '  harness sha256 : '$(sha256sum \"$0\" | cut -d' ' -f1)\n"
        "echo \"  compiler module: $REPO_MARKER\"\n"
        "echo '  kube-apiserver : v1.36.3'\n",
    )
    filed = repo / "docs" / "results" / "x-1.36.3.txt"
    filed.parent.mkdir(parents=True)
    filed.write_text("the cited run\n", encoding="utf-8")
    subprocess.run(["git", "-C", str(repo), "add", "-A"], check=True)
    subprocess.run(["git", "-C", str(repo), "commit", "-qm", "filed"], check=True)

    monkeypatch.setattr(runner, "REPO", repo)
    exp = runner.Experiment(
        name="x",
        script=Path("scripts/x.sh"),
        env={"REPO_MARKER": str(repo / "src" / "orbital_mission_compiler" / "compiler.py")},
        result_path=Path("docs/results/x-{k8s}.txt"),
    )
    pending: list = []
    outcome, detail = runner.run(exp, repo / "out", set(), pending)

    assert outcome == "not-citable" and "never overwritten" in detail
    assert pending == []
    assert filed.read_text(encoding="utf-8") == "the cited run\n"


def test_every_registered_result_path_is_a_template_that_names_its_run():
    """A fixed path is what let a rerun overwrite the transcript a paper cites."""
    for exp in runner.EXPERIMENTS:
        assert exp.result_path is not None, exp.name
        assert "{date}" in str(exp.result_path), exp.name


def test_a_bare_run_leaves_out_what_runs_only_by_name(monkeypatch):
    """kueue-merged-mapping rewrites Kueue's configuration; running everything must not."""
    plain = runner.Experiment(name="plain", script=Path("scripts/x.sh"))
    named = runner.Experiment(name="named", script=Path("scripts/y.sh"), only_by_name=True)
    monkeypatch.setattr(runner, "EXPERIMENTS", [plain, named])

    assert runner.select(set()) == [plain]
    assert runner.select({"named"}) == [named]
    assert runner.select({"plain", "named"}) == [plain, named]


def test_the_merged_mapping_experiment_runs_only_by_name():
    assert "kueue-merged-mapping" in {e.name for e in runner.EXPERIMENTS}
    assert "kueue-merged-mapping" not in {e.name for e in runner.select(set())}


def test_every_registered_input_pattern_matches_a_file():
    """A pattern that matches nothing is otherwise reported only after the run."""
    for exp in runner.EXPERIMENTS:
        for pattern in exp.inputs:
            assert sorted(REPO.glob(pattern)), f"{exp.name}: {pattern}"


def test_experiments_sharing_a_script_differ_in_how_they_run_it():
    """The cascade harness runs three experiments; an unset JOB_SOURCE would merge two."""
    by_script: dict = {}
    for exp in runner.EXPERIMENTS:
        by_script.setdefault(exp.script, []).append(exp)
    for script, exps in by_script.items():
        if len(exps) > 1:
            envs = [tuple(sorted(e.env.items())) for e in exps]
            assert all(envs) and len(set(envs)) == len(envs), script


def test_the_argo_lint_experiment_reads_the_cli_version():
    (exp,) = [e for e in runner.EXPERIMENTS if e.name == "argo-lint-unparseable"]
    import re

    assert re.search(exp.environment_marker, "  argo CLI       : argo: v4.1.7\n", re.M)
    assert not re.search(exp.environment_marker, "  argo CLI       : unknown\n", re.M)


def test_argo_resource_claims_is_citable_only_with_the_v401_lint():
    (exp,) = [e for e in runner.EXPERIMENTS if e.name == "argo-resource-claims"]
    import re

    assert re.search(exp.environment_marker, "  argo v4.0.1 CLI: argo: v4.0.1 (/opt/argo)\n", re.M)
    assert not re.search(
        exp.environment_marker, "  argo v4.0.1 CLI: not run (ARGO_V401 is not set)\n", re.M
    )


def test_the_native_claim_run_is_its_own_experiment_beside_the_registered_two():
    by_name = {e.name: e for e in runner.EXPERIMENTS}
    native = by_name["argo-dra-fallback-native"]
    paths = {by_name[n].result_path for n in ("argo-gpu-real", "argo-dra-fallback")}

    assert native.script == by_name["argo-dra-fallback"].script
    assert native.env == {"ARMS": "free held", "SHAPE": "native"}
    assert native.result_path not in paths and native.inputs == runner.ARGO_DRA_INPUTS
    # The runner passes the caller's environment through, so each entry names its shape.
    assert by_name["argo-gpu-real"].env == {"ARMS": "free", "SHAPE": "podSpecPatch"}
    assert by_name["argo-dra-fallback"].env == {"ARMS": "free held", "SHAPE": "podSpecPatch"}


def test_the_offline_checks_record_an_interpreter_and_no_cluster_version():
    (exp,) = [e for e in runner.EXPERIMENTS if e.name == "offline-checks"]
    import re

    assert re.search(exp.environment_marker, "  python 3.12    : /usr/bin/python3.12 (3.12.16)\n", re.M)
    assert not re.search(exp.environment_marker, "  python 3.13    : not available through uv\n", re.M)
    assert "{k8s}" not in str(exp.result_path) and "{kueue}" not in str(exp.result_path)


def test_ctrl_c_on_the_runner_stops_the_harness(tmp_path, monkeypatch):
    """The harness runs in its own session, so Ctrl-C does not reach it by itself."""
    marker = tmp_path / "trap-ran"
    repo = _tiny_repo(
        tmp_path,
        # Short sleeps: one that misses the SIGTERM must not hold the pipe for long.
        f"#!/bin/bash\ntrap 'echo done > {marker}' EXIT\necho started\n"
        "while :; do sleep 0.1; done\n",
    )
    real_popen = subprocess.Popen

    class InterruptedPopen(real_popen):
        interrupted = False

        def communicate(self, *args, **kwargs):
            # Only the harness's first wait; git runs through Popen as well.
            if self.args[0] == "bash" and not InterruptedPopen.interrupted:
                InterruptedPopen.interrupted = True
                self.stdout.readline()  # the harness is up and has set its trap
                raise KeyboardInterrupt
            return super().communicate(*args, **kwargs)

    monkeypatch.setattr(runner, "REPO", repo)
    monkeypatch.setattr(runner.subprocess, "Popen", InterruptedPopen)
    with pytest.raises(KeyboardInterrupt):
        runner.run(runner.Experiment(name="x", script=Path("scripts/x.sh")), repo / "out")
    assert marker.read_text(encoding="utf-8") == "done\n"


def test_a_second_ctrl_c_does_not_cut_the_harness_cleanup_short(tmp_path, monkeypatch):
    """The cleanup takes time, and the transcript is kept with a warning, as on a timeout."""
    import signal
    import threading

    marker = tmp_path / "trap-ran"
    repo = _tiny_repo(
        tmp_path,
        f"#!/bin/bash\ntrap 'sleep 1; echo cleaned up; echo done > {marker}' EXIT\n"
        "echo started\nwhile :; do sleep 0.1; done\n",
    )
    real_popen = subprocess.Popen

    class InterruptedPopen(real_popen):
        interrupted = False

        def communicate(self, *args, **kwargs):
            if self.args[0] == "bash" and not InterruptedPopen.interrupted:
                InterruptedPopen.interrupted = True
                self.stdout.readline()
                # The second Ctrl-C lands while the runner waits for the cleanup.
                threading.Timer(0.3, os.kill, (os.getpid(), signal.SIGINT)).start()
                raise KeyboardInterrupt
            return super().communicate(*args, **kwargs)

    import os

    monkeypatch.setattr(runner, "REPO", repo)
    monkeypatch.setattr(runner.subprocess, "Popen", InterruptedPopen)
    with pytest.raises(runner.Interrupted, match="check for leftover objects"):
        runner.run(runner.Experiment(name="x", script=Path("scripts/x.sh")), repo / "out")
    assert marker.read_text(encoding="utf-8") == "done\n"
    assert "cleaned up" in (repo / "out" / "x.interrupted.txt").read_text(encoding="utf-8")


def test_scaling_needs_the_cpu_and_the_opa_build():
    scaling = next(e for e in runner.EXPERIMENTS if e.name == "scaling")
    cpu = "  cpu            : Intel(R) Core(TM) Ultra 7 265"
    for opa, citable in [
        ("  opa            : 1.15.1 (/opt/opa)", True),
        ("  opa            : unknown (opa version exited 1) (/opt/opa)", False),
        ("  opa            : not on PATH", False),
        ("  opa            : available", False),
        (None, False),
    ]:
        env = cpu if opa is None else f"{cpu}\n{opa}"
        problems = _problems(scaling, _transcript(env=env))
        assert any("OPA build" in p for p in problems) is not citable, opa


@pytest.mark.parametrize("name", ["ablation", "policy-engines", "mcp-agent-demo"])
def test_the_opa_marker_needs_a_version_number(name):
    exp = next(e for e in runner.EXPERIMENTS if e.name == name)
    for opa, citable in [
        ("  opa            : 1.15.1 (/opt/opa)", True),
        ("  opa            : unknown (opa version exited 1) (/opt/opa)", False),
        ("  opa            : not on PATH", False),
        ("  opa            : available", False),
    ]:
        problems = _problems(exp, _transcript(env=opa))
        assert any("OPA build" in p for p in problems) is not citable, (name, opa)
