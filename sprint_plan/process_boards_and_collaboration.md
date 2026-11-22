# Per-process boards and live collaboration

[Sprint index](sprint_index.md) · In progress · 21 November 2026 · 6 of 8 milestones accepted (1–6)

A coordinator opens Compras, sees the purchase requests they may access, reviews one card, requests a correction with a reason, and sees the card move on both colleagues’ screens. A family correcting the request can tell what it has saved and recover from a concurrent edit. These are the two end-to-end journeys for this increment.

## Implementation checkpoint · 21 November 2026

The first increment covers staff editing notices, recovery of participant corrections, shared connection feedback, stage navigation on configured boards, mobile discovery, and creating a process from its name. Staff can inspect changes field by field and keep a colleague’s saved values. A participant with a pending correction must save or discard it before advancing. Older publications can be opened by pin from an authorized board. Published definitions and existing case URLs continue to work.

The three original regressions have focused tests. They exercise the consent to reapply before submitting a corrected answer, the single visible result for stage 12 in a 15-stage process, and clearing an unsuccessful staff search. Staff editing notices expire after 45 seconds without input. Participant pages keep the narrower audience projection and show the current permitted value during a conflict. [Participant regressions](../test/instantflow_web/live/participant_draft_live_test.exs) · [Board regressions](../test/instantflow_web/live/stage_board_live_test.exs) · [Discovery regressions](../test/instantflow_web/live/discovery_pagination_live_test.exs)

| Chromium measurement | Baseline, revision `790b632` | Working tree |
| --- | ---: | ---: |
| Catalog search, distance from top on 390 × 844 phone | 1,067 px | 395 px |
| First board card, distance from top on the same phone | 2,142 px | 740 px |
| Board read, SQL statements / rows | 24 / 66 | 24 / 66 |
| Decoded row size per read | 11,734 bytes | 11,733 bytes |
| Connected board reload p95, ten local samples | 584 ms | 183 ms |
| Save until both board tabs display the update, one sample | 351 ms | 219 ms |

Measurements used a staff identity, two observing tabs, a separate editing tab, 30 accessible processes, and 32 cases in the first stage. The stage picker starts at 499 px on the updated phone layout. Each connected reload ends when the card is rendered and two animation frames have elapsed. The timing samples include other local activity and are descriptive. SQL counts include the authorization and transaction work for the complete board read. Screenshots cover both themes at 390 × 844 and 1280 × 720, with focus and scroll recorded in the JSON. [Before data](../docs/evidence/process-boards/before.json) · [After data](../docs/evidence/process-boards/after.json) · [Before phone](../docs/evidence/process-boards/before-phone-light-board.png) · [After phone](../docs/evidence/process-boards/after-phone-light-board.png)

The integrated candidate passed `mix precommit` with 539 tests and zero failures (seed 700971), plus `mix assets.deploy`. Two staff browser sessions exercised the editing cue and conflict review. Two participant sessions exercised an interrupted edit, a peer save, recovery, explicit reapply, save and submission. A keyboard-only phone walkthrough reached the menu, selected a stage, opened its pinned diagram, and returned focus to the same stage. A failed initial channel connection also showed the offline status and blocked a server-bound form. The muted red outline and sticky status preserve access to the mobile menu. The broader release matrix still includes screen-reader and operator sessions. [Participant browser regression](../test/browser/participant_collaboration.cjs) · [Staff browser regression](../test/browser/input_debounce.cjs) · [Offline phone](../docs/evidence/process-boards/offline-phone-board.png)

To repeat the comparison, use a fresh `MIX_TEST_PARTITION=_input_*` database for each revision. Migrate the test database, build the assets and their compressed copies, then run `MIX_ENV=test mix run --no-start scripts/rehearse_process_board.exs` with `FLOW_CAPTURE_DIR` set to a temporary directory. Once it prints `UX_FIXTURE_READY`, run `node test/browser/process_board_capture.cjs FIXTURE_DIR OUTPUT_DIR after` with a compatible installed Playwright module and Chromium. The driver accepts `PLAYWRIGHT_MODULE` and `CHROMIUM_EXECUTABLE`. Use the same fixture and driver alongside the archived baseline with the label `before`. [Server fixture](../scripts/rehearse_process_board.exs) · [Browser driver](../test/browser/process_board_capture.cjs)

At this first checkpoint, the next increment covered processes with table-only or participant-only record access and finding a ticket across publications. See the board-access checkpoint below for its outcome. Publication-error links, the first-ticket handoff, order recovery and observed operator sessions were still open at that checkpoint. The checkboxes below track completed tasks independently from whole-milestone acceptance.

## Board access and ticket search · 21 November 2026

The process board now opens from existing authorized record views. Each publication prefers an authored board and can use a table, calendar or assignment view. Its columns and counts follow the chosen source. Search checks all authorized record views, so a ticket visible through a different view can still be found and opened at the right card page. Existing list bookmarks work, board-only installations have a Lista toggle, and operational workspaces expose a secondary board when record access permits it. An operator with access only to a historical ticket lands on its record board. Current resources and service controls require their own grants. [Pinned service navigation regression](../test/instantflow_web/live/pinned_operational_navigation_test.exs)

A family enters through its published participant page. Its board shows admitted tickets under their released stage names, or one **Meus registros** column when status is private. Its publication chooser includes authorized historical page names. Families can look up a ticket by number, return from its detail, and continue on the same board page. Archived participant tickets are read-only.

- The staff Chromium walkthrough used 27 historical tickets and a newer authored board. At 390 × 844, Tab and Enter reached search page two and card page three, opened the older ticket, and returned focus to its card. When a second account moved the focused ticket, focus landed on a board control. Run the board fixture with `FLOW_BOARD_SCENARIO=keyboard` and `FLOW_PROBE_PORT=0`, then run `node test/browser/process_board_keyboard.cjs FIXTURE_DIR`. [Keyboard regression](../test/browser/process_board_keyboard.cjs) · [Fixture](../scripts/rehearse_process_board.exs)
- Participant tests exercised two families, live revocation, hidden status, a renamed page and historical read-only access. In a history with 27 publications, 26 eligible versions occupied two chooser pages. The participant Chromium journey verified stage selection, ticket lookup, detail return and focus after another session moved the ticket. [Participant board tests](../test/instantflow_web/live/participant_board_live_test.exs) · [Browser regression](../test/browser/participant_collaboration.cjs)
- On the earlier 32-ticket fixture the default and explicitly named boards each issued 24 SQL statements, returned 66 rows and rendered ten cards. The previous checkpoint also measured 24 statements and 66 rows. Broader release performance and observed operator sessions remain Milestones 7 and 8. [Board read tests](../test/instantflow/workflow_runtime/stage_boards_test.exs) · [Search and permissions tests](../test/instantflow/workflow_runtime/process_board_search_test.exs)

Milestone 4 passed the integrated release asset build and `mix precommit` with 553 tests and zero failures (seed 345166). A final focused run covering navigation, participant boards and Unicode previews passed all eight tests after the bookmark update.

## Decisions on cards · 21 November 2026

The staff and participant boards now offer **Ações** on eligible tickets. Opening the panel reads the selected ticket and its published actions. A reviewer can approve, request a correction with a reason, or resubmit through the ticket’s return path. A destination shared by several actions requires an explicit choice. The same review opens from the keyboard, by touch, or by dropping a card onto an eligible stage. [Board guide](../docs/stage-boards.md#decisions-on-board-cards)

The runtime checks current permissions, ticket and section revisions, and workflow prerequisites at confirmation. An interrupted confirmation can be looked up using its original command receipt. The participant panel applies the published page’s field, status, and action permissions. A service checkout opens its authorized settlement page. [Staff actions](../lib/instantflow/workflow_runtime/board_actions.ex) · [Participant actions](../lib/instantflow/workflow_runtime/participant_pages.ex)

A participant regression delegates **Solicitar correção** to a verified reviewer. The test checks the reviewer and reason in history, the family’s ability to resubmit, and both boards’ return to the original stage. Separate regressions cover retiring a publication, revoking access while reviewing, changing a reviewed field and choosing between two actions with the same destination. [Participant regressions](../test/instantflow_web/live/participant_board_review_live_test.exs) · [Staff regressions](../test/instantflow_web/live/process_board_actions_live_test.exs)

The Chromium rehearsal uses independent requester, reviewer, second reviewer, and family accounts. It exercises a reasoned correction, resubmission, a competing review, drag cancellation, and approval with a deliberately lost acknowledgement. Reconnecting confirms the original approval. The case history recorded each decision once. The scoped staff board read used 24 SQL statements for one actionable card and 24 for ten in the same stage and publication, across three samples per size. To repeat it, use the board rehearsal setup above with `FLOW_BOARD_SCENARIO=actions`, then run `node test/browser/process_board_actions.cjs FIXTURE_DIR`. [Browser regression](../test/browser/process_board_actions.cjs) · [Fixture and query measurement](../scripts/rehearse_process_board.exs)

Milestone 5 passed the release asset build and `mix precommit` with 568 tests and zero failures (seed 245314). The browser rehearsal used Chromium touch emulation for the phone interactions.

## Product decisions

- **One board per process.** Each card is one ticket. Columns represent stages of the ticket’s published workflow. Make the board the primary record view and keep Lista accessible in one action. Respect explicit view links, saved navigation context, and operational entry points such as table service.
- **Every permitted ticket is findable.** Start on the current publication when accessible. Surface older publications containing accessible work and offer process-wide ticket search that opens the correct publication and stage. Keep counts labelled by publication. This design supports old and renamed stages without guessing that two stage keys mean the same thing.
- **The board is a working surface.** Review, approve, and return a ticket from its card. Clicking or using the keyboard is the baseline interaction. Dragging is a shortcut to the same decision. Commands with dedicated requirements, such as settlement, open their existing authorized operation with a route back to the board.
- **Editing, connectivity, and persistence are distinct.** “Ana está editando Orçamento”, “Ao vivo”, and “Alteração salva” each report a different fact. Presence is advisory. Each business action requires current authorization and server confirmation.
- **Customer-facing text is PT-BR.** The technical milestones use synthetic organizations. Observations from real operators and physical printer acceptance feed the existing customer roadmap. [Product scope](../design/01-product.md) · [Collaboration contract](../design/05-concurrency-ux.md) · [Customer roadmap](first_customer_roadmap.md)

## Delivery order

| Milestone | Depends on | Observable result |
| --- | --- | --- |
| 1. Reproduce the current journeys | Existing application | Repeatable failures, fixtures, and comparable measurements |
| 2. Protect drafts and show active editors | 1 | A colleague can avoid overlap and a participant can recover a correction |
| 3. Expose connection state and protect pending actions | 1, integrate with 2 | Interruption, reconciliation, and acknowledgement are distinguishable |
| 4. Make every authorized ticket findable on its process board | 1 | Late stages and older tickets are reachable from desktop and phone |
| 5. Execute approved workflow actions from cards | 2, 3, 4 | Two users can see one confirmed move, including a reasoned return |
| 6. Improve navigation, authoring, and first use | 1, integrate with 4 | A new author can publish and hand off a first ticket |
| 7. Verify the integrated release candidate | 2–6 | Correctness, accessibility, performance, and recovery evidence |
| 8. Observe independent use | 7 | A decision about remaining friction and pilot follow-up |

Milestones 2 and 4 are the first implementation priorities and can proceed independently after the baseline. Ship the click and keyboard card action before adding drag. Each milestone below can become a separately reviewed change.

## 1. Reproduce the current journeys

The [baseline and fixture inventory](../docs/evidence/process-boards/journey-baseline.md) ties each journey to a revision, role, measurement or maintained regression.

- [x] Promote the three temporary review checks into focused regression cases as their fixes land. Reproduce the participant’s two failed retries followed by submission of the previous answer, a stage-12 filter that reports one matching case but displays zero, and a staff search with zero matches that tells the user to create a model.
- [x] Extend existing fixtures with a 15-stage workflow, a branch, a correction loop, two actions with the same destination, 32 cards in one stage, and two publications with renamed or removed stages. Include a table-only process, an operational process, separate families, two organizations, an authorized reviewer, and a read-only viewer.
- [x] Capture before-state evidence at 390 × 844 and 1280 × 720, in both themes, with the focused element and scroll position recorded. Use the existing 30-process fixture for mobile discovery. Its review baseline placed search at 1,101 px and the first process link at 1,409 px.

**Exit evidence.** Record revision, fixture, role, steps, expected and actual result. Capture board read cost, refresh cost with two observers, and connected time to first usable card on the same fixture used for the final comparison. [Board tests](../test/instantflow_web/live/stage_board_live_test.exs) · [Participant journey](../test/instantflow_web/live/participant_live_test.exs) · [Benchmark methods](../docs/current-benchmark-report-2026-11-07.md)

## 2. Protect drafts and show active editors

- [x] Give participant fields visible pending, saving, acknowledged, and conflict states. Preserve the draft and its observed revisions while editing remains authorized. On a conflict, show the current permitted value beside the draft. Offer explicit discard or reapply followed by save. Check pending drafts in the transition handler as well as disabling the button.
- [x] Handle two edited fields in one section. Saving the first advances the section revision. Reconcile the second against what the user saw and preserve its input. For staff whole-form reapply, show differences per field, including a peer’s changes to fields the user left untouched. Show the complete proposed result before saving.
- [x] Reuse the staff case’s existing Phoenix Presence projection. Put an authorized, linked summary near the heading and a local cue at the relevant form. Publish after actual editing, update on section change, and clear activity on save, discard, departure, and inactivity. Handle two tabs and suppress duplicate notices. Keep heartbeat renewal tied to recent interaction. For participant pages, respect the narrower field and audience policy. Use a generic cue only where the existence of another editor may be disclosed.

**Exit evidence.** Two staff edit different sections successfully. In the same section, Bruno sees Ana’s activity and can preserve both intended changes after a race. A family with an unsaved correction cannot advance through either UI or LiveView event. It can compare, reapply, save, and then submit the exact value shown. Revocation clears protected drafts and notices. An idle tab stops claiming someone is editing. [Staff editor](../lib/instantflow/collaboration/editor.ex) · [Presence](../lib/instantflow/collaboration/presence.ex) · [Participant page](../lib/instantflow_web/live/participant_live.ex)

Two independent guardian accounts editing the same released field saw an anonymous warning in Chromium. The warning cleared after saving. LiveView coverage exercises different fields, separate participant pages, idle expiry and revoked access. The page rechecks the editor’s and viewer’s permissions before showing the field label. [Participant presence regressions](../test/instantflow_web/live/participant_presence_live_test.exs) · [Two-browser rehearsal](../test/browser/participant_collaboration.cjs)

## 3. Expose connection state and protect pending actions

- [x] Give live pages a shared, accessible connection indicator. Use a small purple “Ao vivo” in the header, a static red viewport outline and persistent “Sem conexão” during loss, and a neutral outline with “Conferindo alterações…” during reconciliation. Pair color with text and an icon. Preserve keyboard focus styling and announce state changes once.
- [x] Drive the indicator from LiveView connection events and acknowledged liveness. A quiet board remains healthy. Re-enable actions after the authorized refresh completes. Apply the same rule to staff, participants, board decisions, authoring, and order entry. Show saved status only on acknowledgement. On an uncertain result, reconcile the original command receipt before inviting a retry.

**Exit evidence.** Disconnect while typing, during approval, and immediately after a server commit. The tab preserves eligible input, reports uncertainty, and never submits a mutation on reconnect. Duplicate clicks and a lost acknowledgement produce one business effect. A permission change during the outage removes the affected controls before writes resume. [Connection hook](../assets/js/collaboration.js) · [Shared layout](../lib/instantflow_web/components/layouts.ex) · [Reconnect regressions](../test/instantflow_web/live/collaboration_live_test.exs)

Chromium withheld the real server reply for five detail submissions. Rejoining confirmed one family field save, one staff section save, one family submission and one staff correction. A correction submitted without its required reason remained unconfirmed and the ticket stayed in its stage. Each interaction sent one command. The focused suite passed 21 tests, including revoked directory references and receipt access after the participant relationship ended. The board, authoring and order rehearsals also interrupted a committed response on their respective surfaces. [Detail browser rehearsal](../test/browser/detail_receipts.cjs) · [Receipt access regressions](../test/instantflow_web/live/detail_receipt_live_test.exs)

## 4. Make every authorized ticket findable on its process board

- [x] Resolve board availability for each process with tickets, including installations whose existing publications declare only a table. Prefer the authored board. For compatible record views, derive a minimal stage presentation from the existing authorized record projection. Apply its audience, field masks, and row restrictions. Where access exists only through a declared participant page, use that page’s restricted projection. A process with no permitted record surface grants no card access. Cover old bookmarks, empty publications, historical-only access, and archived read-only cases. Keep published definitions immutable.
- [x] Expose a publication chooser with authorized historical work visible from the initial screen. Route a process-wide search match to the ticket’s actual pinned publication and stage. Page results and version discovery on the server. Preserve search, publication, stage, card page, and focus on return. Indicate when a filter narrows the visible total.
- [x] Fix stage filtering first. Selecting stage 12 must load its window and focus the column immediately. Add “Ir para etapa” with authorized counts. Show one selected stage as a vertical list on phones. Make empty and terminal stages reachable. Link a stage to its location in the authorized published flow so users can inspect branches and correction paths.
- [x] Make the ticket title the card link. Prioritize assignee, urgency, and one or two permitted configured details. Retain exact matching counts, card pagination, and a legible focus target when a live update moves or removes a card.

**Exit evidence.** From the process entry, a keyboard user finds a current ticket in stage 12, an older ticket whose stage was renamed, and a case beyond card page one. Search and counts exclude another family’s records. On mobile the stage selector and first useful board action are reachable in the initial viewport. Maintain the existing bounds of 10 rendered stages, 10 cards per stage, and 25 publication choices per page. [Board query](../lib/instantflow/workflow_runtime/stage_boards.ex) · [Existing board contract](../docs/stage-boards.md) · [Navigation context](../lib/instantflow_web/record_navigation.ex)

## 5. Execute workflow actions from cards

- [x] Add “Ações” to eligible cards. Load the authorized decision details on demand for the selected ticket. Show its current stage, action, destination, reviewable fields, and any required reason. Capture the ticket and readable section revisions the user actually reviewed. Use the existing participant command boundary for participant actions and the existing runtime for staff. Follow the specialized owner for operations such as checkout.
- [x] Submit an explicit transition identifier and stable command key. Recheck process, publication, current grants, assignment, guard conditions, required fields, and reviewed revisions on the server. Keep the card pending until acknowledgement. If a peer changed the case, show the fresh review and require a new decision. A permitted correction, cancellation, or rejection retains its reason and normal audit history.
- [x] Add drag as a shortcut after the action menu passes. Highlight only permitted destinations for the selected ticket. A drop opens the same review. If multiple actions reach a destination, require a choice. Keyboard and touch users complete every action from the menu. On cancellation, denial, or disconnection, restore focus to the source card when it is still accessible.

**Exit evidence.** Two independent sessions see an approved card move and both column counts update. A return asks for a reason and a later resubmission follows the pinned path. Race two reviewers, revoke permission while the panel is open, change a reviewed field, and retry after lost acknowledgement. Each result agrees with the case-detail workflow, including audit, receipts, and delivery effects. Benchmark board loads for per-card detail queries. [Runtime transitions](../lib/instantflow/workflow_runtime.ex) · [Staff case actions](../lib/instantflow_web/live/request_live.ex) · [Participant commands](../lib/instantflow/workflow_runtime/participant_pages.ex)

## 6. Improve navigation, authoring, and first use

- [x] Keep the organization and page purpose visible in a compact mobile header. Move long shortcut lists into a keyboard-operable menu. Give staff a direct path to authorized work, participants to “Minhas participações”, and authors to setup. Distinguish no search matches (“Limpar busca”), no assigned work, and an organization awaiting setup.
- [x] Let authors name a process first. Suggest a valid stable technical key, handle collisions, and retain an explicit override before creation. Link publication errors to the affected control. After publication offer “Abrir processo publicado” and, where authorized, a first-ticket action. Make the reviewer handoff clear even when the author cannot create or approve a ticket.
- [x] Give blocked actions a specific remedy when the viewer can see the missing field, document, or prerequisite. Use a neutral explanation for restricted conditions. Share PT-BR document, message, boolean, and date formatting across staff and family surfaces. Explain who acts after a file goes into quarantine.

**Exit evidence.** At the mobile baseline size with 30 processes, the organization, page purpose, and primary action or search fit in the first viewport. An author corrects a publication error and hands off a first ticket. A family can identify its document state and next step. [Home](../lib/instantflow_web/live/home_live.ex) · [Process discovery](../lib/instantflow_web/live/processes_live.ex) · [Model editor](../lib/instantflow_web/live/template_live.ex) · [Action errors](../lib/instantflow_web/runtime_errors.ex)

At 390 × 844, a keyboard user followed a publication error to its control and corrected the role binding. The browser lost the publication acknowledgement, rejoined and found the same immutable version. The author opened its first ticket and an independent reviewer completed it. The authoring regression run passed 56 tests. Separate staff and family regressions checked visible remedies and restricted prerequisites. [Publication rehearsal](../test/browser/authoring_publication.cjs) · [Authoring regressions](../test/instantflow_web/live/templates_live_test.exs)

## 7. Verify and release in increments

- [ ] Run focused LiveView regressions per milestone, real independent-connection races for mutations, and two actual browser sessions for presence, focus, drag, disconnect, and reconciliation. Cover desktop, phone width, keyboard only, touch, both themes, and screen-reader announcements. Run `mix precommit` and the asset build on the integrated candidate.
- [ ] Compare the Milestone 1 fixture and measurements on the same environment. Exercise empty, dense, historical, and permission-restricted boards. Record query counts, fetched rows/bytes, visible completion p95, and shared-record refresh work. Apply the repository’s applicable read budgets. Investigate regressions against the matching baseline before expanding rollout. [Existing performance evidence](../docs/current-benchmark-report-2026-11-07.md) · [Release gates](../docs/release-gates.md)
- [ ] Make board reading, card actions, and drag independently releasable. Rehearse reverting the new entry and action affordances to the existing list/detail routes while preserving acknowledged transitions, receipts, published definitions, and open ticket URLs. Freeze a revision with before/after evidence and the remaining defects.

**Exit evidence.** One scripted journey finds a late-stage case, identifies another editor, survives a connection interruption, and completes a permitted action exactly once. Repeat as a restricted viewer and after revocation. Engineering acceptance requires passing functional, access, accessibility, and performance checks.

## 8. Observe independent use and hand off pilot work

The unsent-order increment passed a two-session Chromium rehearsal. Reload offered the original operator a price and resource review. After explicit registration, a second session saw the order and the interrupted session recovered its receipt with one registration. A separate LiveView regression checked expiry, scope and changed prices. Human walkthroughs and the Windows/POS-80 print run await participants and equipment. [Order regression](../test/instantflow_web/live/order_draft_live_test.exs) · [Observation guide](../docs/evidence/process-boards/operator-walkthrough.md)

- [ ] Observe an administrator publishing and handing off a first case, two staff coordinating a correction from the board, and a family resolving a stale answer. Ask each person what was saved, who is editing, and what happens next. Record unassisted completion, wrong turns, unintended changes, and time to locate the case. Compare with Milestone 1 wherever the task and fixture match.
- [x] Restore a scoped, expiring unsent order after reload, recheck the operator, resource and current prices, and require explicit registration. Reconcile an interrupted registration using its original receipt.
- [ ] Exercise split kitchen tickets, cancelled print dialogs, reprints, and handoff on the actual Windows notebook and USB POS-80. [Pilot workflow](../docs/restaurant-pilot.md) · [Sprint 13 acceptance](sprint_13.md)

**Decision.** Record which tasks people completed independently and which required intervention. Prioritize any unintended submission, lost draft, misleading presence, or inaccessible card before broader use. Carry remaining onboarding, hardware, account recovery, and operational launch work into its named customer milestone. [Customer activation criteria](first_customer_roadmap.md)
