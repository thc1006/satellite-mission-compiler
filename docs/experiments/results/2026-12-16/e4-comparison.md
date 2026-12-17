# E4 at 98db60c against 878723f and Table V

[`round-3.txt`](../pass-conditions/round-3.txt) has E4 compared with the runs at 878723f and with the paper's tables, every difference listed. These tables do that. Each value is copied as printed from these files:

- 98db60c, round 3: [`scaling.txt`](scaling.txt), [`policy-engines.txt`](policy-engines.txt), [`ablation.txt`](ablation.txt) in this directory.
- 878723f: the same three paths at commit d2cd023 of this branch (`git show d2cd023:docs/experiments/results/2026-12-16/scaling.txt`). Round 3 replaced them because no pass condition was written before they ran.
- Table V: the table under "Result" in [`../../2026-07-07-perf-scaling.md`](../../2026-07-07-perf-scaling.md), measured on 2026-07-07 on an Intel Core i5-7400 at a commit that file does not record.

Both December runs used the same host, an Intel Core Ultra 7 265 with the run pinned to CPUs 2 to 7 (for 878723f, per `2026-12-16/host.txt` at d2cd023). The 878723f harnesses had no warm-up; the 98db60c runs used 3 warm-up iterations for scaling and 3 warm-up calls for policy-engines; their scaling and policy-engine harnesses differ in sha256, the ablation harness does not. Both scaling transcripts print `opa : available` instead of the opa build.

A difference is (later - earlier) / earlier, computed from the printed values. Values printed with one or two digits after the point, such as compile at 10 events, move by 10% or more from rounding alone.

## Scaling, 878723f against 98db60c

| N | Phase | 878723f (ms) | 98db60c (ms) | Difference |
|---:|---|---:|---:|---:|
| 10 | parse | 3.94 +/- 0.09 | 3.91 +/- 0.12 | -0.8% |
| 10 | policy | 7.24 +/- 0.56 | 7.09 +/- 0.37 | -2.1% |
| 10 | compile | 0.11 +/- 0.02 | 0.10 +/- 0.01 | -9.1% |
| 10 | argo | 0.13 +/- 0.01 | 0.13 +/- 0.01 | +0.0% |
| 10 | kueue | 0.10 +/- 0.00 | 0.10 +/- 0.01 | +0.0% |
| 50 | parse | 19.31 +/- 1.18 | 19.09 +/- 1.16 | -1.1% |
| 50 | policy | 9.17 +/- 0.31 | 9.46 +/- 0.65 | +3.2% |
| 50 | compile | 0.37 +/- 0.02 | 0.37 +/- 0.03 | +0.0% |
| 50 | argo | 0.51 +/- 0.01 | 0.51 +/- 0.01 | +0.0% |
| 50 | kueue | 0.39 +/- 0.01 | 0.40 +/- 0.01 | +2.6% |
| 100 | parse | 38.41 +/- 1.58 | 38.08 +/- 1.51 | -0.9% |
| 100 | policy | 11.95 +/- 0.50 | 11.63 +/- 0.27 | -2.7% |
| 100 | compile | 0.72 +/- 0.04 | 0.71 +/- 0.02 | -1.4% |
| 100 | argo | 1.00 +/- 0.01 | 0.99 +/- 0.02 | -1.0% |
| 100 | kueue | 0.76 +/- 0.01 | 0.76 +/- 0.01 | +0.0% |
| 500 | parse | 200.43 +/- 2.67 | 199.52 +/- 2.24 | -0.5% |
| 500 | policy | 29.25 +/- 0.78 | 29.34 +/- 0.64 | +0.3% |
| 500 | compile | 3.93 +/- 0.40 | 4.02 +/- 0.37 | +2.3% |
| 500 | argo | 4.95 +/- 0.24 | 4.84 +/- 0.15 | -2.2% |
| 500 | kueue | 3.69 +/- 0.03 | 3.69 +/- 0.04 | +0.0% |
| 1000 | parse | 420.47 +/- 5.15 | 420.01 +/- 7.76 | -0.1% |
| 1000 | policy | 50.72 +/- 0.76 | 50.42 +/- 0.71 | -0.6% |
| 1000 | compile | 10.41 +/- 5.62 | 9.17 +/- 4.26 | -11.9% |
| 1000 | argo | 9.80 +/- 0.23 | 9.70 +/- 0.18 | -1.0% |
| 1000 | kueue | 7.41 +/- 0.06 | 7.39 +/- 0.12 | -0.3% |

Every difference is within 3.2% except compile at 10 events (-9.1%, 0.11 against 0.10 ms) and at 1000 events (-11.9%), where both runs have a standard deviation above 40% of the mean.

## Scaling in the Table V layout, against Table V

Render is argo + kueue and Total is parse + OPA + compile + render, as `scripts/benchmark_scaling.py` prints them. Table V gives some values without a decimal (127 ± 7). The last column compares 98db60c with Table V; for parse share it is the difference in percentage points.

| N | Column | Table V (i5-7400) | 878723f | 98db60c | 98db60c against Table V |
|---:|---|---:|---:|---:|---:|
| 10 | Parse | 14.1 ± 3.9 | 3.9 +/- 0.1 | 3.9 +/- 0.1 | -72.3% |
| 10 | OPA | 18.8 ± 3.2 | 7.2 +/- 0.6 | 7.1 +/- 0.4 | -62.2% |
| 10 | Compile | 0.2 ± 0.0 | 0.1 +/- 0.0 | 0.1 +/- 0.0 | -50.0% |
| 10 | Render | 0.5 ± 0.3 | 0.2 +/- 0.0 | 0.2 +/- 0.0 | -60.0% |
| 10 | Total | 33.7 ± 6.4 | 11.5 +/- 0.6 | 11.3 +/- 0.4 | -66.5% |
| 10 | parse share | 41.8% | 34.2% | 34.6% | -7.2 points |
| 50 | Parse | 64.6 ± 10.8 | 19.3 +/- 1.2 | 19.1 +/- 1.2 | -70.4% |
| 50 | OPA | 21.5 ± 3.9 | 9.2 +/- 0.3 | 9.5 +/- 0.7 | -55.8% |
| 50 | Compile | 0.9 ± 0.1 | 0.4 +/- 0.0 | 0.4 +/- 0.0 | -55.6% |
| 50 | Render | 2.4 ± 1.3 | 0.9 +/- 0.0 | 0.9 +/- 0.0 | -62.5% |
| 50 | Total | 89.4 ± 13.7 | 29.8 +/- 1.3 | 29.8 +/- 1.3 | -66.7% |
| 50 | parse share | 72.3% | 64.9% | 64.0% | -8.3 points |
| 100 | Parse | 127 ± 7 | 38.4 +/- 1.6 | 38.1 +/- 1.5 | -70.0% |
| 100 | OPA | 27.7 ± 4.0 | 11.9 +/- 0.5 | 11.6 +/- 0.3 | -58.1% |
| 100 | Compile | 1.8 ± 0.4 | 0.7 +/- 0.0 | 0.7 +/- 0.0 | -61.1% |
| 100 | Render | 5.2 ± 2.0 | 1.8 +/- 0.0 | 1.7 +/- 0.0 | -67.3% |
| 100 | Total | 162 ± 8 | 52.8 +/- 1.6 | 52.2 +/- 1.5 | -67.8% |
| 100 | parse share | 78.4% | 72.7% | 73.0% | -5.4 points |
| 500 | Parse | 641 ± 16 | 200.4 +/- 2.7 | 199.5 +/- 2.2 | -68.9% |
| 500 | OPA | 68.4 ± 6.1 | 29.3 +/- 0.8 | 29.3 +/- 0.6 | -57.2% |
| 500 | Compile | 11.2 ± 6.5 | 3.9 +/- 0.4 | 4.0 +/- 0.4 | -64.3% |
| 500 | Render | 28.4 ± 7.7 | 8.6 +/- 0.2 | 8.5 +/- 0.2 | -70.1% |
| 500 | Total | 749 ± 19 | 242.2 +/- 2.8 | 241.4 +/- 2.5 | -67.8% |
| 500 | parse share | 85.6% | 82.7% | 82.6% | -3.0 points |
| 1000 | Parse | 1323 ± 36 | 420.5 +/- 5.2 | 420.0 +/- 7.8 | -68.3% |
| 1000 | OPA | 115 ± 5 | 50.7 +/- 0.8 | 50.4 +/- 0.7 | -56.2% |
| 1000 | Compile | 20.9 ± 9.2 | 10.4 +/- 5.6 | 9.2 +/- 4.3 | -56.0% |
| 1000 | Render | 62.7 ± 14.5 | 17.2 +/- 0.2 | 17.1 +/- 0.3 | -72.7% |
| 1000 | Total | 1522 ± 44 | 498.8 +/- 9.1 | 496.7 +/- 8.0 | -67.4% |
| 1000 | parse share | 86.9% | 84.3% | 84.6% | -2.3 points |

Every phase takes 50% to 73% less time than in Table V, which ran on a different CPU. Parse's share of the total is 2.3 to 8.3 points lower.

## Policy engines, 878723f against 98db60c

| N | Column | 878723f | 98db60c | Difference |
|---:|---|---:|---:|---:|
| 10 | Baseline (ms) | 0.007 ± 0.002 | 0.007 ± 0.000 | +0.0% |
| 10 | OPA subprocess (ms) | 7.4 ± 0.5 | 7.3 ± 0.5 | -1.4% |
| 10 | OPA / baseline | 1130× | 1091× | -3.5% |
| 50 | Baseline (ms) | 0.031 ± 0.002 | 0.031 ± 0.001 | +0.0% |
| 50 | OPA subprocess (ms) | 9.1 ± 0.4 | 9.1 ± 0.6 | +0.0% |
| 50 | OPA / baseline | 290× | 298× | +2.8% |
| 100 | Baseline (ms) | 0.060 ± 0.002 | 0.061 ± 0.003 | +1.7% |
| 100 | OPA subprocess (ms) | 11.4 ± 0.4 | 11.4 ± 0.5 | +0.0% |
| 100 | OPA / baseline | 188× | 187× | -0.5% |
| 500 | Baseline (ms) | 0.318 ± 0.010 | 0.305 ± 0.005 | -4.1% |
| 500 | OPA subprocess (ms) | 29.5 ± 0.7 | 29.2 ± 0.6 | -1.0% |
| 500 | OPA / baseline | 93× | 96× | +3.2% |
| 1000 | Baseline (ms) | 0.629 ± 0.018 | 0.622 ± 0.012 | -1.1% |
| 1000 | OPA subprocess (ms) | 50.5 ± 0.7 | 50.9 ± 0.8 | +0.8% |
| 1000 | OPA / baseline | 80× | 82× | +2.5% |

Every difference is within 4.1%.

The repository holds no paper text with a policy-engine table. The nearest table is the one under "Results" in [`../../2026-07-07-opa-vs-baseline.md`](../../2026-07-07-opa-vs-baseline.md), which equals [`../policy-engines.txt`](../policy-engines.txt) (068f0c50, Intel Core i5-7400):

| N | Column | 2026-07-07-opa-vs-baseline.md | 98db60c | Difference |
|---:|---|---:|---:|---:|
| 10 | Baseline (ms) | 0.022 ± 0.003 | 0.007 ± 0.000 | -68.2% |
| 10 | OPA subprocess (ms) | 19.1 ± 0.9 | 7.3 ± 0.5 | -61.8% |
| 10 | OPA / baseline | 875× | 1091× | +24.7% |
| 50 | Baseline (ms) | 0.111 ± 0.013 | 0.031 ± 0.001 | -72.1% |
| 50 | OPA subprocess (ms) | 24.6 ± 0.9 | 9.1 ± 0.6 | -63.0% |
| 50 | OPA / baseline | 222× | 298× | +34.2% |
| 100 | Baseline (ms) | 0.221 ± 0.021 | 0.061 ± 0.003 | -72.4% |
| 100 | OPA subprocess (ms) | 31.3 ± 1.0 | 11.4 ± 0.5 | -63.6% |
| 100 | OPA / baseline | 142× | 187× | +31.7% |
| 500 | Baseline (ms) | 1.108 ± 0.051 | 0.305 ± 0.005 | -72.5% |
| 500 | OPA subprocess (ms) | 84.9 ± 2.8 | 29.2 ± 0.6 | -65.6% |
| 500 | OPA / baseline | 77× | 96× | +24.7% |
| 1000 | Baseline (ms) | 2.232 ± 0.142 | 0.622 ± 0.012 | -72.1% |
| 1000 | OPA subprocess (ms) | 153.3 ± 7.3 | 50.9 ± 0.8 | -66.8% |
| 1000 | OPA / baseline | 69× | 82× | +18.8% |

Both columns are 62% to 73% lower on this host, and the ratio is 19% to 34% higher.

## Ablation

The table in the 98db60c [`ablation.txt`](ablation.txt), from "Running ablation study" to the end, is identical to the 878723f run and to [`../ablation.txt`](../ablation.txt) (18199762): no row differs. The repository holds no paper table for the ablation to compare with.

The E4 entry in round-3.txt asks each E4 transcript to read `dra.cpu claims : 0 allocated (before timing)` and says a run that reads otherwise is not compared. The ablation transcript has no such line, because ablation times nothing and its harness does not print it. Comparing it here departs from the condition as written.
