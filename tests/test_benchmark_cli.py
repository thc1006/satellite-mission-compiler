"""Tests for benchmark_scaling.py CLI argument parsing and JSON output.

Validates the argparse interface, JSON output structure, --skip-policy
flag, and custom --sizes handling. Uses minimal sizes and iterations
to keep tests fast.
"""

from __future__ import annotations

import importlib.util
import json
from pathlib import Path

import pytest

from orbital_mission_compiler.policy import opa_available

# The benchmark script lives in scripts/ and is not a package module.
# Load via importlib to avoid mutating sys.path for the whole test run.
_SCRIPT_PATH = Path(__file__).resolve().parent.parent / "scripts" / "benchmark_scaling.py"
_spec = importlib.util.spec_from_file_location("benchmark_scaling", _SCRIPT_PATH)
assert _spec is not None and _spec.loader is not None
_mod = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(_mod)

PLAN_SIZES = _mod.PLAN_SIZES
build_parser = _mod.build_parser
main = _mod.main
parse_sizes = _mod.parse_sizes
run_benchmark = _mod.run_benchmark


class TestParseSizes:
    """Tests for the parse_sizes helper."""

    def test_default_sizes_match_module_constant(self):
        """build_parser default (None) should cause main() to use PLAN_SIZES."""
        parser = build_parser()
        args = parser.parse_args([])
        assert args.sizes is None
        # When None, main() falls back to PLAN_SIZES — verify structural invariants
        assert isinstance(PLAN_SIZES, list)
        assert PLAN_SIZES
        assert all(isinstance(s, int) and s > 0 for s in PLAN_SIZES)

    def test_parse_single_size(self):
        """A single integer should produce a one-element list."""
        assert parse_sizes("10") == [10]

    def test_parse_multiple_sizes(self):
        """Comma-separated values should produce a matching list."""
        assert parse_sizes("10,50,100") == [10, 50, 100]

    def test_parse_sizes_strips_whitespace(self):
        """Whitespace around values should be ignored."""
        assert parse_sizes(" 10 , 50 ") == [10, 50]

    def test_parse_sizes_rejects_non_integer(self):
        """Non-integer values should raise ArgumentTypeError."""
        import argparse

        with pytest.raises(argparse.ArgumentTypeError, match="Invalid size value"):
            parse_sizes("10,abc")

    def test_parse_sizes_rejects_zero(self):
        """Zero should be rejected as a size."""
        import argparse

        with pytest.raises(argparse.ArgumentTypeError, match="must be a positive integer"):
            parse_sizes("0")

    def test_parse_sizes_rejects_negative(self):
        """Negative values should be rejected."""
        import argparse

        with pytest.raises(argparse.ArgumentTypeError, match="must be a positive integer"):
            parse_sizes("-5")

    def test_parse_sizes_rejects_empty(self):
        """An empty string should be rejected."""
        import argparse

        with pytest.raises(argparse.ArgumentTypeError, match="at least one positive integer"):
            parse_sizes("")


class TestBenchmarkJsonOutput:
    """Tests for JSON output via --output flag."""

    def test_json_output_structure(self, tmp_path: Path):
        """Running with --output should produce a well-formed JSON file."""
        out_file = tmp_path / "bench.json"
        main(["--sizes", "10", "--iterations", "1", "--skip-policy", "--output", str(out_file)])

        assert out_file.exists()
        data = json.loads(out_file.read_text(encoding="utf-8"))

        # Top-level structure
        assert "metadata" in data
        assert "results" in data

        # Metadata fields
        meta = data["metadata"]
        assert meta["sizes"] == [10]
        assert meta["iterations"] == 1
        assert meta["policy_skipped"] is True
        assert meta["timing_unit"] == "seconds"
        assert "timestamp" in meta

        # Results structure
        assert len(data["results"]) == 1
        row = data["results"][0]
        assert row["n_events"] == 10
        assert row["iterations"] == 1
        for phase in ("parse_mean", "parse_std", "compile_mean", "compile_std",
                       "argo_mean", "argo_std", "kueue_mean", "kueue_std"):
            assert phase in row
            assert isinstance(row[phase], (int, float))

    def test_json_output_nonexistent_parent(self, tmp_path: Path):
        """A path with missing parent directory should exit with error."""
        bad_path = tmp_path / "does_not_exist" / "bench.json"
        with pytest.raises(SystemExit):
            main(["--sizes", "10", "--iterations", "1", "--skip-policy", "--output", str(bad_path)])

    def test_no_json_when_output_omitted(self, capsys):
        """Without --output, no JSON file should be created."""
        main(["--sizes", "10", "--iterations", "1", "--skip-policy"])
        captured = capsys.readouterr()
        # Should have table output but no "Results written" line
        assert "Scaling benchmark" in captured.out
        assert "Results written" not in captured.out


class TestSkipPolicyFlag:
    """Tests for the --skip-policy flag."""

    def test_skip_policy_excludes_policy_fields(self, tmp_path: Path):
        """With --skip-policy, results should not contain policy_mean/policy_std."""
        out_file = tmp_path / "bench.json"
        main(["--sizes", "10", "--iterations", "1", "--skip-policy", "--output", str(out_file)])

        data = json.loads(out_file.read_text(encoding="utf-8"))
        assert data["metadata"]["policy_skipped"] is True
        row = data["results"][0]
        assert "policy_mean" not in row
        assert "policy_std" not in row

    @pytest.mark.skipif(not opa_available(), reason="OPA CLI not installed")
    def test_with_policy_includes_policy_fields(self, tmp_path: Path):
        """Without --skip-policy (and OPA available), results should contain policy fields."""
        out_file = tmp_path / "bench.json"
        main(["--sizes", "10", "--iterations", "1", "--output", str(out_file)])

        data = json.loads(out_file.read_text(encoding="utf-8"))
        assert data["metadata"]["policy_skipped"] is False
        row = data["results"][0]
        assert "policy_mean" in row
        assert "policy_std" in row


class TestCustomSizes:
    """Tests for custom --sizes values."""

    def test_two_sizes_produce_two_results(self, tmp_path: Path):
        """--sizes '10,50' should produce exactly 2 result entries."""
        out_file = tmp_path / "bench.json"
        main(["--sizes", "10,50", "--iterations", "1", "--skip-policy", "--output", str(out_file)])

        data = json.loads(out_file.read_text(encoding="utf-8"))
        assert len(data["results"]) == 2
        assert data["results"][0]["n_events"] == 10
        assert data["results"][1]["n_events"] == 50
        assert data["metadata"]["sizes"] == [10, 50]

    def test_single_size_produces_one_result(self, tmp_path: Path):
        """--sizes '10' should produce exactly 1 result entry."""
        out_file = tmp_path / "bench.json"
        main(["--sizes", "10", "--iterations", "1", "--skip-policy", "--output", str(out_file)])

        data = json.loads(out_file.read_text(encoding="utf-8"))
        assert len(data["results"]) == 1
        assert data["results"][0]["n_events"] == 10



def test_render_and_total_are_per_iteration_sums(monkeypatch):
    """Table V's Total includes OPA and its std is that of the per-iteration sums,
    which no combination of the phases' own means and stds reproduces."""
    import statistics

    class _Plan:
        def model_dump(self, mode):
            return {}

    times = {
        "parse": iter([1.0, 2.0, 3.0]),
        "policy": iter([10.0, 30.0, 20.0]),
        "compile": iter([0.1, 0.2, 0.3]),
        "argo": iter([1.0, 1.0, 4.0]),
        "kueue": iter([2.0, 0.0, 0.0]),
    }
    monkeypatch.setattr(_mod, "_time_parse", lambda y: (_Plan(), next(times["parse"])))
    monkeypatch.setattr(_mod, "_time_policy", lambda p: next(times["policy"]))
    monkeypatch.setattr(_mod, "_time_compile", lambda p: ([], next(times["compile"])))
    monkeypatch.setattr(_mod, "_time_argo_render", lambda i: next(times["argo"]))
    monkeypatch.setattr(_mod, "_time_kueue_render", lambda i: next(times["kueue"]))

    (row,) = run_benchmark(sizes=[1], iterations=3)
    render = [3.0, 1.0, 4.0]
    total = [14.1, 33.2, 27.3]
    assert row["render_mean"] == pytest.approx(statistics.mean(render))
    assert row["render_std"] == pytest.approx(statistics.stdev(render))
    assert row["total_mean"] == pytest.approx(statistics.mean(total))
    assert row["total_std"] == pytest.approx(statistics.stdev(total))


def test_total_is_not_reported_without_the_policy_phase():
    (row,) = run_benchmark(sizes=[5], iterations=2, skip_policy=True)
    assert "total_mean" not in row and "policy_mean" not in row


@pytest.mark.skipif(not opa_available(), reason="OPA CLI not installed")
def test_the_benchmark_does_not_depend_on_the_working_directory(tmp_path, monkeypatch):
    """The bundle was the relative path configs/policies, so the benchmark
    failed when run from anywhere but the repository root."""
    monkeypatch.chdir(tmp_path)
    (row,) = run_benchmark(sizes=[5], iterations=1)
    assert row["policy_mean"] > 0


def test_warmup_iterations_run_and_are_not_timed(monkeypatch):
    """Three slow warm-up calls per phase, then two timed ones; only the timed count."""
    calls = {"parse": 0, "policy": 0, "compile": 0, "argo": 0, "kueue": 0}

    class _Plan:
        def model_dump(self, mode):
            return {}

    def phase(name):
        calls[name] += 1
        return 100.0 if calls[name] <= 3 else 1.0

    monkeypatch.setattr(_mod, "_time_parse", lambda y: (_Plan(), phase("parse")))
    monkeypatch.setattr(_mod, "_time_policy", lambda p: phase("policy"))
    monkeypatch.setattr(_mod, "_time_compile", lambda p: ([], phase("compile")))
    monkeypatch.setattr(_mod, "_time_argo_render", lambda i: phase("argo"))
    monkeypatch.setattr(_mod, "_time_kueue_render", lambda i: phase("kueue"))

    (row,) = run_benchmark(sizes=[1], iterations=2, warmup=3)

    assert calls == {name: 5 for name in calls}
    assert row["iterations"] == 2
    for name in ("parse", "policy", "compile", "argo", "kueue"):
        assert row[f"{name}_mean"] == 1.0, name
    assert row["total_mean"] == 5.0


def test_the_transcript_records_warmup_and_what_the_timing_depends_on(capsys, tmp_path, monkeypatch):
    from orbital_mission_compiler import provenance

    monkeypatch.setattr(provenance, "dra_cpu_claims", lambda: "0 allocated")
    out_file = tmp_path / "r.json"
    main(["--sizes", "5", "--iterations", "1", "--warmup", "2", "--skip-policy",
          "--output", str(out_file)])
    out = capsys.readouterr().out

    assert "iterations=1, warmup=2" in out
    assert "cpu affinity" in out and "cpufreq" in out
    assert "(before timing)" in out and "load average after timing:" in out
    assert "dra.cpu claims : 0 allocated (before timing)" in out
    assert json.loads(out_file.read_text())["metadata"]["warmup"] == 2


def test_negative_warmup_is_refused(capsys):
    with pytest.raises(SystemExit):
        main(["--sizes", "5", "--warmup", "-1", "--skip-policy"])
    assert "--warmup must not be negative" in capsys.readouterr().err
