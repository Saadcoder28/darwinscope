# Results

250 runs, 0 of them disturbed.

## Success criteria

| criterion | result | detail |
| --- | --- | --- |
| H1: error at least 10% lower on S1 and S4, interval below zero | met | S1 -29.9% (-32.5 to -22.9), 10 pairs, cost +1.5%; S4 -14.0% (-23.3 to -8.7), 10 pairs, adjusted for a cost difference of -5.9% |
| No serious harm on S2: error at most 10% higher | met | S2 -15.5% (-17.5 to -12.0), 10 pairs, cost +0.8% |
| No serious harm on S3: error at most 10% higher | met | S3 +2.5% (-10.4 to +11.8), 10 pairs, cost -5.0% |
| Profiler overhead on S4 at most 2% of one core | met | median 0.102% |
| Target slowdown on S3 at most 2% | met | median -0.63% (-1.30 to 0.11) |
| Sustained run (L1): memory grows by at most 1 MB | met | +0.21 MB, one run |
| H3: reading all process counters at 10 Hz costs less than 0.5% of one core | NOT MET | 2.79% for 562 processes, and 0.48% for listing them |

## Comparisons at the middle budget

| workload | policy | compared with | pairs | median difference | ci low | ci high | p | cost mismatch | adjusted for cost | role | p holm |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| S1 | target-counters | fixed-segments | 10 | -0.2989 | -0.325 | -0.2295 | 0.001953 | 0.01508 | no | H1 |  |
| S4 | target-counters | fixed-segments | 10 | -0.1398 | -0.233 | -0.08733 | 0.003906 | -0.05939 | yes | H1 |  |
| S1 | target-counters | target-stacks | 10 | -0.4827 | -0.5441 | -0.4276 | 0.001953 | 0.01508 | no | H2 | 0.01562 |
| S4 | target-counters | target-stacks | 10 | -0.3389 | -0.4755 | -0.2559 | 0.001953 | -0.05939 | no | H2 | 0.01562 |
| S2 | target-counters | fixed-segments | 10 | -0.1547 | -0.1747 | -0.1203 | 0.001953 | 0.007605 | no | supporting | 0.01562 |
| S3 | target-counters | fixed-segments | 10 | 0.02534 | -0.1042 | 0.1175 | 0.9141 | -0.04977 | no | supporting | 0.9141 |
| S1 | target-counters | fixed-window | 10 | -0.614 | -0.6312 | -0.5992 | 0.001953 | 0.01508 | no | supporting | 0.01562 |
| S2 | target-counters | fixed-window | 10 | -0.2567 | -0.2879 | -0.2168 | 0.001953 | 0.007605 | no | supporting | 0.01562 |
| S3 | target-counters | fixed-window | 10 | -0.7263 | -0.7539 | -0.6969 | 0.001953 | -0.04977 | no | supporting | 0.01562 |
| S4 | target-counters | fixed-window | 10 | -0.4534 | -0.5261 | -0.3846 | 0.001953 | -0.05939 | no | supporting | 0.01562 |

## Every condition

| workload | policy | budget | runs | error median | profiler cpu percent | samples per run | unattributed percent | true changes | missed percent | hits by counters | latency median s | latency p95 s | false counters per min | false stacks per min | repeats per min | memory median mb | memory peak mb | windows without truth | disturbed runs |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| S1 | fixed-segments | 100 | 10 | 0.1746 | 0.1676 | 1.295e+04 | 0.08528 | 308 | 0 | 307 | 0.03386 | 0.06158 | 0.05 | 0.15 | 9.95 | 3.089 | 3.212 | 35 | 0 |
| S1 | fixed-segments | 25 | 10 | 0.318 | 0.05915 | 3267 | 0.09125 | 308 | 0 | 308 | 0.0351 | 0.05978 | 0 | 0.2 | 9.65 | 3.015 | 3.13 | 34 | 0 |
| S1 | fixed-segments | 50 | 10 | 0.2357 | 0.09524 | 6481 | 0.1075 | 308 | 0 | 308 | 0.0346 | 0.06054 | 0 | 0.3 | 9.85 | 3.048 | 3.261 | 34 | 0 |
| S1 | fixed-window | 50 | 10 | 0.4333 | 0.09518 | 6504 | 0.07013 | 308 | 100 | 0 |  |  | 0 | 0 | 0 | 3.089 | 3.195 | 34 | 0 |
| S1 | target-counters | 100 | 10 | 0.1295 | 0.1658 | 1.325e+04 | 0.08021 | 308 | 0 | 308 | 0.03343 | 0.06027 | 0.05 | 0.35 | 10 | 3.351 | 3.49 | 34 | 0 |
| S1 | target-counters | 25 | 10 | 0.23 | 0.05843 | 3442 | 0.1044 | 308 | 0 | 308 | 0.03552 | 0.06196 | 0 | 0.4 | 9.45 | 3.277 | 3.392 | 34 | 0 |
| S1 | target-counters | 50 | 10 | 0.1675 | 0.09668 | 6912 | 0.08312 | 308 | 0 | 308 | 0.03414 | 0.06088 | 0 | 0.45 | 9.5 | 3.335 | 3.441 | 35 | 0 |
| S1 | target-stacks | 50 | 10 | 0.3253 | 0.09685 | 6892 | 0.07201 | 308 | 12.66 | 0 | 0.3676 | 0.8773 | 0 | 8.9 | 0 | 3.277 | 3.458 | 34 | 0 |
| S2 | fixed-segments | 50 | 10 | 0.3804 | 0.09696 | 6445 | 0.04602 | 308 | 14.29 | 2 | 0.4526 | 0.9303 | 0.2 | 7.8 | 0.25 | 3.032 | 3.179 | 36 | 0 |
| S2 | fixed-window | 50 | 10 | 0.4388 | 0.0971 | 6477 | 0.07676 | 308 | 100 | 0 |  |  | 0 | 0 | 0 | 3.023 | 3.179 | 33 | 0 |
| S2 | target-counters | 50 | 10 | 0.3329 | 0.0977 | 6891 | 0.06385 | 308 | 13.31 | 0 | 0.4089 | 0.9678 | 0.15 | 7.3 | 0.15 | 3.318 | 3.441 | 34 | 0 |
| S2 | target-stacks | 50 | 10 | 0.3203 | 0.1021 | 7176 | 0.05728 | 308 | 12.01 | 0 | 0.379 | 0.9793 | 0 | 7.35 | 0 | 3.261 | 3.392 | 35 | 0 |
| S3 | fixed-segments | 50 | 10 | 0.08823 | 0.09536 | 6490 | 0.1225 | 0 |  | 0 |  |  | 0.1 | 1.35 | 0.1 | 3.064 | 3.163 | 0 | 0 |
| S3 | fixed-window | 50 | 10 | 0.3082 | 0.09488 | 6472 | 0.1238 | 0 |  | 0 |  |  | 0 | 0 | 0 | 3.032 | 3.228 | 0 | 0 |
| S3 | target-counters | 50 | 10 | 0.08242 | 0.09061 | 6237 | 0.1061 | 0 |  | 0 |  |  | 0 | 3 | 0 | 3.277 | 3.376 | 0 | 0 |
| S3 | target-stacks | 50 | 10 | 0.08366 | 0.08046 | 5359 | 0.126 | 0 |  | 0 |  |  | 0 | 2.2 | 0 | 3.318 | 3.523 | 0 | 0 |
| S4 | fixed-segments | 100 | 10 | 0.1324 | 0.1962 | 1.292e+04 | 0.02321 | 299 | 6.355 | 179 | 0.06124 | 0.692 | 0 | 7.45 | 2.5 | 3.163 | 3.326 | 0 | 0 |
| S4 | fixed-segments | 25 | 10 | 0.2146 | 0.06677 | 3271 | 0 | 299 | 14.38 | 177 | 0.06325 | 0.9297 | 0.15 | 0.8 | 2.35 | 3.048 | 3.228 | 0 | 0 |
| S4 | fixed-segments | 50 | 10 | 0.1583 | 0.1087 | 6475 | 0.0154 | 299 | 9.365 | 179 | 0.06131 | 0.9187 | 0.35 | 3 | 2.7 | 3.04 | 3.195 | 0 | 0 |
| S4 | fixed-window | 50 | 10 | 0.2922 | 0.1081 | 6462 | 0.01563 | 299 | 100 | 0 |  |  | 0 | 0 | 0 | 3.081 | 3.277 | 0 | 0 |
| S4 | target-counters | 100 | 10 | 0.1105 | 0.1829 | 1.233e+04 | 0.02705 | 299 | 7.692 | 180 | 0.05964 | 0.6586 | 0.15 | 4.85 | 2.9 | 3.417 | 3.621 | 20 | 0 |
| S4 | target-counters | 25 | 10 | 0.2109 | 0.06038 | 2956 | 0.01691 | 299 | 15.05 | 182 | 0.05992 | 0.9817 | 0 | 0.4 | 2.3 | 3.326 | 3.441 | 19 | 0 |
| S4 | target-counters | 50 | 10 | 0.1419 | 0.1022 | 6116 | 0.01564 | 299 | 8.361 | 177 | 0.06272 | 0.8632 | 0 | 2 | 2.15 | 3.326 | 3.49 | 19 | 0 |
| S4 | target-stacks | 50 | 10 | 0.2566 | 0.1039 | 6310 | 0.01547 | 299 | 14.38 | 0 | 0.3487 | 0.9572 | 0 | 8 | 0 | 3.302 | 3.474 | 19 | 0 |

## Changes visible in instructions per cycle

| workload | changes in all runs | moved over 20 percent | median shift |
| --- | --- | --- | --- |
| S1 | 2480 | 0.9996 | 0.8633 |
| S2 | 1240 | 0 | 0.02796 |
| S4 | 2412 | 0.6124 | 0.2619 |

## Target slowdown

| policy | pairs | median slowdown | ci low | ci high |
| --- | --- | --- | --- | --- |
| fixed-window | 10 | 0.0003771 | -0.006467 | 0.007842 |
| fixed-segments | 10 | -0.0001912 | -0.007426 | 0.003584 |
| target-stacks | 10 | -0.00323 | -0.005384 | 0.002204 |
| target-counters | 10 | -0.006316 | -0.01297 | 0.001092 |

## Memory pressure on the Mac (decides nothing)

| workload | policy | budget | runs | runs with readings | runs under pressure | time under pressure percent | swap peak gb |
| --- | --- | --- | --- | --- | --- | --- | --- |
| S1 | fixed-segments | 100 | 10 | 10 | 0 | 0 | 4.565 |
| S1 | fixed-segments | 25 | 10 | 10 | 0 | 0 | 4.565 |
| S1 | fixed-segments | 50 | 10 | 10 | 0 | 0 | 4.649 |
| S1 | fixed-window | 50 | 10 | 10 | 0 | 0 | 4.641 |
| S1 | target-counters | 100 | 10 | 10 | 0 | 0 | 4.565 |
| S1 | target-counters | 25 | 10 | 10 | 0 | 0 | 4.565 |
| S1 | target-counters | 50 | 10 | 10 | 0 | 0 | 4.632 |
| S1 | target-stacks | 50 | 10 | 10 | 0 | 0 | 4.632 |
| S2 | fixed-segments | 50 | 10 | 10 | 0 | 0 | 4.632 |
| S2 | fixed-window | 50 | 10 | 10 | 0 | 0 | 4.632 |
| S2 | target-counters | 50 | 10 | 10 | 0 | 0 | 4.641 |
| S2 | target-stacks | 50 | 10 | 10 | 0 | 0 | 4.641 |
| S3 | fixed-segments | 50 | 10 | 10 | 0 | 0 | 4.641 |
| S3 | fixed-window | 50 | 10 | 10 | 0 | 0 | 4.649 |
| S3 | target-counters | 50 | 10 | 10 | 0 | 0 | 4.632 |
| S3 | target-stacks | 50 | 10 | 10 | 0 | 0 | 4.649 |
| S3 | not sampled | 0 | 10 | 10 | 0 | 0 | 4.641 |
| S4 | fixed-segments | 100 | 10 | 10 | 0 | 0 | 4.565 |
| S4 | fixed-segments | 25 | 10 | 10 | 0 | 0 | 4.565 |
| S4 | fixed-segments | 50 | 10 | 10 | 0 | 0 | 4.649 |
| S4 | fixed-window | 50 | 10 | 10 | 0 | 0 | 4.632 |
| S4 | target-counters | 100 | 10 | 10 | 0 | 0 | 4.565 |
| S4 | target-counters | 25 | 10 | 10 | 0 | 0 | 4.565 |
| S4 | target-counters | 50 | 10 | 10 | 0 | 0 | 4.632 |
| S4 | target-stacks | 50 | 10 | 10 | 0 | 0 | 4.641 |

## One-hour run (L1)

| minutes | error | profiler cpu percent | disturbed seconds | memory median mb | time under pressure percent |
| --- | --- | --- | --- | --- | --- |
| 0 to 10 | 0.1326 | 0.1016 | 0 | 3.326 | 0 |
| 10 to 20 | 0.1371 | 0.0969 | 0 | 3.458 | 0 |
| 20 to 30 | 0.1499 | 0.1007 | 0 | 3.523 | 0 |
| 30 to 40 | 0.115 | 0.0966 | 0 | 3.572 | 0 |
| 40 to 50 | 0.1394 | 0.09475 | 0 | 3.572 | 0 |
| 50 to 60 | 0.1556 | 0.1021 | 0 | 3.589 | 0 |

## Process counters (C1)

| seed | policy | reads per process per s | error | relative to 100 ms |
| --- | --- | --- | --- | --- |
| 8001 | every 50 ms | 20 | 0.003881 | -0.5199 |
| 8001 | every 100 ms | 10 | 0.008083 | 0 |
| 8001 | every 1000 ms | 1 | 0.05534 | 5.846 |
| 8001 | square-root split | 9.997 | 0.008723 | 0.07917 |
| 8002 | every 50 ms | 20 | 0.002935 | -0.6177 |
| 8002 | every 100 ms | 10 | 0.007679 | 0 |
| 8002 | every 1000 ms | 1 | 0.05323 | 5.932 |
| 8002 | square-root split | 9.996 | 0.008149 | 0.06114 |
| 8003 | every 50 ms | 20 | 0.004131 | -0.5601 |
| 8003 | every 100 ms | 10 | 0.009391 | 0 |
| 8003 | every 1000 ms | 1 | 0.06222 | 5.625 |
| 8003 | square-root split | 9.996 | 0.01019 | 0.08469 |

## Disturbed runs

None.

![Error against cost](error-against-cost.png)
