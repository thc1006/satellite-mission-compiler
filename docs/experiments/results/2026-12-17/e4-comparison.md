# E4 of round 4 against round 3 and Table V

The E4 entry in [`round-4.txt`](../pass-conditions/round-4.txt) asks for the spread of each mean across the three runs, and for every difference from round 3 and from the Table V backing data. Round 4 has two sets of E4 runs, both at 14cccd9 with the same arguments and opa 1.23.3. Every timed transcript reads no dra.cpu claim allocated before timing; the ablation transcripts print no claims line and no load average.

- Runs 01 to 07, under load: [`scaling.txt`](scaling.txt), [`scaling-2.txt`](scaling-2.txt), [`scaling-3.txt`](scaling-3.txt), [`policy-engines.txt`](policy-engines.txt), [`policy-engines-2.txt`](policy-engines-2.txt), [`policy-engines-3.txt`](policy-engines-3.txt) and [`ablation.txt`](ablation.txt). The six timed runs read a load average of 5.51 to 6.76 before timing, from a test run for the #113 review on CPUs 8 to 19.
- Quiet reruns Q01 to Q07, under amendment 3: [`scaling-4.txt`](scaling-4.txt), [`scaling-5.txt`](scaling-5.txt), [`scaling-6.txt`](scaling-6.txt), [`policy-engines-4.txt`](policy-engines-4.txt), [`policy-engines-5.txt`](policy-engines-5.txt), [`policy-engines-6.txt`](policy-engines-6.txt) and [`ablation-2.txt`](ablation-2.txt). The six timed reruns read a load average of 0.46 to 1.06 before timing, under the 1.5 the amendment sets. These are the E4 result of round 4.

They are compared with these files, parsed by a script that is not in the repository:

- Round 3, 98db60c: [`../2026-12-16/scaling.txt`](../2026-12-16/scaling.txt), [`policy-engines.txt`](../2026-12-16/policy-engines.txt) and [`ablation.txt`](../2026-12-16/ablation.txt), with a load average of 0.43 to 0.76 before timing.
- Table V: the table under "Result" in [`../../2026-07-07-perf-scaling.md`](../../2026-07-07-perf-scaling.md), measured on 2026-07-07 on an Intel Core i5-7400.
- For the policy engines: the table under "Results" in [`../../2026-07-07-opa-vs-baseline.md`](../../2026-07-07-opa-vs-baseline.md), also on the i5-7400. The repository holds no paper table for the policy engines or the ablation.

The OPA version changed between rounds 3 and 4. Every round-4 E4 transcript records opa 1.23.3. Round 3's policy-engines and ablation transcripts record opa 1.15.1; its scaling transcript prints only `opa : available`. OPA runs in the scaling benchmark's policy phase and in the OPA column of the policy-engine benchmark.

## What the numbers show

On the quiet host parse is within 0.6% of round 3 at every size, and each quiet run is within 1.9%. Under load parse took 7.2% longer at N=500 and 12.5% longer at N=1000. The loaded and quiet runs share the commit, the arguments and the opa build, so that slowdown came with the load.

With opa 1.23.3 on the quiet host, the OPA path takes about as long as with opa 1.15.1 in round 3 at N=10, and about 10% to 13% less at N=500 and 1000. Each value is the quiet mean against round 3:

| N | OPA subprocess column, policy engines | Policy phase, scaling |
|---:|---:|---:|
| 10 | +0.5% | -3.6% |
| 50 | -1.1% | -7.3% |
| 100 | -6.7% | -9.2% |
| 500 | -9.9% | -13.1% |
| 1000 | -9.8% | -12.0% |

The Rego pack has the same sha256 in both rounds, and the timed code did not change. Under load the OPA path was instead 15.1% (OPA column) and 14.2% (policy phase) slower than round 3 at N=10.

In the quiet runs the readings round-4.txt fixed in advance hold, as they did under load. In every scaling run parse is the largest phase from N=50 up, and its share of the total rises with N. Across the three quiet runs the share is 35.0% to 35.6% at N=10 and 85.6% to 85.8% at N=1000. The OPA phase rises with N. In every policy-engines run the OPA/baseline ratio falls as N rises. Across the three quiet runs it is 1041× to 1188× at N=10 and 72× to 75× at N=1000. Both ablation tables equal round 3's.

## Other differences between the rounds

- Kubernetes went from v1.38.0-rc.1 to v1.38.0. E4 reads only the count of allocated dra.cpu claims from the cluster.
- The three E4 harnesses have a different sha256 in each round. Between 98db60c and 14cccd9 they change only in how they find the opa build: the lookup moved into `provenance.py`, and the scaling benchmark now prints it. The code under `src/` differs only in `provenance.py`, which the timed code does not call, and `uv.lock` moves httpcore2, httpx2, platformdirs and uvicorn up by one patch or minor version.
- In both rounds the timed runs used 30 iterations after 3 warm-up ones, under `taskset -c 2-7`, on the same Intel Core Ultra 7 265.

## How the tables are computed

The spread is the largest of the three printed means minus the smallest, and spread / mean divides it by the mean of the three. A difference is (round 4 - earlier) / earlier, where round 4 is the mean of the three printed means of one set. The last column of the comparison tables gives each quiet run's own difference. The mean of three is shown with as many decimals as the printed values, and differences are computed before that rounding. Values printed with one or two decimals, such as compile at 10 events, move by 10% or more from rounding alone.

## Scaling, quiet reruns Q01 to Q03

| N | Phase | Q01 (ms) | Q02 (ms) | Q03 (ms) | Spread of the means | Spread / mean |
|---:|---|---:|---:|---:|---:|---:|
| 10 | parse | 3.90 +/- 0.13 | 3.85 +/- 0.11 | 3.91 +/- 0.13 | 0.06 | 1.5% |
| 10 | policy | 6.90 +/- 0.57 | 6.65 +/- 0.41 | 6.96 +/- 0.52 | 0.31 | 4.5% |
| 10 | compile | 0.11 +/- 0.01 | 0.10 +/- 0.00 | 0.11 +/- 0.01 | 0.01 | 9.4% |
| 10 | argo | 0.12 +/- 0.00 | 0.12 +/- 0.01 | 0.12 +/- 0.01 | 0.00 | 0.0% |
| 10 | kueue | 0.09 +/- 0.00 | 0.09 +/- 0.00 | 0.09 +/- 0.00 | 0.00 | 0.0% |
| 50 | parse | 19.19 +/- 1.08 | 18.72 +/- 1.12 | 18.99 +/- 1.08 | 0.47 | 2.5% |
| 50 | policy | 8.93 +/- 0.92 | 8.56 +/- 0.41 | 8.81 +/- 0.63 | 0.37 | 4.2% |
| 50 | compile | 0.38 +/- 0.03 | 0.37 +/- 0.02 | 0.37 +/- 0.02 | 0.01 | 2.7% |
| 50 | argo | 0.50 +/- 0.01 | 0.49 +/- 0.01 | 0.50 +/- 0.01 | 0.01 | 2.0% |
| 50 | kueue | 0.39 +/- 0.00 | 0.38 +/- 0.01 | 0.39 +/- 0.04 | 0.01 | 2.6% |
| 100 | parse | 38.59 +/- 1.64 | 37.76 +/- 1.56 | 38.31 +/- 1.58 | 0.83 | 2.2% |
| 100 | policy | 10.48 +/- 0.58 | 10.39 +/- 0.40 | 10.80 +/- 0.74 | 0.41 | 3.9% |
| 100 | compile | 0.70 +/- 0.03 | 0.71 +/- 0.03 | 0.70 +/- 0.02 | 0.01 | 1.4% |
| 100 | argo | 0.97 +/- 0.01 | 0.95 +/- 0.01 | 0.96 +/- 0.01 | 0.02 | 2.1% |
| 100 | kueue | 0.75 +/- 0.01 | 0.74 +/- 0.01 | 0.74 +/- 0.01 | 0.01 | 1.3% |
| 500 | parse | 200.02 +/- 2.38 | 197.05 +/- 2.13 | 200.77 +/- 2.32 | 3.72 | 1.9% |
| 500 | policy | 24.74 +/- 0.52 | 25.07 +/- 0.61 | 26.64 +/- 1.60 | 1.90 | 7.5% |
| 500 | compile | 3.76 +/- 0.23 | 3.78 +/- 0.21 | 3.80 +/- 0.29 | 0.04 | 1.1% |
| 500 | argo | 4.75 +/- 0.07 | 4.72 +/- 0.09 | 4.83 +/- 0.19 | 0.11 | 2.3% |
| 500 | kueue | 3.62 +/- 0.07 | 3.61 +/- 0.07 | 3.61 +/- 0.04 | 0.01 | 0.3% |
| 1000 | parse | 422.28 +/- 6.80 | 415.92 +/- 7.84 | 423.60 +/- 6.90 | 7.68 | 1.8% |
| 1000 | policy | 44.04 +/- 0.93 | 43.28 +/- 0.65 | 45.72 +/- 1.26 | 2.44 | 5.5% |
| 1000 | compile | 8.79 +/- 3.77 | 8.81 +/- 3.78 | 8.70 +/- 3.68 | 0.11 | 1.3% |
| 1000 | argo | 9.57 +/- 0.17 | 9.49 +/- 0.25 | 9.54 +/- 0.17 | 0.08 | 0.8% |
| 1000 | kueue | 7.25 +/- 0.06 | 7.23 +/- 0.22 | 7.25 +/- 0.06 | 0.02 | 0.3% |

In the quiet runs parse spreads by 1.5% to 2.5% and the policy phase by 3.9% to 7.5%.

## Scaling, runs 01 to 03 under load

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

Under load parse spread by 4.2% to 7.0% and the policy phase by 3.1% to 6.5%.

## Scaling against round 3

| N | Phase | Round 3 (ms) | Under load, mean (ms) | Quiet, mean (ms) | Under load against it | Quiet against it | Each quiet run against it |
|---:|---|---:|---:|---:|---:|---:|---:|
| 10 | parse | 3.91 +/- 0.12 | 4.00 | 3.89 | +2.2% | -0.6% | -1.5% to +0.0% |
| 10 | policy | 7.09 +/- 0.37 | 8.09 | 6.84 | +14.2% | -3.6% | -6.2% to -1.8% |
| 10 | compile | 0.10 +/- 0.01 | 0.12 | 0.11 | +20.0% | +6.7% | +0.0% to +10.0% |
| 10 | argo | 0.13 +/- 0.01 | 0.13 | 0.12 | +0.0% | -7.7% | -7.7% to -7.7% |
| 10 | kueue | 0.10 +/- 0.01 | 0.09 | 0.09 | -6.7% | -10.0% | -10.0% to -10.0% |
| 50 | parse | 19.09 +/- 1.16 | 19.48 | 18.97 | +2.0% | -0.6% | -1.9% to +0.5% |
| 50 | policy | 9.46 +/- 0.65 | 10.01 | 8.77 | +5.8% | -7.3% | -9.5% to -5.6% |
| 50 | compile | 0.37 +/- 0.03 | 0.43 | 0.37 | +15.3% | +0.9% | +0.0% to +2.7% |
| 50 | argo | 0.51 +/- 0.01 | 0.51 | 0.50 | +0.7% | -2.6% | -3.9% to -2.0% |
| 50 | kueue | 0.40 +/- 0.01 | 0.39 | 0.39 | -2.5% | -3.3% | -5.0% to -2.5% |
| 100 | parse | 38.08 +/- 1.51 | 39.55 | 38.22 | +3.9% | +0.4% | -0.8% to +1.3% |
| 100 | policy | 11.63 +/- 0.27 | 12.04 | 10.56 | +3.5% | -9.2% | -10.7% to -7.1% |
| 100 | compile | 0.71 +/- 0.02 | 0.82 | 0.70 | +15.5% | -0.9% | -1.4% to +0.0% |
| 100 | argo | 0.99 +/- 0.02 | 1.00 | 0.96 | +1.3% | -3.0% | -4.0% to -2.0% |
| 100 | kueue | 0.76 +/- 0.01 | 0.75 | 0.74 | -1.3% | -2.2% | -2.6% to -1.3% |
| 500 | parse | 199.52 +/- 2.24 | 213.86 | 199.28 | +7.2% | -0.1% | -1.2% to +0.6% |
| 500 | policy | 29.34 +/- 0.64 | 28.29 | 25.48 | -3.6% | -13.1% | -15.7% to -9.2% |
| 500 | compile | 4.02 +/- 0.37 | 4.12 | 3.78 | +2.5% | -6.0% | -6.5% to -5.5% |
| 500 | argo | 4.84 +/- 0.15 | 5.04 | 4.77 | +4.2% | -1.5% | -2.5% to -0.2% |
| 500 | kueue | 3.69 +/- 0.04 | 3.77 | 3.61 | +2.3% | -2.1% | -2.2% to -1.9% |
| 1000 | parse | 420.01 +/- 7.76 | 472.31 | 420.60 | +12.5% | +0.1% | -1.0% to +0.9% |
| 1000 | policy | 50.42 +/- 0.71 | 51.22 | 44.35 | +1.6% | -12.0% | -14.2% to -9.3% |
| 1000 | compile | 9.17 +/- 4.26 | 10.32 | 8.77 | +12.5% | -4.4% | -5.1% to -3.9% |
| 1000 | argo | 9.70 +/- 0.18 | 10.69 | 9.53 | +10.2% | -1.7% | -2.2% to -1.3% |
| 1000 | kueue | 7.39 +/- 0.12 | 8.38 | 7.24 | +13.4% | -2.0% | -2.2% to -1.9% |

At N=50 and above, the quiet means of compile, argo and kueue are within 6.0% of round 3, and each quiet run is within 6.5%. At N=10 they move by up to 10.0%, which is one step of the last printed digit.

## Scaling in the Table V layout

| N | Column | Table V (i5-7400) | Round 3 | Under load, mean | Quiet, Q01 / Q02 / Q03 | Quiet, mean | Quiet against Table V | Quiet against round 3 |
|---:|---|---:|---:|---:|---:|---:|---:|---:|
| 10 | Parse | 14.1 ± 3.9 | 3.9 +/- 0.1 | 4.0 | 3.9 / 3.9 / 3.9 | 3.9 | -72.3% | +0.0% |
| 10 | OPA | 18.8 ± 3.2 | 7.1 +/- 0.4 | 8.1 | 6.9 / 6.7 / 7.0 | 6.9 | -63.5% | -3.3% |
| 10 | Compile | 0.2 ± 0.0 | 0.1 +/- 0.0 | 0.1 | 0.1 / 0.1 / 0.1 | 0.1 | -50.0% | +0.0% |
| 10 | Render | 0.5 ± 0.3 | 0.2 +/- 0.0 | 0.2 | 0.2 / 0.2 / 0.2 | 0.2 | -60.0% | +0.0% |
| 10 | Total | 33.7 ± 6.4 | 11.3 +/- 0.4 | 12.4 | 11.1 / 10.8 / 11.2 | 11.0 | -67.3% | -2.4% |
| 10 | parse share | 41.8% | 34.6% | 32.1% | 35.0% / 35.6% / 35.0% | 35.2% | -6.6 points | +0.6 points |
| 50 | Parse | 64.6 ± 10.8 | 19.1 +/- 1.2 | 19.5 | 19.2 / 18.7 / 19.0 | 19.0 | -70.6% | -0.7% |
| 50 | OPA | 21.5 ± 3.9 | 9.5 +/- 0.7 | 10.0 | 8.9 / 8.6 / 8.8 | 8.8 | -59.2% | -7.7% |
| 50 | Compile | 0.9 ± 0.1 | 0.4 +/- 0.0 | 0.4 | 0.4 / 0.4 / 0.4 | 0.4 | -55.6% | +0.0% |
| 50 | Render | 2.4 ± 1.3 | 0.9 +/- 0.0 | 0.9 | 0.9 / 0.9 / 0.9 | 0.9 | -62.5% | +0.0% |
| 50 | Total | 89.4 ± 13.7 | 29.8 +/- 1.3 | 30.8 | 29.4 / 28.5 / 29.1 | 29.0 | -67.6% | -2.7% |
| 50 | parse share | 72.3% | 64.0% | 63.2% | 65.3% / 65.6% / 65.3% | 65.4% | -6.9 points | +1.4 points |
| 100 | Parse | 127 ± 7 | 38.1 +/- 1.5 | 39.6 | 38.6 / 37.8 / 38.3 | 38.2 | -69.9% | +0.3% |
| 100 | OPA | 27.7 ± 4.0 | 11.6 +/- 0.3 | 12.0 | 10.5 / 10.4 / 10.8 | 10.6 | -61.9% | -8.9% |
| 100 | Compile | 1.8 ± 0.4 | 0.7 +/- 0.0 | 0.8 | 0.7 / 0.7 / 0.7 | 0.7 | -61.1% | +0.0% |
| 100 | Render | 5.2 ± 2.0 | 1.7 +/- 0.0 | 1.7 | 1.7 / 1.7 / 1.7 | 1.7 | -67.3% | +0.0% |
| 100 | Total | 162 ± 8 | 52.2 +/- 1.5 | 54.2 | 51.5 / 50.6 / 51.5 | 51.2 | -68.4% | -1.9% |
| 100 | parse share | 78.4% | 73.0% | 73.0% | 74.9% / 74.7% / 74.4% | 74.7% | -3.7 points | +1.7 points |
| 500 | Parse | 641 ± 16 | 199.5 +/- 2.2 | 213.9 | 200.0 / 197.1 / 200.8 | 199.3 | -68.9% | -0.1% |
| 500 | OPA | 68.4 ± 6.1 | 29.3 +/- 0.6 | 28.3 | 24.7 / 25.1 / 26.6 | 25.5 | -62.8% | -13.1% |
| 500 | Compile | 11.2 ± 6.5 | 4.0 +/- 0.4 | 4.1 | 3.8 / 3.8 / 3.8 | 3.8 | -66.1% | -5.0% |
| 500 | Render | 28.4 ± 7.7 | 8.5 +/- 0.2 | 8.8 | 8.4 / 8.3 / 8.4 | 8.4 | -70.5% | -1.6% |
| 500 | Total | 749 ± 19 | 241.4 +/- 2.5 | 255.1 | 236.9 / 234.2 / 239.6 | 236.9 | -68.4% | -1.9% |
| 500 | parse share | 85.6% | 82.6% | 83.8% | 84.4% / 84.1% / 83.8% | 84.1% | -1.5 points | +1.5 points |
| 1000 | Parse | 1323 ± 36 | 420.0 +/- 7.8 | 472.3 | 422.3 / 415.9 / 423.6 | 420.6 | -68.2% | +0.1% |
| 1000 | OPA | 115 ± 5 | 50.4 +/- 0.7 | 51.2 | 44.0 / 43.3 / 45.7 | 44.3 | -61.4% | -12.0% |
| 1000 | Compile | 20.9 ± 9.2 | 9.2 +/- 4.3 | 10.3 | 8.8 / 8.8 / 8.7 | 8.8 | -58.1% | -4.7% |
| 1000 | Render | 62.7 ± 14.5 | 17.1 +/- 0.3 | 19.0 | 16.8 / 16.7 / 16.8 | 16.8 | -73.3% | -1.9% |
| 1000 | Total | 1522 ± 44 | 496.7 +/- 8.0 | 552.9 | 491.9 / 484.7 / 494.8 | 490.5 | -67.8% | -1.3% |
| 1000 | parse share | 86.9% | 84.6% | 85.4% | 85.8% / 85.8% / 85.6% | 85.7% | -1.2 points | +1.1 points |

Render is argo + kueue and Total is parse + OPA + compile + render, as `scripts/benchmark_scaling.py` prints them. For parse share the differences are in percentage points. In the quiet runs every phase takes 50.0% to 73.3% less time than in Table V, and parse's share is 1.2 to 6.9 points lower. Against round 3 the quiet total is 1.3% to 2.7% lower and the parse share 0.6 to 1.7 points higher.

## Policy engines, quiet reruns Q04 to Q06

| N | Column | Q04 | Q05 | Q06 | Spread of the means | Spread / mean |
|---:|---|---:|---:|---:|---:|---:|
| 10 | Baseline (ms) | 0.006 ± 0.000 | 0.007 ± 0.000 | 0.006 ± 0.000 | 0.001 | 15.8% |
| 10 | OPA subprocess (ms) | 7.4 ± 0.6 | 7.3 ± 0.6 | 7.3 ± 0.6 | 0.1 | 1.4% |
| 10 | OPA / baseline | 1188× | 1041× | 1186× | 147× | 12.9% |
| 50 | Baseline (ms) | 0.032 ± 0.003 | 0.031 ± 0.001 | 0.031 ± 0.001 | 0.001 | 3.2% |
| 50 | OPA subprocess (ms) | 9.0 ± 0.5 | 8.9 ± 0.6 | 9.1 ± 0.6 | 0.2 | 2.2% |
| 50 | OPA / baseline | 281× | 288× | 293× | 12× | 4.2% |
| 100 | Baseline (ms) | 0.062 ± 0.002 | 0.061 ± 0.002 | 0.062 ± 0.002 | 0.001 | 1.6% |
| 100 | OPA subprocess (ms) | 10.7 ± 0.5 | 10.6 ± 0.7 | 10.6 ± 0.5 | 0.1 | 0.9% |
| 100 | OPA / baseline | 173× | 174× | 171× | 3× | 1.7% |
| 500 | Baseline (ms) | 0.307 ± 0.007 | 0.309 ± 0.007 | 0.310 ± 0.008 | 0.003 | 1.0% |
| 500 | OPA subprocess (ms) | 26.6 ± 0.8 | 26.2 ± 0.9 | 26.1 ± 1.0 | 0.5 | 1.9% |
| 500 | OPA / baseline | 87× | 85× | 84× | 3× | 3.5% |
| 1000 | Baseline (ms) | 0.628 ± 0.011 | 0.620 ± 0.016 | 0.625 ± 0.012 | 0.008 | 1.3% |
| 1000 | OPA subprocess (ms) | 46.9 ± 1.2 | 45.9 ± 1.1 | 45.0 ± 1.0 | 1.9 | 4.1% |
| 1000 | OPA / baseline | 75× | 74× | 72× | 3× | 4.1% |

In the quiet runs the OPA column spreads by 0.9% to 4.1% and the ratio by 1.7% to 12.9%. The baseline at N=10 is printed as 0.006 or 0.007 ms, but the harness computes the ratio from unrounded means, so the baseline can be worked back as the OPA time over the ratio. That gives about 0.0062 ms in Q04 and Q06 and 0.0070 ms in Q05. Within the printed precision Q05's baseline is 11% to 16% higher than the other two, and the ratio's 12.9% spread at N=10 comes from that, not from rounding. Worked back the same way, the three runs under load read 0.0061 to 0.0066 ms.

## Policy engines, runs 04 to 06 under load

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

## Policy engines against round 3

| N | Column | Round 3 | Under load, mean | Quiet, mean | Under load against it | Quiet against it | Each quiet run against it |
|---:|---|---:|---:|---:|---:|---:|---:|
| 10 | Baseline (ms) | 0.007 ± 0.000 | 0.006 | 0.006 | -9.5% | -9.5% | -14.3% to +0.0% |
| 10 | OPA subprocess (ms) | 7.3 ± 0.5 | 8.4 | 7.3 | +15.1% | +0.5% | +0.0% to +1.4% |
| 10 | OPA / baseline | 1091× | 1331× | 1138× | +22.0% | +4.3% | -4.6% to +8.9% |
| 50 | Baseline (ms) | 0.031 ± 0.001 | 0.031 | 0.031 | +0.0% | +1.1% | +0.0% to +3.2% |
| 50 | OPA subprocess (ms) | 9.1 ± 0.6 | 10.3 | 9.0 | +13.2% | -1.1% | -2.2% to +0.0% |
| 50 | OPA / baseline | 298× | 335× | 287× | +12.3% | -3.6% | -5.7% to -1.7% |
| 100 | Baseline (ms) | 0.061 ± 0.003 | 0.061 | 0.062 | -0.5% | +1.1% | +0.0% to +1.6% |
| 100 | OPA subprocess (ms) | 11.4 ± 0.5 | 12.1 | 10.6 | +5.8% | -6.7% | -7.0% to -6.1% |
| 100 | OPA / baseline | 187× | 199× | 173× | +6.6% | -7.7% | -8.6% to -7.0% |
| 500 | Baseline (ms) | 0.305 ± 0.005 | 0.310 | 0.309 | +1.7% | +1.2% | +0.7% to +1.6% |
| 500 | OPA subprocess (ms) | 29.2 ± 0.6 | 29.2 | 26.3 | -0.1% | -9.9% | -10.6% to -8.9% |
| 500 | OPA / baseline | 96× | 94× | 85× | -2.1% | -11.1% | -12.5% to -9.4% |
| 1000 | Baseline (ms) | 0.622 ± 0.012 | 0.630 | 0.624 | +1.3% | +0.4% | -0.3% to +1.0% |
| 1000 | OPA subprocess (ms) | 50.9 ± 0.8 | 52.3 | 45.9 | +2.8% | -9.8% | -11.6% to -7.9% |
| 1000 | OPA / baseline | 82× | 83× | 74× | +1.2% | -10.2% | -12.2% to -8.5% |

On the quiet host the baseline is within 1.2% of round 3 from N=50 up. At N=10 the printed values differ by 9.5%; worked back from the OPA time and the ratio, the quiet mean is 0.0065 ms against 0.0067 ms in round 3, about 3% lower (2.0% to 4.8% given the printed precision).

## Policy engines against 2026-07-07-opa-vs-baseline.md

| N | Column | 2026-07-07-opa-vs-baseline.md | Under load, mean | Quiet, mean | Under load against it | Quiet against it | Each quiet run against it |
|---:|---|---:|---:|---:|---:|---:|---:|
| 10 | Baseline (ms) | 0.022 ± 0.003 | 0.006 | 0.006 | -71.2% | -71.2% | -72.7% to -68.2% |
| 10 | OPA subprocess (ms) | 19.1 ± 0.9 | 8.4 | 7.3 | -56.0% | -61.6% | -61.8% to -61.3% |
| 10 | OPA / baseline | 875× | 1331× | 1138× | +52.1% | +30.1% | +19.0% to +35.8% |
| 50 | Baseline (ms) | 0.111 ± 0.013 | 0.031 | 0.031 | -72.1% | -71.8% | -72.1% to -71.2% |
| 50 | OPA subprocess (ms) | 24.6 ± 0.9 | 10.3 | 9.0 | -58.1% | -63.4% | -63.8% to -63.0% |
| 50 | OPA / baseline | 222× | 335× | 287× | +50.8% | +29.4% | +26.6% to +32.0% |
| 100 | Baseline (ms) | 0.221 ± 0.021 | 0.061 | 0.062 | -72.5% | -72.1% | -72.4% to -71.9% |
| 100 | OPA subprocess (ms) | 31.3 ± 1.0 | 12.1 | 10.6 | -61.4% | -66.0% | -66.1% to -65.8% |
| 100 | OPA / baseline | 142× | 199× | 173× | +40.4% | +21.6% | +20.4% to +22.5% |
| 500 | Baseline (ms) | 1.108 ± 0.051 | 0.310 | 0.309 | -72.0% | -72.1% | -72.3% to -72.0% |
| 500 | OPA subprocess (ms) | 84.9 ± 2.8 | 29.2 | 26.3 | -65.6% | -69.0% | -69.3% to -68.7% |
| 500 | OPA / baseline | 77× | 94× | 85× | +22.1% | +10.8% | +9.1% to +13.0% |
| 1000 | Baseline (ms) | 2.232 ± 0.142 | 0.630 | 0.624 | -71.8% | -72.0% | -72.2% to -71.9% |
| 1000 | OPA subprocess (ms) | 153.3 ± 7.3 | 52.3 | 45.9 | -65.9% | -70.0% | -70.6% to -69.4% |
| 1000 | OPA / baseline | 69× | 83× | 74× | +20.3% | +6.8% | +4.3% to +8.7% |

On the quiet host both columns are 61.6% to 72.1% lower than in that note, and the ratio is 6.8% to 30.1% higher.

## Ablation

The tables in run 07's [`ablation.txt`](ablation.txt) and Q07's [`ablation-2.txt`](ablation-2.txt), from the header row to the end, are identical to round 3's [`ablation.txt`](../2026-12-16/ablation.txt). Detection is 58%, 83% and 100% for schema, policy and both, with 0% false positives. Round 3 found the same table in the 878723f run and in [`../ablation.txt`](../ablation.txt) (18199762). All three runs used the policy pack with the sha256 9ce5b65a, under opa 1.15.1 in round 3 and 1.23.3 in round 4.
