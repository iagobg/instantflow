# Organization roles and school workflow measurements

<p class="web-only"><picture><source media="(prefers-color-scheme: dark)" srcset="../../../priv/static/images/instantflow-logo-dark.svg"><img src="../../../priv/static/images/instantflow-logo-light.svg" width="136" alt="InstantFlow"></picture></p>

<p class="web-only"><a href="report.pdf">Download the report (PDF)</a></p>

Measurements ran on November 30, 2026, Brasília time. The application under test was [release 283deb3](https://github.com/iagobg/instantflow/commit/283deb331984aa1840818fbecfff01b99918a072). Both campaigns ran on a local WSL2 workstation with an i7-13700KF, 24 logical CPUs, 31 GiB of memory, PostgreSQL 16.15, Elixir 1.19.5 and Erlang/OTP 28. Each campaign created and removed its own PostgreSQL cluster. The application used the non-owner runtime role. The two environment records identify the source tree, harness files and UTC start times. [Backend environment](backend/environment.json) · [Browser environment](browser/environment.json)

## School workflow in Chromium

The fixture provisioned two fictional schools through the application. Each school administrator created a local teaching role, granted it in the teaching department and mapped its stable key to the requester function in a published workflow. A separate browser context logged in for each teacher, opened a new visit request through the queue and edited its proposal. The two-session profile used separate schools and records. [School fixture](../../../scripts/school_review.exs) · [Browser samples](browser/browser.json)

| Browser sessions | Measured saves | Save acknowledgement p95, ms | Verified reload p95, ms |
| ---: | ---: | ---: | ---: |
| 1 | 36 | 85.4 (85.2–85.8) | 173.9 (170.5–175.2) |
| 2 | 72 | 85.0 (84.9–100.0) | 168.6 (167.8–171.5) |

Each profile ran three times. Each actor completed one warmup save and 12 measured saves per run. Across both profiles, all **108 measured saves** were verified after a full page reload by checking the exact field value and a section revision increment of one. The clock for save acknowledgement starts just before the driver's click and stops when the page displays the new revision. The reload clock starts immediately afterwards and stops after the page reconnects and both checks pass. Login, initial case creation, draft entry and the warmup are outside these windows. The browser verified the served JS and CSS against the local minified build. [Chromium driver](../../../scripts/role_evidence/browser.cjs)

## Concurrent commands across ten organizations

Each of three runs populated a new database with 10,000 records, split evenly across ten organizations. Fifty actors each performed ten eight-command requisition lifecycles. A lifecycle saved the proposal, submitted it, obtained academic approval, reserved funds, saved an order, posted the order, recorded receipt and completed it. The workload used a ten-connection application pool. [Load harness](../../../scripts/benchmark.exs)

| Metric | Median p95, ms | Run 1 | Run 2 | Run 3 |
| --- | ---: | ---: | ---: | ---: |
| Command execution | 68.5 | 62.8 | 72.5 | 68.5 |
| Committed visibility | 570.0 | 539.0 | 570.0 | 574.0 |

All **12,000 commands** completed. Each run independently checked the harness budgets of 500 ms for the per-organization command p95, including each operation, and 1,000 ms for the per-organization visibility p95. The visibility clock starts after the final command of each lifecycle. It includes a notification from the outbox worker and an authorized reread at or beyond the committed revision. There are 500 visibility observations per run, one per lifecycle. The 250 ms polling interval contributes to this measurement. [Run 1](backend/load-1.json) · [Run 2](backend/load-2.json) · [Run 3](backend/load-3.json)

## Collaboration on one record

In the following protocol-level cases, independent users prepared drafts before a start barrier. Each of three repetitions used committed database writes, a four-connection runtime pool and explicit delivery. The harness checked persisted section and ticket revisions, the values remaining in every editor and the number of outbox attempts. [Committed-cycle harness](../../../scripts/benchmark_cycle.exs)

| Edits per repetition | Attempts across three repetitions | Accepted | Preserved conflicting drafts |
| --- | ---: | ---: | ---: |
| Two editors, same section | 6 | 3 | 3 |
| Five editors, same section | 15 | 3 | 12 |
| Two editors, different sections | 6 | 6 | 0 |

The same-section races produced exactly one accepted write per race. All 15 losing drafts remained visible to their authors. The independent-section races persisted both edits. A separate diagnostic used one author and additional connected viewers to measure the cost of refreshing the same record after the author saved. The following counts are medians across nine saves per audience size. [Run 1](backend/cycle-1.json) · [Run 2](backend/cycle-2.json) · [Run 3](backend/cycle-3.json)

| Connected users | SQL statements per save cycle | Connection leases per save cycle |
| ---: | ---: | ---: |
| 1 | 109 | 9 |
| 5 | 241 | 21 |
| 10 | 406 | 36 |

One connection lease is one acquisition over the full save-and-refresh cycle. The larger counts illustrate how authorized rereads increase database work as more viewers watch the same record.

## Scope and interpretation

Reported p95 values use nearest rank within each run. The browser table shows the median and range of those three run-level p95 values. The server table lists every run. With 12 samples, a single-session run's p95 is its slowest observation. These are short synthetic workloads on a shared workstation. The browser sessions use loopback HTTP and WebSockets and the Phoenix test configuration. The contention tests use in-process LiveView events. The measurements establish performance at the stated loads. Internet latency, customer behavior, maximum throughput and production infrastructure require separate measurements.

The figures use Brazilian Portuguese labels. Each PNG is 2240 × 1260 and can be inserted directly into a slide.

| Figure | Slide image | Vector |
| --- | --- | --- |
| Measured performance | [PNG](desempenho.png) | [SVG](desempenho.svg) |
| Architecture and local roles | [PNG](arquitetura.png) | [SVG](arquitetura.svg) |
| Reconciling concurrent edits | [PNG](concorrencia.png) | [SVG](concorrencia.svg) |

The architecture figure follows tenant-scoped role grants through publication and command execution. The edit sequence uses illustrative revision numbers. The implementation checks both stage and section revisions and asks the user to save again after reapplying a draft. [Local grants](../../../lib/instantflow/access.ex) · [Published bindings](../../../lib/instantflow/workflow_catalog/bindings.ex) · [Command checks](../../../lib/instantflow/workflow_runtime.ex) · [Delivery](../../../lib/instantflow/delivery.ex) · [Conflict controls](../../../lib/instantflow_web/live/request_live.ex)

## Reproduction

Run from the repository root with the evidence scripts and school fixture in place. Use the Elixir and Erlang versions in the tool-versions file, PostgreSQL 16 server tools, OpenSSL, Python 3 with Matplotlib, Node.js 24 and Playwright Core 1.64.1 with its matching headless Chromium. Fetch the project dependencies with `mix deps.get`. Ensure the PostgreSQL 16 binaries, including `pg_config`, are on `PATH`. The commands below use an empty output directory and keep the generated database credentials in the temporary cluster. The fixture password is randomly generated for this run.

```sh
set -e
out=$(mktemp -d)
npm install --prefix "$out/driver" playwright-core@1.64.1
export PLAYWRIGHT_PACKAGE="$out/driver/node_modules/playwright-core"
node "$PLAYWRIGHT_PACKAGE/cli.js" install chromium --only-shell
bash scripts/role_evidence/run.sh backend "$out/backend"
bash scripts/role_evidence/run.sh browser "$out/browser"
python3 scripts/role_evidence/figures.py "$out"
```

The collector starts the application and PostgreSQL on loopback ports, applies the migrations, provisions the database login and runs each profile serially. A failed migration, browser assertion or correctness check aborts collection. It records input hashes before and after each campaign. To use an already installed matching Chromium, set `CHROMIUM_EXECUTABLE` to its executable. For a new measurement, allow each invocation to finish before starting another workload on the same machine. [Collector](../../../scripts/role_evidence/run.sh) · [Metric reduction and figure generation](../../../scripts/role_evidence/figures.py) · [Machine-readable summary](summary.json)

The figures use the application's light-theme wordmark and design tokens. Install `rsvg-convert` or `gdk-pixbuf-thumbnailer` with SVG support to render the PNGs. Pass `--inter-font /path/to/Inter-variable.ttf` to the figure generator to reproduce the presentation typography. To regenerate the two PDF handouts from their Markdown sources, use Python with `markdown-it-py` and `beautifulsoup4`, and the Playwright setup above. Run `python3 scripts/role_evidence/handouts.py --font-dir /path/to/fonts` with the Inter and JetBrains Mono variable TTFs named as described by `--help`. [Visual identity](../../../design/visual-identity/README.md)

The November 6 hosted run used an earlier application revision and a different machine. Its results remain available as historical evidence. [November hosted report](../../current-benchmark-report-2026-11-07.md)
