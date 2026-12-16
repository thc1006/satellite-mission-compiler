#!/usr/bin/env python3
"""Scaling benchmark for the satellite mission compiler pipeline.

Generates synthetic mission plans with varying event counts and
measures each pipeline phase separately: parse, policy (OPA),
compile, argo_render, kueue_render.

Usage:
    PYTHONPATH=src:. python3 scripts/benchmark_scaling.py
    PYTHONPATH=src:. python3 scripts/benchmark_scaling.py --sizes 10,50 --iterations 5
    PYTHONPATH=src:. python3 scripts/benchmark_scaling.py --output results.json
    PYTHONPATH=src:. python3 scripts/benchmark_scaling.py --skip-policy

Run it pinned with taskset while no dra.cpu claim is allocated; the transcript records the
affinity, governor, frequency, load and the dra.cpu claims kubectl can read.
"""

from __future__ import annotations

import argparse
import json
import statistics
import sys
import time
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

import yaml

from orbital_mission_compiler.benchmark import generate_synthetic_plan
from orbital_mission_compiler.compiler import (
    DEFAULT_POLICY_BUNDLE,
    compile_plan_to_intents,
    render_argo_workflow,
    render_kueue_job,
)
from orbital_mission_compiler.policy import eval_policy, opa_available
from orbital_mission_compiler.provenance import emit, load_average, timing_environment
from orbital_mission_compiler.schemas import MissionPlan

BUNDLE = DEFAULT_POLICY_BUNDLE
DECISION = "data.orbitalmission"
PLAN_SIZES = [10, 50, 100, 500, 1000]
ITERATIONS = 10
WARMUP = 3


def _time_parse(plan_yaml: str) -> tuple[MissionPlan, float]:
    """Time the real parse path: YAML load + Pydantic validation.

    Mirrors compiler.load_mission_plan (yaml.safe_load + model_validate) so the
    measured "parse" cost matches the paper's "parse (YAML + Pydantic)" figure
    rather than Pydantic validation of a pre-built dict alone. For large plans
    the pure-Python YAML load dominates this phase. Returns (plan, elapsed_seconds).
    """
    start = time.perf_counter()
    plan = MissionPlan.model_validate(yaml.safe_load(plan_yaml))
    elapsed = time.perf_counter() - start
    return plan, elapsed


def _time_policy(policy_input: dict[str, Any]) -> float:
    """Time OPA policy evaluation. Returns elapsed_seconds.

    Args:
        policy_input: A JSON-normalised dict (from MissionPlan.model_dump(mode="json")).
    """
    start = time.perf_counter()
    rc, raw = eval_policy(BUNDLE, policy_input, DECISION)
    elapsed = time.perf_counter() - start
    if rc != 0:
        raise RuntimeError(f"OPA eval failed (rc={rc}): {raw}")
    result = json.loads(raw)
    allowed = result["result"][0]["expressions"][0]["value"]["allow"]
    if not allowed:
        deny = result["result"][0]["expressions"][0]["value"].get("deny", [])
        raise RuntimeError(f"OPA denied plan: {deny}")
    return elapsed


def _time_compile(plan: MissionPlan) -> tuple[list, float]:
    """Time compilation to workflow intents. Returns (intents, elapsed_seconds)."""
    start = time.perf_counter()
    intents = compile_plan_to_intents(plan)
    elapsed = time.perf_counter() - start
    return intents, elapsed


def _time_argo_render(intents: list) -> float:
    """Time Argo workflow rendering for all intents. Returns elapsed_seconds."""
    start = time.perf_counter()
    for intent in intents:
        render_argo_workflow(intent)
    elapsed = time.perf_counter() - start
    return elapsed


def _time_kueue_render(intents: list) -> float:
    """Time Kueue job rendering for all intents. Returns elapsed_seconds."""
    start = time.perf_counter()
    for intent in intents:
        render_kueue_job(intent)
    elapsed = time.perf_counter() - start
    return elapsed


def run_benchmark(
    sizes: list[int] | None = None,
    iterations: int = ITERATIONS,
    skip_policy: bool = False,
    warmup: int = 0,
) -> list[dict[str, Any]]:
    """Run the scaling benchmark across plan sizes.

    Args:
        sizes: List of event counts to benchmark. Defaults to PLAN_SIZES.
        iterations: Number of iterations per size. Defaults to ITERATIONS.
        skip_policy: If True, skip OPA policy phase (when OPA is unavailable).
        warmup: Untimed iterations run per size before the timed ones.

    Returns:
        List of result dicts with timing statistics per plan size.
    """
    if sizes is None:
        sizes = list(PLAN_SIZES)

    results = []
    for n in sizes:
        plan_dict = generate_synthetic_plan(n)
        # Serialize to YAML once, outside the timing loop: the parse phase
        # times YAML load + Pydantic validation (the real load_mission_plan
        # path), not the cost of producing the YAML text.
        plan_yaml = yaml.safe_dump(plan_dict, sort_keys=False)

        parse_times = []
        policy_times = []
        compile_times = []
        argo_times = []
        kueue_times = []
        # Table V's Render and Total: per-iteration sums, so their std is the
        # std of the sum rather than one derived from the phases'.
        render_times = []
        total_times = []

        for _ in range(warmup):
            plan, _ = _time_parse(plan_yaml)
            if not skip_policy:
                _time_policy(plan.model_dump(mode="json"))
            intents, _ = _time_compile(plan)
            _time_argo_render(intents)
            _time_kueue_render(intents)

        for _ in range(iterations):
            plan, t_parse = _time_parse(plan_yaml)
            parse_times.append(t_parse)

            t_policy = 0.0
            if not skip_policy:
                policy_input = plan.model_dump(mode="json")
                t_policy = _time_policy(policy_input)
                policy_times.append(t_policy)

            intents, t_compile = _time_compile(plan)
            compile_times.append(t_compile)

            t_argo = _time_argo_render(intents)
            argo_times.append(t_argo)

            t_kueue = _time_kueue_render(intents)
            kueue_times.append(t_kueue)

            render_times.append(t_argo + t_kueue)
            if not skip_policy:
                total_times.append(t_parse + t_policy + t_compile + t_argo + t_kueue)

        row: dict[str, Any] = {
            "n_events": n,
            "iterations": iterations,
            "parse_mean": statistics.mean(parse_times),
            "parse_std": statistics.stdev(parse_times) if len(parse_times) > 1 else 0.0,
            "compile_mean": statistics.mean(compile_times),
            "compile_std": statistics.stdev(compile_times) if len(compile_times) > 1 else 0.0,
            "argo_mean": statistics.mean(argo_times),
            "argo_std": statistics.stdev(argo_times) if len(argo_times) > 1 else 0.0,
            "kueue_mean": statistics.mean(kueue_times),
            "kueue_std": statistics.stdev(kueue_times) if len(kueue_times) > 1 else 0.0,
            "render_mean": statistics.mean(render_times),
            "render_std": statistics.stdev(render_times) if len(render_times) > 1 else 0.0,
        }
        if not skip_policy:
            row["policy_mean"] = statistics.mean(policy_times)
            row["policy_std"] = statistics.stdev(policy_times) if len(policy_times) > 1 else 0.0
            row["total_mean"] = statistics.mean(total_times)
            row["total_std"] = statistics.stdev(total_times) if len(total_times) > 1 else 0.0
        results.append(row)
    return results


def _fmt(val: float) -> str:
    """Format a timing value in milliseconds with 2 decimal places."""
    return f"{val * 1000:.2f}"


def print_results(results: list[dict[str, Any]], has_policy: bool = True) -> None:
    """Print benchmark results as an aligned table to stdout."""
    if has_policy:
        header = (
            f"{'N':>6}  {'parse (ms)':>18}  {'policy (ms)':>18}  "
            f"{'compile (ms)':>18}  {'argo (ms)':>18}  {'kueue (ms)':>18}"
        )
    else:
        header = (
            f"{'N':>6}  {'parse (ms)':>18}  "
            f"{'compile (ms)':>18}  {'argo (ms)':>18}  {'kueue (ms)':>18}"
        )
    print(header)
    print("-" * len(header))

    for row in results:
        parse_col = f"{_fmt(row['parse_mean'])} +/- {_fmt(row['parse_std'])}"
        compile_col = f"{_fmt(row['compile_mean'])} +/- {_fmt(row['compile_std'])}"
        argo_col = f"{_fmt(row['argo_mean'])} +/- {_fmt(row['argo_std'])}"
        kueue_col = f"{_fmt(row['kueue_mean'])} +/- {_fmt(row['kueue_std'])}"

        if has_policy:
            policy_col = f"{_fmt(row['policy_mean'])} +/- {_fmt(row['policy_std'])}"
            print(
                f"{row['n_events']:>6}  {parse_col:>18}  {policy_col:>18}  "
                f"{compile_col:>18}  {argo_col:>18}  {kueue_col:>18}"
            )
        else:
            print(
                f"{row['n_events']:>6}  {parse_col:>18}  "
                f"{compile_col:>18}  {argo_col:>18}  {kueue_col:>18}"
            )


def print_table_v(results: list[dict[str, Any]]) -> None:
    """Print the rows in the paper's Table V layout (ms, mean +/- std)."""

    def cell(row: dict[str, Any], phase: str) -> str:
        return f"{row[phase + '_mean'] * 1000:.1f} +/- {row[phase + '_std'] * 1000:.1f}"

    print("Table V layout: render = argo + kueue; total = parse + OPA + compile + render")
    print("| N events | Parse | OPA | Compile | Render | Total | parse share |")
    print("|---:|---:|---:|---:|---:|---:|---:|")
    for row in results:
        share = row["parse_mean"] / row["total_mean"] * 100
        cells = " | ".join(cell(row, p) for p in ("parse", "policy", "compile", "render", "total"))
        print(f"| {row['n_events']} | {cells} | {share:.1f}% |")


def parse_sizes(sizes_str: str) -> list[int]:
    """Parse a comma-separated string of plan sizes into a list of positive ints.

    Args:
        sizes_str: Comma-separated sizes, e.g. "10,50,100".

    Returns:
        List of positive integers.

    Raises:
        argparse.ArgumentTypeError: If any value is not a positive integer.
    """
    parts = [s.strip() for s in sizes_str.split(",") if s.strip()]
    if not parts:
        raise argparse.ArgumentTypeError("must contain at least one positive integer")
    result: list[int] = []
    for part in parts:
        try:
            val = int(part)
        except ValueError:
            raise argparse.ArgumentTypeError(
                f"Invalid size value: {part!r} (must be a positive integer)"
            )
        if val <= 0:
            raise argparse.ArgumentTypeError(
                f"Invalid size value: {val} (must be a positive integer)"
            )
        result.append(val)
    return result


def build_parser() -> argparse.ArgumentParser:
    """Build the CLI argument parser for the benchmark script."""
    parser = argparse.ArgumentParser(
        description="Scaling benchmark for the satellite mission compiler pipeline.",
    )
    parser.add_argument(
        "--sizes",
        type=parse_sizes,
        default=None,
        help=(
            "Comma-separated plan sizes to benchmark "
            f"(default: {','.join(str(s) for s in PLAN_SIZES)})"
        ),
    )
    parser.add_argument(
        "--iterations",
        type=int,
        default=ITERATIONS,
        help=f"Number of timing iterations per size (default: {ITERATIONS})",
    )
    parser.add_argument(
        "--warmup",
        type=int,
        default=WARMUP,
        help=f"Untimed iterations per size before the timed ones (default: {WARMUP})",
    )
    parser.add_argument(
        "--output",
        type=str,
        default=None,
        help="Path to write JSON results file (omit for stdout-only)",
    )
    parser.add_argument(
        "--skip-policy",
        action="store_true",
        default=False,
        help="Skip OPA policy evaluation phase",
    )
    return parser


def write_json_output(
    path: str,
    results: list[dict[str, Any]],
    sizes: list[int],
    iterations: int,
    policy_skipped: bool,
    warmup: int = 0,
) -> None:
    """Write benchmark results to a JSON file.

    Args:
        path: File path to write.
        results: List of per-size result dicts from run_benchmark().
        sizes: The plan sizes used.
        iterations: Number of iterations per size.
        warmup: Untimed iterations per size.
        policy_skipped: Whether policy evaluation was skipped.

    Raises:
        OSError: If the output path is not writable.
    """
    output = {
        "metadata": {
            "timestamp": datetime.now(timezone.utc).isoformat(),
            "sizes": sizes,
            "iterations": iterations,
            "warmup": warmup,
            "policy_skipped": policy_skipped,
            "timing_unit": "seconds",
        },
        "results": results,
    }
    out_path = Path(path)
    # Ensure parent directory exists or raise a clear error
    parent = out_path.parent
    if not parent.exists():
        raise OSError(f"Output directory does not exist: {parent}")
    out_path.write_text(json.dumps(output, indent=2) + "\n", encoding="utf-8")


def print_provenance() -> None:
    """What this measurement can be attributed to, printed by the measurement.

    A timing table is only comparable to another one if both say what they
    measured. The backing data for the paper's Table V records the host, the
    iteration count and the exact snippet, but not the commit -- so a reader
    re-running it today cannot tell a regression from a different codebase, and
    every phase in that table is a function the repository has changed since.

    The CPU model matters for the same reason and is read from the machine rather
    than typed in: the host these numbers came from has moved once already.

    The body used to live here, and again in the ablation script, and a third time
    in each shell harness. That is how the `_git` exit-status bug -- a git failure
    reading back as a clean tree -- was fixed in one copy and left in the others.
    """
    emit(
        Path(__file__),
        environment=(
            ("opa", "available" if opa_available() else "not on PATH"),
            *timing_environment(),
        ),
    )


def main(argv: list[str] | None = None) -> None:
    """Entry point for the benchmark script.

    Args:
        argv: Command-line arguments. Defaults to sys.argv[1:].
    """
    parser = build_parser()
    args = parser.parse_args(argv)

    sizes = args.sizes if args.sizes is not None else list(PLAN_SIZES)

    if args.iterations < 1:
        parser.error("--iterations must be at least 1")
    if args.warmup < 0:
        parser.error("--warmup must not be negative")

    has_opa = opa_available()
    skip_policy = args.skip_policy or not has_opa

    if not has_opa and not args.skip_policy:
        print("WARNING: OPA CLI not found; skipping policy evaluation phase.")
        print()

    if args.skip_policy and not has_opa:
        print("NOTE: --skip-policy set and OPA CLI not found; policy phase skipped.")
        print()

    print_provenance()
    print(f"Scaling benchmark: sizes={sizes}, iterations={args.iterations}, warmup={args.warmup}")
    print()

    results = run_benchmark(
        sizes=sizes, iterations=args.iterations, skip_policy=skip_policy, warmup=args.warmup
    )
    print(f"load average after timing: {load_average()}")
    print()
    has_policy = not skip_policy
    print_results(results, has_policy=has_policy)
    if has_policy:
        print()
        print_table_v(results)

    if args.output is not None:
        if not args.output.strip():
            parser.error("--output path must not be empty")
        try:
            write_json_output(
                path=args.output,
                results=results,
                sizes=sizes,
                iterations=args.iterations,
                policy_skipped=skip_policy,
                warmup=args.warmup,
            )
            print(f"\nResults written to {args.output}")
        except OSError as exc:
            print(f"\nERROR: Could not write output file: {exc}", file=sys.stderr)
            sys.exit(1)


if __name__ == "__main__":
    main()
