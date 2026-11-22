# Process board release rehearsal

On 21 November 2026, four local board profiles met the repository’s engineering budgets of 500 ms for read p95, one second for connected completion, 4 MiB for fetched data and 32 MiB of observed caller memory growth. A reviewer found a case at stage 12 of 15, saw another editor, reconnected to fresh information, and advanced the case once after the browser lost the server’s reply. A read-only observer lost access after an administrator revoked their grant. [Read budgets](../../../current-benchmark-report-2026-11-07.md) · [Journey and measurements](shapes.json)

| Board | SQL per read | Rows | Decoded binary bytes | Max caller growth | Read p95 | Browser p95 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Dense, 32 drafts, 10 loaded | 25 | 66 | 3,985 B | 171 kB | 54.3 ms | 179 ms |
| Empty, 15 stages | 22 | 12 | 3,900 B | 230 kB | 14.8 ms | 183 ms |
| Earlier publication, one case | 23 | 18 | 4,335 B | 163 kB | 14.3 ms | 184 ms |
| Requester, one visible case among 13 | 23 | 18 | 4,348 B | 251 kB | 19.0 ms | 200 ms |

Each p95 is nearest-rank across ten serial reads or connected reloads on loopback Chromium 156.0.8078.4. The browser waited for the correct version, expected card or empty state, and two animation frames. SQL covers the complete server board read. The probe counts decoded binary values and compares caller memory before and after each read in a fresh BEAM process. These local observations characterize the four fixtures. They do not test production load or peak VM memory. [Dense samples](dense.json) · [Other samples](shapes.json) · [Probe](../../../../scripts/board_release_fixture.exs)

## Matched comparison

The original fixture at `790b632` and the release candidate both held 30 accessible processes and 32 drafts. The release run used the desktop and phone viewport dimensions, both color schemes, installed Chromium and disposable PostgreSQL setup used for the earlier comparison. Application revision `f8f6653` freezes the board controls, detail receipt handling and screen-reader refinements verified in this increment. The comparison used the board controls introduced at `5058858`. The screen-reader run used the final announcement behavior. [Baseline capture](../before.json) · [Earlier post-redesign capture](../after.json) · [Release capture](dense.json)

| Dense fixture | Before | Earlier redesign | Release |
| --- | ---: | ---: | ---: |
| SQL statements and rows | 24 / 66 | 24 / 66 | 25 / 66 |
| Serialized decoded result bytes | 11,734 | 11,733 | 11,736 |
| Server read p95 | 80.0 ms | 39.8 ms | 54.3 ms |
| Connected browser p95 | 584 ms | 183 ms | 179 ms |
| Save visible in two board tabs, one observation | 351 ms | 219 ms | 215 ms |
| Phone catalog search, distance from top | 1,067 px | 395 px | 395 px |
| Phone first card, distance from top | 2,142 px | 740 px | 787 px |

The original dense instrumentation measures serialized decoded rows. The binary-value probe in the first table excludes structural overhead. A paired warm read on the same release records issued 25 queries with card actions enabled and 24 with actions disabled. Both returned 66 rows and 3,985 binary bytes. The card action implementation uses one batched service-session lookup for cards with a permitted transition to a terminal stage. The paired warm p95s were 13.0 ms enabled and 12.5 ms disabled. The higher 54.3 ms dense series includes the initial read immediately after fixture setup. The first card starts within view and the stage selector remains visible in the 390 × 844 phone viewport. [Card eligibility](../../../../lib/instantflow/workflow_runtime/board_actions.ex) · [Phone board](phone-board.png) · [Dark desktop board](desktop-board.png)

## Shared case and access

- Keyboard search located an exact ticket, selected stage 12 and focused its card. A separate requester changed the form. The reviewer and observer saw the section editing cue before the save.
- The reviewer disconnected. The requester saved while two board tabs and one read-only detail tab were connected. All three showed the new title within 198 ms. The single whole-system window lasted 208 ms and recorded 364 statements, 335 rows, 53,069 decoded binary bytes and zero SQL errors. This aggregate covers the durable save, delivery and fresh authorized reads across the observing tabs, incidental connected activity and probe synchronization. The 25-statement dense figure measures one board read. The original dense rehearsal timed the save reaching observers without collecting an equivalent whole-system SQL count. The shared save’s database cost remains a follow-up for matched command-and-fan-out profiling at higher observer counts, even though this local visibility sample passed the time budget. The returning reviewer saw the saved value and the cleared editing cue.
- A socket proxy forwarded the reviewer’s confirmation and withheld its reply. Reconnection recovered the positive receipt. The send counter was one, stage 13 contained the case, and detail history held exactly one matching transition.
- The requester’s board excluded twelve other cases, including one in the same late-stage column. The observer could open the case and saw no action menu or save button. Removing the observer’s grant removed the card from their open board. Revisiting the original detail URL redirected them to an authorized list.
- The Chromium accessibility tree exposed the focused ticket as a named link, the editing cue as a polite live region, the confirmation as a named button and both connection and receipt messages as status elements. The separate screen-reader run records spoken output. [Browser assertions](../../../../test/browser/process_board_release.cjs) · [Screen-reader evidence](../screen-reader.md)

## Reproduction

Start each scenario with a fresh migrated PostgreSQL database selected by `MIX_ENV=test` and a unique `MIX_TEST_PARTITION=_input_*`. Build the project’s assets, set `FLOW_CAPTURE_DIR` to a fresh temporary directory and `FLOW_PROBE_PORT=0`, and run `mix run --no-start scripts/rehearse_process_board.exs`. Wait for `UX_FIXTURE_READY`, then run the matching driver. Node 20+ and Playwright with Chromium are required. `PLAYWRIGHT_MODULE` and `CHROMIUM_EXECUTABLE` select existing installations. Stop the loopback server when the driver finishes.

| FLOW_BOARD_SCENARIO | Browser driver |
| --- | --- |
| `release_dense` | `node test/browser/process_board_capture.cjs "$FLOW_CAPTURE_DIR" "$OUTPUT_DIR" after` |
| `release` | `node test/browser/process_board_release.cjs "$FLOW_CAPTURE_DIR" "$OUTPUT_DIR"` |

The first attempt at the final dense browser capture overlapped a local Mix compilation and could not load the staff detail module. The completed retry used the same fixture after compilation. The failed attempt stopped before saving. Independent operator observations and physical hardware testing remain separate pilot work. [Operator walkthrough](../operator-walkthrough.md)
