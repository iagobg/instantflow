# D04 rehearsal — 2026-10-24

Current dataset: [six isolated families](demo-family-isolation.md), two enrollments each.
The historical observations and screenshots below retain their original database.

Follow-up: the [final clean acceptance](demo-readiness-final-acceptance.md) now
passes on application commit a7a5e93, with the original demo preserved. The report
below retains the earlier rehearsal history and its then-open gates.

The independent builder proof and the four school examples were exercised in the
isolated local demo. The clock conflict observed during this rehearsal was
subsequently [remediated and verified](demo-clock-remediation.md) with configuration
changes, clean clock samples and 377 passing tests. This report preserves the
original observations below. Final clean-setup/presenter-script acceptance remains
separate from that clock fix. Setup and role details remain in [school-demo.md](school-demo.md).

## Changes prompted by the rehearsal

The builder can now move stages up/down before publication. The saved order feeds
the published definition, board and graph. Boundary/invalid moves do not save;
unsaved form edits are protected; stale editors retain the existing conflict path;
published versions remain immutable. Controls have stage-specific accessible names.

Publication now has an explicit in-app review/confirm/cancel step instead of a
native browser confirmation. The original browser click timed out before publication
was observed, and the user subsequently reported exhausted usage. The saved draft
was reopened after usage returned. No claim is made that the timeout proved a
browser defect. Publication still uses the existing authorization, validation and
optimistic revision checks. Canceling leaves the draft unpublished.

Successful form saves, transitions and simulated delivery retries clear obsolete
command-error feedback. The IT rehearsal exposed the old guard error remaining
visible after a successful retry and completion. The corrected UI was rechecked
on a second failed provisioning case, and regression coverage follows that recovery
through the same LiveView.

## Presenter walkthrough for an independent process

Use the isolated installation described in the [setup guide](school-demo.md). Sign in as `admin@escola.example`. If the database has already been used for a rehearsal, choose a new unpublished key to preserve the existing process and cases.

1. Open **Modelos de fluxo**. Choose **Formulário e aprovações**, enter the key `mostra_cultural_demo` and the name **Organização da mostra cultural**, then create the draft.
2. Under **Mapeamentos**, map **Solicitante** to **Professor**, **Responsável** to **Coordenação** and **Departamento responsável** to **Coordenação**. Save. These mappings use existing grants and leave people’s roles unchanged.
3. Under **Editar itens**, prepare a **Campo** in the **Solicitação** section. Use the key `activity_date`, the label **Data da atividade** and the type **Data**. Save.
4. Rename the initial stage **Proposta da mostra**. Add the stage `review` with the label **Revisão da Coordenação**. Leave both initial and final unchecked. Save pending edits, then use **Subir** to place the stage between the proposal and **Concluída**.
5. Edit the `complete` transition. Label it **Aprovar mostra**, set the source to **Revisão da Coordenação** and the destination to **Concluída**. Select **Responsável** as the role in the assigned department. Require the summary and date, and keep self-approval disabled.
6. Add a **Transição** with the key `submit` and label **Enviar proposta para revisão**. It takes the proposal to review, requires the summary and date, and uses the requester’s own **Solicitante** role. The requester submits and a separate actor approves.
7. Add a **Visualização** with the key `board`, label **Preparação por etapa** and type **Quadro por etapa**. Include the stage, date and summary columns. Review the roles, departments, stages and paths. Select **Publicar versão revisada**, then **Confirmar publicação**.
8. Sign out, then sign in as `docente@escola.example`. Open the new process and select **Iniciar registro**. Enter **Oficina fictícia de histórias e desenhos** as the summary and **18/11/2026** as the date. Save, wait for confirmation and submit for review. Verify that the requester cannot select **Aprovar mostra**. Open the flow pinned to this version to explain the path.
9. Sign back in as the administrator. Select **Preparação por etapa** and **Filtrar**. Open the card in a separate tab, approve the event and watch the connected board move the case to **Concluída**. Inspect its pinned flow and the accessible list of stages and connections.

This proof used only the typed builder controls for configuration: no JSON editing,
fixture injection or direct database edits. The resulting process is local workflow
#5, published v1; case #42 was created by the teacher, submitted at revision 3 and
approved by the presenter at revision 4. Its board has proposal/review/completed in
that order and an authorized summary/date. Another connected tab received the
completion update. Reloading retained session/access and loaded the normal default
table; selecting the board again showed the completed case. Flow stage selection
and keyboard Tab navigation were exercised. The longer label/scrolling checks from
[D02](demo-flow-visual-rehearsal.md) and [D03](stage-boards.md) remain separate evidence.

![Completed independent board](evidence/demo-readiness/d04-builder-completed-board.png)

## Presenter walkthrough for the four school examples

1. As the administrator, open purchasing. Inspect the return history for **Tecidos**, edit its justification, save and wait for **Formulário salvo**. Open the flow and board. Compare this with the teacher’s view, which shows only their own purchase. In the independent demonstration, the teacher can create proposals and a separate reviewer approves them.
2. As `familia@escola.example`, select **Abrir processos → Abrir participação** to reach **Matrícula de estudantes · Família** through the participant entry. Open an enrollment in **Correção**, edit **Ano/série**, save using that field’s button, and resubmit. Academic assessment, payment and internal IT identity are hidden. Delivery is simulated.
3. As `ti@escola.example`, open an enrollment with failed provisioning. Only minimal identity information appears. Attempt to complete it to see the blocking condition. Select **Tentar novamente**, wait for the second attempt to succeed, then complete the enrollment. The earlier error should disappear. If earlier rehearsals used up the failed cases, inspect historical cases or follow the guide’s explicit reset procedure for the disposable demo. Rerunning setup preserves completed actions.
4. As `direcao@escola.example`, open a trip in **Análise de segurança**. Check its fictional date, itinerary, risks and transport. Mark the safety measures **Sim**, save, and wait for confirmation before approving. Approval uses the synthetic budget.
5. The confidential example is optional. The dean sees three incidents and can inspect triage and communication. Private notes are hidden. As `orientacao@escola.example`, open **Acompanhamento** for one of the two assigned cases and inspect the notes. Discipline and communication are hidden. As the administrator, verify that the incident list is empty. Keep private notes out of curated messages.

Browser observations and mutations in this run:

| Example | Result |
|---|---|
| Purchasing #7 | Existing return history and prior note retained; justification appended with a D04 rehearsal note; revision 6, still draft |
| Enrollment #34 | Family changed school year to a fictional correction and resubmitted; now documents |
| Enrollment #39 | IT completion initially rejected; simulated retry succeeded on attempt 2; completed at revision 14 |
| Enrollment #40 | Repeated guard/retry/completion after stale-feedback fix; no obsolete error after success; completed at revision 14 |
| Trip #25 | Director saved safety confirmation then approved; revision 9, complete |
| Incident #28 | Director and assigned counselor projections inspected; no incident mutation |
| Independent #42 | Teacher created/submitted; separate reviewer approved; connected board refreshed |

The first immediate trip save did not yield a confirmed save before approval was
attempted; approval stayed disabled while the local draft was dirty. The settled
form was saved and confirmed before advancing. The script therefore explicitly
waits for save feedback. This run does not establish a root cause for that timing
observation or claim it never recurs.

All login switches used the existing local synthetic password without printing or
committing it. Historical enrollment v1 remains intact. The local demo now contains
42 cases, including 12 historical enrollments and the independent case. Initial
fixture counts in the D01 inventory intentionally describe pre-rehearsal state.

## Evidence and validation

- [Teacher submission and unavailable approval](evidence/demo-readiness/d04-builder-requester-submitted.png)
- [Pinned independent flow](evidence/demo-readiness/d04-builder-pinned-flow.png)
- [Family resubmission](evidence/demo-readiness/d04-family-resubmitted.png)
- [Minimal IT identity and clean completion feedback](evidence/demo-readiness/d04-it-completed.png)
- [Director fields](evidence/demo-readiness/d04-director-fields.png)
- [Counselor fields](evidence/demo-readiness/d04-counselor-fields.png)
- [Approved trip](evidence/demo-readiness/d04-trip-approved.png)
- [Saved purchase correction](evidence/demo-readiness/d04-purchase-correction.png)

The affected builder/view suite passed 11 tests (seed 590195). The guarded retry
and field-surface suite passed 22 tests (seed 865528; 585 token-age checks, zero
invalid results). The final builder suite passed 10 tests (seed 541978), including
unsaved-edit protection and invalid moves. Final instrumented mix precommit passed
377 tests with zero failures (seed 865528; 162.9 seconds), with 1194 token-age checks,
zero invalid results and largest future delta 0 ms. The earlier full-run failure
and independent backward-clock observation remain release blockers despite that pass.
The UI asset build and git diff --check passed. Existing migration-redefinition
warnings remain unchanged. Compact evidence is in
[d04-validation.txt](evidence/demo-readiness/d04-validation.txt).

## Open clock gate

A full instrumented precommit run failed one of 376 tests in
Sprint11FieldSurfaceMatrixTest: token age validation rejected a timestamp **403 ms
in the future**. The same failure shape had already been diagnosed in D03.
A subsequent 30-second read-only preflight recorded 15,001 samples, one backward
OS-time read, and a maximum wall/monotonic interval discrepancy of **409,039 μs**.
This is direct evidence outside session validation; it does not identify the
ultimate cause. WSL reports kernel 6.18.54.1-microsoft-standard-WSL2, current
clocksource tsc, and NTP synchronized. Kernel logs show the switch to tsc at
boot; this alone does not prove that clocksource caused the regression.

Run the bounded check before a presentation:

~~~sh
elixir scripts/check_demo_clock.exs 30
~~~

It exits 1 if any backward OS-time read or interval discrepancy above 50 ms is
observed. It does not modify clocks, kernel settings, token validation or credentials.
A passing sample only describes that interval. OS/host clock stability must be
resolved and independently rechecked before declaring the demo ready. No token
backdating, validation weakening, dependency patches or OS clock changes were used.


### Windows / WSL verification follow-up

The [read-only host/guest comparison](demo-clock-verification.md) independently
confirmed two WSL backward reads during a 60-second sample while Windows had none.
The largest guest wall/monotonic discrepancy was 546.898 ms. Hyper-V implicit sync
and Ubuntu NTP sync are both active, matching Canonical's documented conflict.
The exact causal mechanism has not been isolated through a service-change test;
the clock gate remains open and no OS settings were changed.


### Applied clock remediation

With the user's explicit authorization, Windows Time was enabled, started and
synchronized, and Ubuntu's competing systemd-timesyncd service was disabled/stopped.
Hyper-V implicit synchronization remains enabled. Two consecutive 60-second guest
samples had zero backward reads (maximum discrepancies 86 μs and 8 μs), and the
full instrumented suite passed 377 tests. See [settings, rollback and limits](demo-clock-remediation.md).
The demonstrated conflict is fixed in the current environment; no restart/resume
was forced, and final D04 clean-replay acceptance is not inferred from test counts.
