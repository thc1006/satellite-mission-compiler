"""benchmark_policy_engines.py: warm-up calls run and stay out of the timing."""

from __future__ import annotations

import importlib.util
from pathlib import Path

import pytest

_SCRIPT = Path(__file__).resolve().parent.parent / "scripts" / "benchmark_policy_engines.py"
_spec = importlib.util.spec_from_file_location("benchmark_policy_engines", _SCRIPT)
assert _spec is not None and _spec.loader is not None
_mod = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(_mod)


def test_warmup_calls_run_and_are_not_timed(monkeypatch):
    clock = [0.0]
    calls = [0]

    def fn():
        calls[0] += 1
        clock[0] += 100.0 if calls[0] <= 3 else 1.0

    monkeypatch.setattr(_mod.time, "perf_counter", lambda: clock[0])
    mean, sd = _mod._time(fn, iterations=2, warmup=3)

    assert calls[0] == 5
    assert (mean, sd) == (1000.0, 0.0)


def test_measure_passes_the_warmup_to_both_engines(monkeypatch):
    seen = []
    monkeypatch.setattr(_mod, "_time", lambda fn, it, warmup=0: seen.append((it, warmup)) or (1, 0))
    _mod.measure([1], 4, 3)
    assert seen == [(4, 3), (4, 3)]


def test_negative_warmup_is_refused(capsys):
    with pytest.raises(SystemExit):
        _mod.main(["--sizes", "1", "--warmup", "-1"])
    assert "--warmup not negative" in capsys.readouterr().err
