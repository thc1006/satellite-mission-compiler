# E4 at 14cccd9 against round 3 and Table V

The E4 entry in [`round-4.txt`](../pass-conditions/round-4.txt) asks for the spread of each mean across the three runs, and for every difference from round 3 and from the Table V backing data. These tables give both. The values come from these files, parsed by a script that is not in the repository:

- Round 4, 14cccd9: [`scaling.txt`](scaling.txt), [`scaling-2.txt`](scaling-2.txt) and [`scaling-3.txt`](scaling-3.txt) (runs 01 to 03), [`policy-engines.txt`](policy-engines.txt), [`policy-engines-2.txt`](policy-engines-2.txt) and [`policy-engines-3.txt`](policy-engines-3.txt) (runs 04 to 06), and [`ablation.txt`](ablation.txt) (run 07), in this directory.
- Round 3, 98db60c: [`../2026-12-16/scaling.txt`](../2026-12-16/scaling.txt), [`policy-engines.txt`](../2026-12-16/policy-engines.txt) and [`ablation.txt`](../2026-12-16/ablation.txt).
- Table V: the table under "Result" in [`../../2026-07-07-perf-scaling.md`](../../2026-07-07-perf-scaling.md), measured on 2026-07-07 on an Intel Core i5-7400.
- For the policy engines: the table under "Results" in [`../../2026-07-07-opa-vs-baseline.md`](../../2026-07-07-opa-vs-baseline.md), also on the i5-7400. The repository holds no paper table for the policy engines or the ablation.

The OPA version changed between rounds 3 and 4. Every round-4 E4 transcript records opa 1.23.3. Round 3's policy-engines and ablation transcripts record opa 1.15.1; its scaling transcript prints only `opa : available`. OPA runs in the scaling benchmark's policy phase and in the OPA column of the policy-engine benchmark, so those columns compare two OPA builds.

Other differences between the rounds:

- Before timing, the load average was 5.51 to 6.76 in round 4 and 0.43 to 0.76 in round 3. round-4.txt confines the other heavy work on the host during E4, a test run for the #113 review, to CPUs 8 to 19; E4 ran on CPUs 2 to 7.
- Kubernetes went from v1.38.0-rc.1 to v1.38.0. E4 reads only the count of allocated dra.cpu claims from the cluster.
- The three E4 harnesses have a different sha256 in each round. Between 98db60c and 14cccd9 they change only in how they find the opa build: the lookup moved into `provenance.py`, and the scaling benchmark now prints it. The code under `src/` differs only in `provenance.py`, which the timed code does not call, and `uv.lock` moves httpcore2, httpx2, platformdirs and uvicorn up by one patch or minor version. In both rounds the timed runs used 30 iterations after 3 warm-up ones, under `taskset -c 2-7`, on the same Intel Core Ultra 7 265.

The spread is the largest of the three printed means minus the smallest, and spread / mean divides it by the mean of the three. A difference is (round 4 - earlier) / earlier, where round 4 is the mean of the three printed means. The last column of the comparison tables gives each run's own difference. The mean of three is shown with as many decimals as the printed values, and differences are computed before that rounding. Values printed with one or two decimals, such as compile at 10 events, move by 10% or more from rounding alone.

## Scaling, the three round-4 runs

| N | Phase | Run 01 (ms) | Run 02 (ms) | Run 03 (ms) | Spread of the means | Spread / mean |
|---:|---|---:|---:|---:|---:|---:|
| 10 | parse | 4.17 +/- 0.12 | 3.89 +/- 0.08 | 3.93 +/- 0.13 | 0.28 | 7.0% |
| 10 | policy | 8.29 +/- 0.55 | 7.78 +/- 0.37 | 8.21 +/- 0.52 | 0.51 | 6.3% |
| 10 | compile | 0.13 +/- 0.01 | 0.11 +/- 0.01 | 0.12 +/- 0.01 | 0.02 | 16.7% |
| 10 | argo | 0.13 +/- 0.00 | 0.13 +/- 0.00 | 0.13 +/- 0.00 | 0.00 | 0.0% |
| 10 | kueue | 0.10 +/- 0.00 | 0.09 +/- 0.00 | 0.09 +/- 0.00 | 0.01 | 10.7% |
| 50 | parse | 20.27 +/- 1.25 | 19.00 +/- 1.14 | 19.16 +/- 1.20 | 1.27 | 6.5% |
| 50 | policy | 10.14 +/- 0.58 | 9.83 +/- 0.49 | 10.07 +/- 0.40 | 0.31 | 3.1% |
| 50 | compile | 0.45 +/- 0.02 | 0.40 +/- 0.02 | 0.43 +/- 0.02 | 0.05 | 11.7% |
| 50 | argo | 0.52 +/- 0.01 | 0.51 +/- 0.01 | 0.51 +/- 0.01 | 0.01 | 1.9% |
| 50 | kueue | 0.39 +/- 0.01 | 0.39 +/- 0.01 | 0.39 +/- 0.01 | 0.00 | 0.0% |
| 100 | parse | 41.21 +/- 2.08 | 38.48 +/- 1.90 | 38.97 +/- 1.98 | 2.73 | 6.9% |
| 100 | policy | 12.33 +/- 0.66 | 11.77 +/- 0.47 | 12.02 +/- 0.58 | 0.56 | 4.7% |
| 100 | compile | 0.86 +/- 0.02 | 0.77 +/- 0.02 | 0.83 +/- 0.02 | 0.09 | 11.0% |
| 100 | argo | 1.03 +/- 0.02 | 0.98 +/- 0.01 | 1.00 +/- 0.02 | 0.05 | 5.0% |
| 100 | kueue | 0.76 +/- 0.01 | 0.74 +/- 0.01 | 0.75 +/- 0.01 | 0.02 | 2.7% |
| 500 | parse | 220.36 +/- 4.87 | 207.84 +/- 5.57 | 213.37 +/- 6.93 | 12.52 | 5.9% |
| 500 | policy | 28.66 +/- 0.69 | 27.36 +/- 1.22 | 28.86 +/- 1.07 | 1.50 | 5.3% |
| 500 | compile | 4.21 +/- 0.27 | 4.02 +/- 0.23 | 4.13 +/- 0.24 | 0.19 | 4.6% |
| 500 | argo | 5.03 +/- 0.12 | 5.00 +/- 0.21 | 5.10 +/- 0.21 | 0.10 | 2.0% |
| 500 | kueue | 3.80 +/- 0.22 | 3.68 +/- 0.09 | 3.84 +/- 0.15 | 0.16 | 4.2% |
| 1000 | parse | 480.74 +/- 16.80 | 460.88 +/- 16.71 | 475.30 +/- 19.42 | 19.86 | 4.2% |
| 1000 | policy | 50.79 +/- 2.23 | 49.78 +/- 2.61 | 53.10 +/- 1.30 | 3.32 | 6.5% |
| 1000 | compile | 10.61 +/- 6.56 | 9.79 +/- 5.45 | 10.56 +/- 7.04 | 0.82 | 7.9% |
| 1000 | argo | 10.69 +/- 0.32 | 10.47 +/- 0.28 | 10.91 +/- 0.26 | 0.44 | 4.1% |
| 1000 | kueue | 8.35 +/- 0.29 | 8.16 +/- 0.23 | 8.63 +/- 0.24 | 0.47 | 5.6% |

Across the three runs the parse and policy means spread by 3.1% to 7.0% of their mean. Compile, argo and kueue, printed to 0.01 ms, spread by 0.0% to 16.7%.

## Scaling, round 4 against round 3

| N | Phase | Round 3 (ms) | Round 4, mean of three (ms) | Difference | Each run against round 3 |
|---:|---|---:|---:|---:|---:|
| 10 | parse | 3.91 +/- 0.12 | 4.00 | +2.2% | -0.5% to +6.6% |
| 10 | policy | 7.09 +/- 0.37 | 8.09 | +14.2% | +9.7% to +16.9% |
| 10 | compile | 0.10 +/- 0.01 | 0.12 | +20.0% | +10.0% to +30.0% |
| 10 | argo | 0.13 +/- 0.01 | 0.13 | +0.0% | +0.0% to +0.0% |
| 10 | kueue | 0.10 +/- 0.01 | 0.09 | -6.7% | -10.0% to +0.0% |
| 50 | parse | 19.09 +/- 1.16 | 19.48 | +2.0% | -0.5% to +6.2% |
| 50 | policy | 9.46 +/- 0.65 | 10.01 | +5.8% | +3.9% to +7.2% |
| 50 | compile | 0.37 +/- 0.03 | 0.43 | +15.3% | +8.1% to +21.6% |
| 50 | argo | 0.51 +/- 0.01 | 0.51 | +0.7% | +0.0% to +2.0% |
| 50 | kueue | 0.40 +/- 0.01 | 0.39 | -2.5% | -2.5% to -2.5% |
| 100 | parse | 38.08 +/- 1.51 | 39.55 | +3.9% | +1.1% to +8.2% |
| 100 | policy | 11.63 +/- 0.27 | 12.04 | +3.5% | +1.2% to +6.0% |
| 100 | compile | 0.71 +/- 0.02 | 0.82 | +15.5% | +8.5% to +21.1% |
| 100 | argo | 0.99 +/- 0.02 | 1.00 | +1.3% | -1.0% to +4.0% |
| 100 | kueue | 0.76 +/- 0.01 | 0.75 | -1.3% | -2.6% to +0.0% |
| 500 | parse | 199.52 +/- 2.24 | 213.86 | +7.2% | +4.2% to +10.4% |
| 500 | policy | 29.34 +/- 0.64 | 28.29 | -3.6% | -6.7% to -1.6% |
| 500 | compile | 4.02 +/- 0.37 | 4.12 | +2.5% | +0.0% to +4.7% |
| 500 | argo | 4.84 +/- 0.15 | 5.04 | +4.2% | +3.3% to +5.4% |
| 500 | kueue | 3.69 +/- 0.04 | 3.77 | +2.3% | -0.3% to +4.1% |
| 1000 | parse | 420.01 +/- 7.76 | 472.31 | +12.5% | +9.7% to +14.5% |
| 1000 | policy | 50.42 +/- 0.71 | 51.22 | +1.6% | -1.3% to +5.3% |
| 1000 | compile | 9.17 +/- 4.26 | 10.32 | +12.5% | +6.8% to +15.7% |
| 1000 | argo | 9.70 +/- 0.18 | 10.69 | +10.2% | +7.9% to +12.5% |
| 1000 | kueue | 7.39 +/- 0.12 | 8.38 | +13.4% | +10.4% to +16.8% |

At N=10 the policy phase took 14.2% longer than in round 3, every run 9.7% to 16.9% longer. At N=50 it took 5.8% longer, and at N=100 to 1000 it is within 3.6% of round 3. At N=1000 parse, argo and kueue took 10.2% to 13.4% longer, every run at least 7.9% longer; OPA does not run in those phases. Two things changed that could explain these differences, the OPA build and the host load, and these runs do not separate them.

## Scaling in the Table V layout

Render is argo + kueue and Total is parse + OPA + compile + render, as `scripts/benchmark_scaling.py` prints them. For parse share the differences are in percentage points.

| N | Column | Table V (i5-7400) | Round 3 | Round 4, runs 01 / 02 / 03 | Round 4 mean | Against Table V | Against round 3 |
|---:|---|---:|---:|---:|---:|---:|---:|
| 10 | Parse | 14.1 ± 3.9 | 3.9 +/- 0.1 | 4.2 / 3.9 / 3.9 | 4.0 | -71.6% | +2.6% |
| 10 | OPA | 18.8 ± 3.2 | 7.1 +/- 0.4 | 8.3 / 7.8 / 8.2 | 8.1 | -56.9% | +14.1% |
| 10 | Compile | 0.2 ± 0.0 | 0.1 +/- 0.0 | 0.1 / 0.1 / 0.1 | 0.1 | -50.0% | +0.0% |
| 10 | Render | 0.5 ± 0.3 | 0.2 +/- 0.0 | 0.2 / 0.2 / 0.2 | 0.2 | -60.0% | +0.0% |
| 10 | Total | 33.7 ± 6.4 | 11.3 +/- 0.4 | 12.8 / 12.0 / 12.5 | 12.4 | -63.1% | +10.0% |
| 10 | parse share | 41.8% | 34.6% | 32.5% / 32.4% / 31.5% | 32.1% | -9.7 points | -2.5 points |
| 50 | Parse | 64.6 ± 10.8 | 19.1 +/- 1.2 | 20.3 / 19.0 / 19.2 | 19.5 | -69.8% | +2.1% |
| 50 | OPA | 21.5 ± 3.9 | 9.5 +/- 0.7 | 10.1 / 9.8 / 10.1 | 10.0 | -53.5% | +5.3% |
| 50 | Compile | 0.9 ± 0.1 | 0.4 +/- 0.0 | 0.4 / 0.4 / 0.4 | 0.4 | -55.6% | +0.0% |
| 50 | Render | 2.4 ± 1.3 | 0.9 +/- 0.0 | 0.9 / 0.9 / 0.9 | 0.9 | -62.5% | +0.0% |
| 50 | Total | 89.4 ± 13.7 | 29.8 +/- 1.3 | 31.8 / 30.1 / 30.6 | 30.8 | -65.5% | +3.5% |
| 50 | parse share | 72.3% | 64.0% | 63.8% / 63.1% / 62.7% | 63.2% | -9.1 points | -0.8 points |
| 100 | Parse | 127 ± 7 | 38.1 +/- 1.5 | 41.2 / 38.5 / 39.0 | 39.6 | -68.8% | +3.8% |
| 100 | OPA | 27.7 ± 4.0 | 11.6 +/- 0.3 | 12.3 / 11.8 / 12.0 | 12.0 | -56.6% | +3.7% |
| 100 | Compile | 1.8 ± 0.4 | 0.7 +/- 0.0 | 0.9 / 0.8 / 0.8 | 0.8 | -53.7% | +19.0% |
| 100 | Render | 5.2 ± 2.0 | 1.7 +/- 0.0 | 1.8 / 1.7 / 1.7 | 1.7 | -66.7% | +2.0% |
| 100 | Total | 162 ± 8 | 52.2 +/- 1.5 | 56.2 / 52.7 / 53.6 | 54.2 | -66.6% | +3.8% |
| 100 | parse share | 78.4% | 73.0% | 73.3% / 73.0% / 72.7% | 73.0% | -5.4 points | +0.0 points |
| 500 | Parse | 641 ± 16 | 199.5 +/- 2.2 | 220.4 / 207.8 / 213.4 | 213.9 | -66.6% | +7.2% |
| 500 | OPA | 68.4 ± 6.1 | 29.3 +/- 0.6 | 28.7 / 27.4 / 28.9 | 28.3 | -58.6% | -3.3% |
| 500 | Compile | 11.2 ± 6.5 | 4.0 +/- 0.4 | 4.2 / 4.0 / 4.1 | 4.1 | -63.4% | +2.5% |
| 500 | Render | 28.4 ± 7.7 | 8.5 +/- 0.2 | 8.8 / 8.7 / 8.9 | 8.8 | -69.0% | +3.5% |
| 500 | Total | 749 ± 19 | 241.4 +/- 2.5 | 262.1 / 247.9 / 255.3 | 255.1 | -65.9% | +5.7% |
| 500 | parse share | 85.6% | 82.6% | 84.1% / 83.8% / 83.6% | 83.8% | -1.8 points | +1.2 points |
| 1000 | Parse | 1323 ± 36 | 420.0 +/- 7.8 | 480.7 / 460.9 / 475.3 | 472.3 | -64.3% | +12.5% |
| 1000 | OPA | 115 ± 5 | 50.4 +/- 0.7 | 50.8 / 49.8 / 53.1 | 51.2 | -55.4% | +1.7% |
| 1000 | Compile | 20.9 ± 9.2 | 9.2 +/- 4.3 | 10.6 / 9.8 / 10.6 | 10.3 | -50.6% | +12.3% |
| 1000 | Render | 62.7 ± 14.5 | 17.1 +/- 0.3 | 19.0 / 18.6 / 19.5 | 19.0 | -69.6% | +11.3% |
| 1000 | Total | 1522 ± 44 | 496.7 +/- 8.0 | 561.2 / 539.1 / 558.5 | 552.9 | -63.7% | +11.3% |
| 1000 | parse share | 86.9% | 84.6% | 85.7% / 85.5% / 85.1% | 85.4% | -1.5 points | +0.8 points |

Against Table V every phase takes 50.0% to 71.6% less time, and parse's share of the total is 1.5 to 9.7 points lower. Against round 3 the parse share is within 2.5 points.

## Policy engines, the three round-4 runs

| N | Column | Run 04 | Run 05 | Run 06 | Spread of the means | Spread / mean |
|---:|---|---:|---:|---:|---:|---:|
| 10 | Baseline (ms) | 0.006 ± 0.001 | 0.006 ± 0.000 | 0.007 ± 0.000 | 0.001 | 15.8% |
| 10 | OPA subprocess (ms) | 8.5 ± 0.6 | 8.4 ± 0.5 | 8.3 ± 0.6 | 0.2 | 2.4% |
| 10 | OPA / baseline | 1361× | 1367× | 1264× | 103× | 7.7% |
| 50 | Baseline (ms) | 0.031 ± 0.001 | 0.031 ± 0.001 | 0.031 ± 0.001 | 0.000 | 0.0% |
| 50 | OPA subprocess (ms) | 10.5 ± 0.5 | 10.4 ± 0.5 | 10.0 ± 0.5 | 0.5 | 4.9% |
| 50 | OPA / baseline | 342× | 340× | 322× | 20× | 6.0% |
| 100 | Baseline (ms) | 0.060 ± 0.001 | 0.060 ± 0.001 | 0.062 ± 0.002 | 0.002 | 3.3% |
| 100 | OPA subprocess (ms) | 12.3 ± 0.6 | 12.1 ± 0.4 | 11.8 ± 0.4 | 0.5 | 4.1% |
| 100 | OPA / baseline | 205× | 201× | 192× | 13× | 6.5% |
| 500 | Baseline (ms) | 0.310 ± 0.006 | 0.312 ± 0.008 | 0.309 ± 0.006 | 0.003 | 1.0% |
| 500 | OPA subprocess (ms) | 29.2 ± 1.0 | 29.5 ± 0.8 | 28.8 ± 0.6 | 0.7 | 2.4% |
| 500 | OPA / baseline | 94× | 95× | 93× | 2× | 2.1% |
| 1000 | Baseline (ms) | 0.621 ± 0.014 | 0.631 ± 0.014 | 0.638 ± 0.019 | 0.017 | 2.7% |
| 1000 | OPA subprocess (ms) | 53.0 ± 0.8 | 52.3 ± 1.1 | 51.7 ± 0.9 | 1.3 | 2.5% |
| 1000 | OPA / baseline | 85× | 83× | 81× | 4× | 4.8% |

The OPA column spreads by 2.4% to 4.9% across the three runs and the ratio by 2.1% to 7.7%. The baseline at N=10, printed as 0.006 or 0.007 ms, spreads by 15.8% from rounding.

## Policy engines, round 4 against round 3

| N | Column | Round 3 | Round 4, mean of three | Difference | Each run against it |
|---:|---|---:|---:|---:|---:|
| 10 | Baseline (ms) | 0.007 ± 0.000 | 0.006 | -9.5% | -14.3% to +0.0% |
| 10 | OPA subprocess (ms) | 7.3 ± 0.5 | 8.4 | +15.1% | +13.7% to +16.4% |
| 10 | OPA / baseline | 1091× | 1331× | +22.0% | +15.9% to +25.3% |
| 50 | Baseline (ms) | 0.031 ± 0.001 | 0.031 | +0.0% | +0.0% to +0.0% |
| 50 | OPA subprocess (ms) | 9.1 ± 0.6 | 10.3 | +13.2% | +9.9% to +15.4% |
| 50 | OPA / baseline | 298× | 335× | +12.3% | +8.1% to +14.8% |
| 100 | Baseline (ms) | 0.061 ± 0.003 | 0.061 | -0.5% | -1.6% to +1.6% |
| 100 | OPA subprocess (ms) | 11.4 ± 0.5 | 12.1 | +5.8% | +3.5% to +7.9% |
| 100 | OPA / baseline | 187× | 199× | +6.6% | +2.7% to +9.6% |
| 500 | Baseline (ms) | 0.305 ± 0.005 | 0.310 | +1.7% | +1.3% to +2.3% |
| 500 | OPA subprocess (ms) | 29.2 ± 0.6 | 29.2 | -0.1% | -1.4% to +1.0% |
| 500 | OPA / baseline | 96× | 94× | -2.1% | -3.1% to -1.0% |
| 1000 | Baseline (ms) | 0.622 ± 0.012 | 0.630 | +1.3% | -0.2% to +2.6% |
| 1000 | OPA subprocess (ms) | 50.9 ± 0.8 | 52.3 | +2.8% | +1.6% to +4.1% |
| 1000 | OPA / baseline | 82× | 83× | +1.2% | -1.2% to +3.7% |

The OPA column is 15.1% slower than in round 3 at N=10 and 13.2% slower at N=50, and within 5.8% at N=100 to 1000. The baseline is within 9.5%, so the ratio is 22.0% higher at N=10 and within 12.3% from N=50 up. This is the same pattern as the policy phase in the scaling runs. As there, the OPA build and the load both changed.

## Policy engines, round 4 against 2026-07-07-opa-vs-baseline.md

| N | Column | 2026-07-07-opa-vs-baseline.md | Round 4, mean of three | Difference | Each run against it |
|---:|---|---:|---:|---:|---:|
| 10 | Baseline (ms) | 0.022 ± 0.003 | 0.006 | -71.2% | -72.7% to -68.2% |
| 10 | OPA subprocess (ms) | 19.1 ± 0.9 | 8.4 | -56.0% | -56.5% to -55.5% |
| 10 | OPA / baseline | 875× | 1331× | +52.1% | +44.5% to +56.2% |
| 50 | Baseline (ms) | 0.111 ± 0.013 | 0.031 | -72.1% | -72.1% to -72.1% |
| 50 | OPA subprocess (ms) | 24.6 ± 0.9 | 10.3 | -58.1% | -59.3% to -57.3% |
| 50 | OPA / baseline | 222× | 335× | +50.8% | +45.0% to +54.1% |
| 100 | Baseline (ms) | 0.221 ± 0.021 | 0.061 | -72.5% | -72.9% to -71.9% |
| 100 | OPA subprocess (ms) | 31.3 ± 1.0 | 12.1 | -61.4% | -62.3% to -60.7% |
| 100 | OPA / baseline | 142× | 199× | +40.4% | +35.2% to +44.4% |
| 500 | Baseline (ms) | 1.108 ± 0.051 | 0.310 | -72.0% | -72.1% to -71.8% |
| 500 | OPA subprocess (ms) | 84.9 ± 2.8 | 29.2 | -65.6% | -66.1% to -65.3% |
| 500 | OPA / baseline | 77× | 94× | +22.1% | +20.8% to +23.4% |
| 1000 | Baseline (ms) | 2.232 ± 0.142 | 0.630 | -71.8% | -72.2% to -71.4% |
| 1000 | OPA subprocess (ms) | 153.3 ± 7.3 | 52.3 | -65.9% | -66.3% to -65.4% |
| 1000 | OPA / baseline | 69× | 83× | +20.3% | +17.4% to +23.2% |

Both columns are 56.0% to 72.5% lower on this host, and the ratio is 20.3% to 52.1% higher.

## Ablation

The table in the round-4 [`ablation.txt`](ablation.txt), from its header row to the end, is identical to the one in round 3's [`ablation.txt`](../2026-12-16/ablation.txt). Detection is 58%, 83% and 100% for schema, policy and both, with 0% false positives. Round 3 found it identical to the 878723f run and to [`../ablation.txt`](../ablation.txt) (18199762). Both rounds' ablation runs used the policy pack with the same sha256, 9ce5b65a, under opa 1.15.1 in round 3 and 1.23.3 in round 4.
