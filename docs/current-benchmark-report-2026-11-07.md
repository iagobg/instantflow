# Current benchmark report

Report date: **7 November 2026**. Measurements: **6 November 2026, Brasília time**.

Tested application revision: `716b42ea88d5d28779a6c2ab6b2e40f335d2f56a`.

This report records the final accepted results for the tested application build. The benchmark environment was restored after the campaign. Results describe the measured workloads and configuration; they are not a live status check of the serving deployment.

## Findings

The tested build meets the performance and correctness budgets across the completed benchmark suite. On the hosted environment, ten active browser users achieved **5.87 saves/second**, with **283 ms save-acknowledgement p95** and **395 ms fresh-read p95**.

The measurements show no sustained PostgreSQL CPU saturation or persistent delivery backlog at the tested hosted loads. The strongest supported operating point is ten active browser users on the stated VPS quotas, complemented by the larger local backend matrix. Higher browser concurrency, longer endurance runs, and maximum sustainable throughput remain unmeasured.

## Hosted environment and method

| Component | Configuration |
| --- | --- |
| Application | 2 CPU cores, 2 GiB RAM |
| PostgreSQL | 1 CPU core, 1 GiB RAM |
| Application database pool | 10 connections |
| Browser fixture | 12 records, up to 10 distinct actors |
| Each timed run | 60-second warmup, 180-second measurement |
| Repetitions | Three per workload and user count |

Normal VPS services remained running. Browser traffic used verified HTTPS directly to the origin. Hosted latency values below are medians of three per-run p95 values; they are not percentiles pooled across all runs.

## Repeated browser read and save workload

Each user repeatedly reads, saves, and pauses for one second.

| Active users | Save-ack p95 | Fresh-read p95 | Measured saves/s | Average database CPU |
| ---: | ---: | ---: | ---: | ---: |
| 1 | 263 ms | 359 ms | 0.60 | 4.3% |
| 5 | 269 ms | 367 ms | 2.98 | 12.6% |
| 10 | 283 ms | 395 ms | 5.87 | 23.1% |

Values are medians across three runs. Database CPU is relative to its one-core quota and covers the complete observation window, including initialization and warmup. At ten users, save-ack p95 ranged from **276–284 ms**, and fresh-read p95 from **379–397 ms**. The workload's deliberate pauses mean its throughput is an observed operating point, not maximum capacity.

Source: [final hosted observations](evidence/db-efficiency-full-hosted-comparison-2026-11-06.json), using only the tested candidate's results.

## Scheduled browser workload

A separate workload offered **two read/save cycles per second**, distributed across ten actors.

| Metric | Current result |
| --- | ---: |
| Save-ack p95 | 264 ms |
| Fresh-read p95 | 359 ms |
| Database CPU per verified cycle | 51.35 ms |
| Runtime SQL calls per verified cycle | 332.2 |
| Average database CPU | 9.0% |
| Missed scheduling or completion deadlines | 0 |

All three runs completed and verified their **480 scheduled cycles**, including **360 measured saves per run**. Maximum start delay was **2 ms**. The slowest measured complete cycle took **1.283 seconds**, within the five-second deadline.

There was meaningful browser-latency variation: save-ack p95 ranged **263–317 ms**, and fresh-read p95 **358–728 ms**. SQL and CPU figures allocate whole-window work across verified cycles, including startup and background processing. All acknowledgements belonging to the measured arrival cohort are retained, including those completing after the nominal window ends.

Source: [final scheduled-workload observations](evidence/db-efficiency-final-hosted-acceptance-2026-11-06.json), using only the tested candidate's results.

## Local backend scale and reads

The larger local backend tests exercised **10 organizations, 10,000 records, 50 concurrent actors, and a ten-connection runtime pool**. They ran on an i7-13700KF workstation with approximately 32 GB RAM under WSL, so their timings describe a different environment from the VPS.

Across **25 read profiles and 26,250 measured reads**:

| Metric | Highest observed result across profiles |
| --- | ---: |
| First-round overall read p95 | 361.0 ms |
| Warm overall read p95 | 326.9 ms |
| Warm tenant-specific read p95 | 329.9 ms |
| Fetched JSON per read | 1.29 MiB |
| Observed caller memory growth | 9.13 MiB |

All passed the **500 ms read-p95**, **4 MiB payload**, and **32 MiB memory** budgets. Coverage included uneven tenant volume, confidential records, participants, messages, wide definitions, and mixed versions. The combined fixture contained **1,000 processes and 100,000 published versions**. First-round reads followed fixture creation, which had already warmed database caches.

Fetched JSON represents decoded data volume rather than PostgreSQL wire traffic. Caller memory is observed growth within the read instrumentation; it is distinct from whole-VM memory divided by the number of workers.

## Local commands and committed visibility

| Workload | Accepted commands | Command p95 | Committed-visibility p95 |
| --- | ---: | ---: | ---: |
| Proposal saves, equal load | 500 | 78.2 ms | 419 ms |
| Proposal saves, uneven load | 650 | 66.8 ms | 399 ms |
| Full lifecycle, equal load | 4,000 | 80.8 ms | 572 ms |
| Full lifecycle, uneven load | 5,200 | 68.9 ms | 567 ms |

All four profiles passed, totaling **10,350 accepted commands**. Visibility measures backend notification and requery convergence, including polling; browser rendering and network time are outside these local measurements.

Source for local reads and commands: [complete local evidence](evidence/db-efficiency-final-local-2026-11-06.json).

## Database calls and connection use

Database work depends on the number of people observing the same record. A separate local diagnostic measured complete save-and-refresh cycles using four connections.

| Connected users on one record | SQL statements/save cycle | Connection leases/cycle | Largest observed checkout wait |
| ---: | ---: | ---: | ---: |
| 1 | 111 | 9 | 0.063 ms |
| 5 | 251 | 21 | 5.046 ms |
| 10 | 426 | 36 | 14.510 ms |

These are short diagnostic observations, with three saves per audience size. They show that shared-record refreshes remain a material source of database work. Lease counts describe individual connection acquisitions across a complete cycle, rather than simultaneously occupied connections. Peak simultaneous occupancy was two connections with one user and four connections with five or ten users.

Ten-minute empty-background tests at **1, 10, and 1,000 organizations** each issued approximately **four statements/second**, with zero returned rows or errors. These are organization counts with empty queues, rather than active-user load tests.

Source: the committed-cycle and idle-window sections of the [complete local evidence](evidence/db-efficiency-final-local-2026-11-06.json).

## Correctness and validation

- The tested build's **12 timed hosted runs** verified **8,284 complete cycles**, including **6,185 measured saves**.
- All ended with an empty outbox and recorded **zero database deadlocks**.
- Two- and five-editor contention tests passed **70 checks**, preserving **15 conflicting drafts** and validating reconciliation, independent-section writes, and approval restrictions.
- The final regression gate passed **528 application tests**, **112 deployment-tool tests**, **17 runner tests**, and **five scheduling tests**, together with migration, recovery, and asset checks.

Sources: [contention evidence](evidence/db-efficiency-final-contention-2026-11-06.json), [final validation evidence](evidence/db-efficiency-final-hosted-acceptance-2026-11-06.json), and the successful [GitHub Checks run](https://github.com/iagobg/instantflow/actions/runs/42330818040).

## Interpretation limits

The hosted observations cover a small school fixture with up to ten browser actors. The larger local tests cover backend scale and policy complexity on a different machine. Their results should retain those separate scopes.

Each hosted workload has three repetitions. Reported ranges describe observed variation rather than confidence intervals. Periodic CPU, backend-state, and lock samples cannot establish exact instantaneous peaks or measure Ecto connection leases; the local connection diagnostic measures leases separately.

The completed tests establish the reported operating points and correctness outcomes. They do not determine a maximum supported user count or certify performance under workloads beyond the tested durations, data shapes, and quotas.
