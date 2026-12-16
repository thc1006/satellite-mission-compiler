"""timing_environment: the CPUs a benchmark may run on, as the transcript records them."""

from __future__ import annotations

import json
import os
import subprocess

import pytest

from orbital_mission_compiler import provenance


def test_each_allowed_cpu_gets_its_governor_and_frequency(tmp_path, monkeypatch):
    monkeypatch.setattr(os, "sched_getaffinity", lambda pid: {2, 3, 4, 7})
    monkeypatch.setattr(provenance, "dra_cpu_claims", lambda: "0 allocated")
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
    assert rows["dra.cpu claims"] == "0 allocated (before timing)"


def test_an_unreadable_affinity_is_reported_not_guessed(monkeypatch):
    def refuse(pid):
        raise OSError("no")

    monkeypatch.setattr(os, "sched_getaffinity", refuse)
    monkeypatch.setattr(provenance, "dra_cpu_claims", lambda: "0 allocated")
    rows = dict(provenance.timing_environment())
    assert rows["cpu affinity"] == "unknown" and rows["dra.cpu claims"] == "0 allocated (before timing)"


@pytest.mark.parametrize("cpus,expected", [([0], "0"), ([0, 1, 2], "0-2"), ([1, 3, 4], "1,3-4")])
def test_cpu_list_is_in_the_form_taskset_takes(cpus, expected):
    assert provenance._cpu_list(cpus) == expected


def _kubectl_answers(monkeypatch, returncode, stdout):
    def run(argv, **kwargs):
        assert argv[:2] == ["kubectl", "--request-timeout=10s"] and "get" in argv
        return subprocess.CompletedProcess(argv, returncode, stdout, "")

    monkeypatch.setattr(provenance.subprocess, "run", run)


def test_claims_lists_each_allocated_cpu_claim_and_skips_other_drivers(monkeypatch):
    def claim(name, driver, device):
        return {
            "metadata": {"namespace": "ns", "name": name},
            "status": {
                "allocation": {"devices": {"results": [
                    {"driver": driver, "device": device, "consumedCapacity": {"dra.cpu/cpu": "1"}},
                ]}},
                "devices": [{"device": device, "data": {"cpus": "4"}}],
            },
        }

    items = [claim("a", "dra.cpu", "cpudevnuma000"), claim("b", "gpu.nvidia.com", "gpu-0"),
             claim("c", "cpu.kubernetes.io", "cpudevnuma000"), {"metadata": {"name": "pending"}}]
    _kubectl_answers(monkeypatch, 0, json.dumps({"items": items}))
    line = provenance.dra_cpu_claims()
    assert line.startswith("2 allocated; ns/a dra.cpu cpudevnuma000 consumed {'dra.cpu/cpu': '1'}")
    assert "ns/c cpu.kubernetes.io" in line and "gpu-0" not in line and "{'cpus': '4'}" in line


def test_claims_say_not_read_without_a_cluster(monkeypatch):
    _kubectl_answers(monkeypatch, 1, "")
    assert provenance.dra_cpu_claims().startswith("not read")

    def missing(argv, **kwargs):
        raise FileNotFoundError("kubectl")

    monkeypatch.setattr(provenance.subprocess, "run", missing)
    assert provenance.dra_cpu_claims().startswith("not read")
