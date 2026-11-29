# Journey baseline and fixture coverage

The captured baseline is revision `790b632`. The staff operator opened the catalog, opened a process, and edited a ticket while two other tabs observed its board. The fixture held 30 accessible processes and 32 tickets in one stage. Chromium captured the phone at 390 × 844 and the desktop at 1280 × 720 in both themes. Each capture records the active element and scroll position. [Before measurements](before.json) · [Comparison measurements](after.json) · [Rehearsal](../../../scripts/rehearse_process_board.exs)

| Journey | Observed at baseline | Expected outcome verified by regression |
| --- | --- | --- |
| A family edits while another session saves, then tries to advance | Repeated saves could conflict and the previous answer could be submitted | The field retains the draft, shows the saved value and requires reapply and a successful save before submission. [Participant draft test](../../../test/instantflow_web/live/participant_draft_live_test.exs) |
| A staff member selects stage 12 of 15 | The board reported a matching case while showing zero cards | The stage filter opens the column and its matching case. [Late-stage test](../../../test/instantflow_web/live/stage_board_live_test.exs) |
| An operator searches an existing organization for an unmatched process | The empty search directed the operator to create a model | The empty result offers to clear the query and restore accessible processes. [Discovery test](../../../test/instantflow_web/live/discovery_pagination_live_test.exs) |

On the baseline phone the search input began at 1,067 px and the first card at 2,142 px. The complete server board read issued 24 SQL statements and returned 66 rows. Ten connected reloads yielded a local p95 of 584 ms. One save took 351 ms to reach both observing tabs. The capture driver waits for the card and two animation frames. The two-observer number is a single observation. [Capture driver](../../../test/browser/process_board_capture.cjs) · [Baseline phone image](before-phone-light-board.png)

## Fixture inventory

| Coverage | Reproduction |
| --- | --- |
| Branching approval, correction, resubmission, two actions to one destination | An authorized reviewer returns a case, its requester resubmits, and dropping on a shared destination still requires an explicit transition. [Staff card tests](../../../test/instantflow_web/live/process_board_actions_live_test.exs) · [Participant card tests](../../../test/instantflow_web/live/participant_board_review_live_test.exs) |
| Dense and late stages, two organizations | The dense browser fixture loads 32 cards in one stage. The board suites exercise a 15-stage definition, independent card pages, hidden cases, and accessing the same board URL under a second organization. [Board domain tests](../../../test/instantflow/workflow_runtime/stage_boards_test.exs) · [Stage navigation](../../../test/instantflow_web/live/stage_board_live_test.exs) |
| Renamed stages and views, removed stage keys, table-only publication | The old ticket resolves to its own schema and authorized card page after replacement by a publication with a different stage key. Existing table bookmarks still open the list. [Publication search tests](../../../test/instantflow/workflow_runtime/process_board_search_test.exs) · [Historical navigation](../../../test/instantflow_web/live/stage_board_live_test.exs) |
| Operational process, read-only viewer and separate families | The service viewer can open the case and cannot check it out. Historical service navigation preserves the pinned operation. Family searches exclude a second family's ticket and archived cases remain read-only. [Service viewer test](../../../test/instantflow_web/live/process_board_actions_live_test.exs) · [Operational navigation](../../../test/instantflow_web/live/pinned_operational_navigation_test.exs) · [Family board tests](../../../test/instantflow_web/live/participant_board_live_test.exs) |

The nine linked journey and domain suites passed 54 tests on the integrated implementation at `fc00daa` (seed 46421). Browser timings above apply to the original capture, independently of that test run.
