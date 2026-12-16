"""timing_environment: the CPUs a benchmark may run on, as the transcript records them."""

from __future__ import annotations

import os

import pytest

from orbital_mission_compiler import provenance


def test_each_allowed_cpu_gets_its_governor_and_frequency(tmp_path, monkeypatch):
    monkeypatch.setattr(os, "sched_getaffinity", lambda pid: {2, 3, 4, 7})
    for cpu, governor, khz in ((2, "performance", "4800000"), (3, "powersave", "800000")):
        d = tmp_path / f"cpu{cpu}" / "cpufreq"
        d.mkdir(parents=True)
        (d / "scaling_governor").write_text(governor + "\n")
        (d / "scaling_cur_freq").write_text(khz + "\n")

    rows = dict(provenance.timing_environment(tmp_path))

    assert rows["cpu affinity"] == "2-4,7"
    assert rows["cpu2 cpufreq"] == "governor performance, current 4800000 kHz"
    assert rows["cpu3 cpufreq"] == "governor powersave, current 800000 kHz"
    assert rows["cpu7 cpufreq"] == "governor unreadable, current unreadable"
    assert rows["load average"].endswith("(before timing)")


def test_an_unreadable_affinity_is_reported_not_guessed(monkeypatch):
    def refuse(pid):
        raise OSError("no")

    monkeypatch.setattr(os, "sched_getaffinity", refuse)
    assert dict(provenance.timing_environment())["cpu affinity"] == "unknown"


@pytest.mark.parametrize("cpus,expected", [([0], "0"), ([0, 1, 2], "0-2"), ([1, 3, 4], "1,3-4")])
def test_cpu_list_is_in_the_form_taskset_takes(cpus, expected):
    assert provenance._cpu_list(cpus) == expected
