# Escola Horizonte demo setup

The D01 setup installs 12 fictional enrollments, eight purchases, six trips and three incidents. D01–D04 passed on a clean installation. The rehearsal covered building an independent process through the interface, permissions, the published flow, the stage board, keyboard use, long labels and session stability. [Final acceptance](demo-readiness-final-acceptance.md)

The recorded demo installation used [127.0.0.1:4002](http://127.0.0.1:4002) with six separate family accounts and two enrollments per account. It used local PostgreSQL port 55434. The earlier accepted installation on port 55433 was preserved with its server stopped, and the old demo server on port 4001 was also stopped. The independently built process remained in the earlier database. The new installation started with the four school examples. Local credentials were shared privately. Acceptance covered local use with fictional data and simulated integrations. [Family isolation](demo-family-isolation.md) · [Presenter walkthrough](demo-readiness-rehearsal.md) · [Clock report](demo-clock-remediation.md)

## Prepare and start the demo

Use the runtime pinned in `.tool-versions`, the installed dependencies and local PostgreSQL 16 as described in the README. Supply operator and runtime credentials through environment variables. Keep credentials out of Git. On an existing cluster, retain the current password for the `instantflow_runtime` role.

From the project root, in Bash:

~~~sh
export MIX_ENV=dev
export PGHOST=localhost
export PGPORT=55434
export INSTANTFLOW_DEMO_DATABASE=instantflow_demo
# Clear operator targets left over from other work in this shell.
unset OPERATOR_DATABASE_URL MIGRATION_DATABASE
# Enter a fictional password of 12 to 128 characters. Input is hidden.
read -r -s -p 'Local password for new demo accounts: ' DEMO_PASSWORD
export DEMO_PASSWORD
mix instantflow.demo.setup --database instantflow_demo
PORT=4002 mix phx.server
~~~

Open the [local demo](http://127.0.0.1:4002). The separate port allows an existing development server to keep running. Keep the database selector exported in the server shell so both connections use `instantflow_demo`. Without it, the development configuration uses `instantflow_dev`.

**On a new cluster only**, provision the runtime login before the first setup:

~~~sh
mix ecto.create -r Instantflow.OperatorRepo
mix ecto.migrate -r Instantflow.OperatorRepo
mix instantflow.db_roles
~~~

Use the same demo environment variables for these commands. The last command sets the password for a cluster-wide role. Changing it on an existing cluster can affect other databases. Normal demo setup preserves that role.

Setup requires the `dev` environment, explicit selection of `instantflow_demo`, and both connections on the same local host and port. It rejects production, an omitted or different database name, an operator URL, an alternate socket, or mismatched destinations. It skips the legacy seeds and preserves existing work databases.

## Accounts and access

All 13 accounts use the password entered at first installation. Subsequent runs preserve existing passwords.

| Account | Local role and explicit grants | What to demonstrate |
|---|---|---|
| admin@escola.example | Administrator. `teacher` and `head` in Coordenação, `finance` and `finance_allocator` in Financeiro, `operations` in Operações, `admissions` in Secretaria, `it` in TI | Sees purchases, trips and enrollments. Creates processes and carries out authorized steps on other users’ requests. |
| docente@escola.example | Staff, `teacher` in Coordenação | Sees only their notebook requisition. Edits and submits it. Approval and budget reservation require another actor. |
| compras@escola.example | Staff, `teacher` in Coordenação | Requests six purchases and the trips, and reports the incidents. Cannot approve or reserve funds. |
| secretaria@escola.example | Staff, `admissions` in Secretaria | Creates enrollments, verifies the family, reviews documents and requests corrections. |
| ti@escola.example | Staff, `it` in TI | Sees minimal identity information, inspects a simulated failure and retries provisioning. |
| familia@escola.example | External participant, students 01 and 05 | Edits these enrollments at permitted stages. Verified contact for the incident in triage. |
| familia.santos@escola.example | External participant, students 02 and 06 | Opens these enrollments and receives the dean’s message when the follow-up incident reaches successful delivery. |
| familia.costa@escola.example | External participant, students 03 and 07 | Opens these enrollments and can already read the closed incident’s resolution message. |
| familia.lima@escola.example | External participant, students 04 and 08 | Only these two enrollments |
| familia.rocha@escola.example | External participant, students 09 and 10 | Only these two enrollments |
| familia.alves@escola.example | External participant, students 11 and 12 | Only these two enrollments |
| direcao@escola.example | Staff, `dean` in Direção | Approves trip safety, handles incidents, assigns a counselor, verifies the family contact and releases the resolution message. |
| orientacao@escola.example | Staff, `counselor` in Orientação | Sees the report and private notes on the two assigned cases. Discipline and communication are hidden. |

Separation of duties also applies to administrators. A requester cannot reserve funds or confirm payment on their own request. The presenter has none of the `dean`, `counselor` or `finance_reverser` grants and cannot discover the three incidents. The dean cannot read private counseling notes. All identities and references are fictional. Payment, delivery and provisioning are simulated.

## Initial inventory and purchasing walkthrough

The setup command prints JSON containing the database, primary version, all preserved versions, counts by stage and available roles. The initial purchasing publication is v1. Stage labels below match the board.

| Stage | Cases | Example |
|---|---:|---|
| Solicitada | 2 | Notebooks and fabric returned for review |
| Aprovação da área | 1 | Books |
| Aprovação financeira | 1 | Paint |
| Compra | 1 | Logic games |
| Recebimento | 1 | Seeds, with a partial receipt of two units |
| Concluída | 1 | Maps |
| Cancelada | 1 | Folders |

The fictional allocation is R$ 10.000,00. Each case has a title, justification, quantity, value and department assignment. The published template has no deadline or urgency fields, documents or external integrations. Orders and receipts are simulated.

1. Sign in as the administrator. Open **Processos → Requisição de materiais e bens → Quadro de Acompanhamento**.
2. Open the paint requisition and select **Reservar orçamento**. The ticket moves to **Compra**.
3. Open the fabric requisition. Its history shows a return from **Aprovação da área** to **Solicitada**. Edit the justification and resubmit it for review.
4. Sign in as the teacher in another session. Only the notebook requisition appears. Submit it. The teacher cannot approve, reserve funds or discover the other purchases.
5. Return to the administrator’s session to see the update. This preliminary walkthrough exercised the D03 board. D04 covered full visual acceptance.

### Build purchasing approvals from a blank form

In **Criar um processo**, start with a form. Add the requested amount as a BRL money field and the ordered and received quantities as separate integer fields. Create the review, purchasing and receiving stages, roles and department bindings. Under **Formulário e regras do processo**, choose **Adicionar vínculo de orçamento**. Save the binding, then select its local account under **Pessoas e permissões**. The school demo uses a funded account in Financeiro.

In the transition editor, choose the approving role and the department that receives the ticket after each decision. To match the demo, require a description, justification, amount and quantity at submission. Choose **Todos os campos selecionados maiores que zero** for the amount and quantity. Coordination approves the request and routes it to Financeiro.

| Transition | Choice under **Orçamento da transição** | Inputs and authority |
| --- | --- | --- |
| Financial approval → purchase | **Reservar saldo** | Select the budget and the BRL amount. The approver holds the finance grant in the account’s department. The requester cannot reserve their own funds. Route the ticket to Operações. |
| Purchase → receiving | **Registrar despesa da reserva** | Operações confirms the order reference. Use the same budget and amount field as the reservation. |
| Receiving → completed | **Conferir recebimento** | Select the same budget and the two quantity fields. Full receipt is required. |
| Cancel or return for renewed review before posting | **Liberar reserva** | Require a reason. On a return to the initial stage, select the sections to clear under **Invalidação explícita nesta transição** and route back to Coordenação. |
| Reverse a posted purchase | **Estornar despesa** | Select the reverser role in Financeiro under **Papéis autorizados em um departamento fixo**. Map it to the local reversal grant. The reversal requires a reason and a different person from the requester. |

Funding is a separate operation. An authorized allocator can fund a new local account before the first reservation. To check the workflow, follow an approved purchase through posting and receipt, then compare the reserved, spent and available balances after a cancellation or reversal.

## Enrollments, trips and incidents (D01)

| Process | Initial distribution in the primary publication |
|---|---|
| Enrollments (12) | 2 draft, 2 document review, 1 correction, 2 academic review, 2 payment, 2 provisioning, 1 completed |
| Trips (6) | 1 each in proposal, academic review, financial review, transport, safety and approved |
| Incidents (3) | 1 in triage, 1 in follow-up, 1 closed |

Each enrollment contains a fictional name, school year, verified family and harmless private PDF. The admissions office has reviewed seven documents. The rest await review. Two provisionings have simulated failures so IT can demonstrate **Tentar novamente**. The completed enrollment records a failure, retry and success before completion. Academic assessment is internal.

Documents expire after 30 days. Rerunning setup preserves their original expiry. Prepare another isolated installation for a rehearsal after expiry. Setup rejects databases using the old shared family relationship and preserves relationships people have already edited. Keep the old database and use a new cluster for the six-family distribution.

1. As the administrator, open **Matrícula de estudantes** and select **Quadro de Acompanhamento**. Use **Filtrar** to apply record filters. Compare the board with the published flow. Open the completed enrollment and inspect the simulated history. The admissions office created the cases, so the presenter can confirm payment without violating separation of duties.
2. To rehearse a correction on a disposable demo, sign in as **Secretaria** and open **Ações** on student 03’s card in **Verificação de documentos**. Select **Solicitar correção**. In **Orientação para a família**, ask the family to change **Ano/série** to **7º ano**. Enter the internal decision reason separately and confirm.
3. In a second browser session, sign in as the Costa family and open the same ticket on **Família**. Read **O que corrigir**, edit **Ano/série** and choose **Salvar**. The saved notice appears while the ticket is still in **Correção**. Choose **Reenviar matrícula** to return it to Secretaria. The family sees a confirmation and the staff board shows the updated year under **Verificação de documentos**.
4. The Oliveira family also has a seeded correction on a fresh installation. Older corrections with no family-facing instruction direct the family to Secretaria. Internal reasons stay private.
5. As the administrator, open **Aprovação de passeios** and inspect the fictional destinations, dates, itineraries, risks and transport details. The calendar uses dates in November 2026. Safety approval requires the **Direção** account. The budget uses the same synthetic fund as purchasing.
6. To demonstrate incident delivery, sign in as **Direção** and open the incident in follow-up. Save the internal resolution and **Mensagem para a família**, then confirm **Preparar comunicado à família**. Under **Comunicado de resolução**, select the verified Santos contact and choose **Liberar conteúdo selecionado**. The simulated delivery fails on its first attempt. Choose **Tentar novamente**, refresh the record and acknowledge any change shown. Once delivery succeeds, choose **Encerrar ocorrência**.
7. Sign in as the Santos family and open **Processos → Caixas de mensagens → Registro de ocorrências**. The inbox shows the released text. The counselor’s notes and the dean’s internal resolution stay in the staff record. Switch to the Alves family to verify that this inbox is absent. For a shorter demonstration, use the Costa account to show the already-delivered example on a fresh installation.

Setup preserves edited cases, passwords, documents, attempts and earlier versions. When it replaces a retired publication with a new primary version, existing cases keep their original pins. The enrollment card upgrade accepts only the known previous publication with matching bindings. It publishes a version whose board shows the name and school year. Setup also recognizes the original incident publication with its original local mappings and publishes the family-inbox version for new cases. Historical incidents retain their original delivery rules. Setup creates the verified contacts and inbox examples on the new version. Other differences cause an explicit failure. The inventory reports counts by publication.

## Build a family correction loop from a blank process

1. In **Criar um processo**, start with a form. Name the review stage and add the fields you need. Put the editable school year, read-only protocol and private staff assessment in separate sections. Sharing applies to every field in a section.
2. Open **Devolução para correção**. Choose the review stage, reviewer role and department. Choose **Criar etapa de correção** and **Criar papel de responsável familiar** to create them with the handoff. The suggested relationship key works as supplied.
3. Set the school year to **Leitura e correção**, the protocol to **Somente leitura** and the staff assessment to **Não compartilhar**. Compare **Equipe de revisão** and **Família com vínculo verificado** in the preview. Save the handoff.
4. In **Pessoas e permissões**, map the review department to Secretaria, the reviewer role to its admissions staff and the family role to the local external-participant profile. Complete the requester mapping and publish. Add a board view before publication if staff will request corrections from cards.
5. On a new ticket, Secretaria links and verifies the family. Request a correction with a public instruction and an internal reason. Sign in as the linked family, save an edit and check that the ticket stays in correction. Reopen it as Secretaria after the family uses **Reenviar para revisão**.

## Build private incident follow-up from a blank process

1. Start a form in **Criar um processo**. Add roles for the reporting teacher, dean and counselor, department bindings for Direção and Orientação, and stages for triage and follow-up. Enable ticket creation for the teacher. Keep the incident report and the counseling notes in separate sections so you can give them different permissions.
2. Under **Formulário e regras do processo**, choose **Adicionar seção privativa por responsável**. Name the section **Acompanhamento**. Give the dean in Direção permission to assign the case. For the eligible person, choose the counselor role and Orientação. Allow assignment and reassignment during triage and follow-up. Keep **Reservar esta seção à pessoa atribuída** selected and allow edits during follow-up. Save the section and add a long-text field for notes.
3. To let the counselor read the original report, add a permission to the report section. Choose the counselor role, **Pessoa atribuída**, and the **Acompanhamento** section as the source of the assignment. Enable reading and leave the edit stages empty. For private supporting documents, add an attachment to **Acompanhamento**, select **Pessoa atribuída a uma seção** as its reviewer, and select **Acompanhamento**.
4. Under **Pessoas e permissões**, map the roles and departments to their local equivalents and publish. Open a new incident as the reporting teacher, then open it in triage as the dean and select a named counselor. Only the assigned counselor can read the follow-up section. The dean can change the assignment without seeing those notes.
5. During follow-up, save a note as the counselor, then reassign the case to another eligible counselor. The new counselor can read the saved note. The former counselor loses access even in an already-open ticket. If the original counselor uploaded a private document, the new counselor can independently review it.

## Build the field trip calendar, approvals and reservation from a blank process

1. In **Criar um processo**, start with a form. Give the requester a proposal section with a description, educational justification, participant count, BRL amount, trip date, destination, itinerary and risks. Use **Data** for the trip date. Add a transport section with a booking reference and a safety section with a **Sim/não** field for the verified safety measures. Allow Operações to edit the transport section during transport planning and Direção to edit the safety section during safety review.
2. Create the proposal, academic review, financial review, transport, safety, approved and cancelled stages. Require the proposal fields on submission. Under **Condição para avançar**, choose **Todos os campos selecionados maiores que zero** and select the participant count and amount. Route submission to Coordenação and academic approval to Financeiro.
3. Choose **Adicionar vínculo de orçamento**. In **Pessoas e permissões**, map the departments, roles and funded BRL account. Select the same local account used by purchasing to reproduce the shared school budget. On the financial approval transition, select the finance role in the assigned department, **Reservar saldo**, the budget binding and the proposal amount. Route the ticket to Operações. Require the booking reference before sending it to Direção.
4. On the safety approval transition, select the safety role in the assigned department and require its confirmation field. Choose **Resposta Sim/Não**, select that field, and set **Resposta exigida para avançar** to **Sim**. On the same transition choose **Registrar despesa da reserva**, using the same budget and amount. For a return to proposal, require a reason, release the reservation and clear the transport and safety sections. Cancellation also releases the hold. Reversing a posted trip uses a separate **Estornar despesa** transition requiring a reason and an authorized reverser in Financeiro.
5. Under **Formulário e regras do processo**, choose **Adicionar calendário**. Set **Data de referência do calendário** to the trip date and select date, stage and destination as the columns. Use **Subir** and **Descer** under **Ordem das colunas** to arrange them before saving. Leave visibility at its default to use each participant’s ticket permissions. The school calendar uses the default record ordering. To make your own calendar chronological, select the trip date under **Ordenar por** and choose **Crescente**.
6. Publish and open a proposed trip from the calendar. Check the balances before and after reservation. At safety review, an unanswered or negative confirmation keeps the trip in review and the money reserved. An affirmative confirmation lets Direção approve the trip and post the expense. The calendar then shows the same destination and date in **Aprovado**.

## Stage board (D03)

In the process, select **Gargalos por etapa** under **Visualização** and click **Filtrar**. The board shows the selected publication, including empty stages and authorized column totals. Each column has up to ten cards per page. Processes with more than ten stages also paginate the stages. Scroll horizontally or use the keyboard to reach the final stages. Ctrl+click a card to keep the board connected while acting on the case in another tab.

In the D03 rehearsal, case #2 (**Livros**) moved from **Aprovação da área** to **Aprovação financeira**. The other D02 changes were preserved. A full test reproduced the intermittent session failure, which was still open for D04 at that point. The diagnostic captured a rejected token timestamp 2,907 ms ahead of the verifier’s clock. Local clock stability was still unresolved. Earlier failures without traces could have other causes. [D03 rehearsal, screenshots and limits](stage-boards.md)

## Published flow (D02)

1. From the process, select **Fluxo do Processo**. The heading shows the version and publication date. Open **Detalhes da publicação** for its context. The overview follows new publications and preserves the selected highlight filter.
2. On a wide screen, the map opens with the whole workflow in view. On a phone, **Etapas** opens a readable list. Choose **Mapa** to see how the stages connect. Select a stage in either view or under **Inspecionar etapa** to inspect it. The inspector names each incoming and outgoing connection. Select a neighboring stage there to follow the route. **Lista de etapas e conexões** gives full names, destinations and initial/final markers in text.
3. Open a case and select **Ver fluxo desta versão**. This opens the version pinned to the case, even if there is a newer publication or an edited draft. The diagram and list identify its current stage. When another user makes a transition or correction, the runtime’s existing invalidation mechanism updates that indication.
4. Use **Voltar ao registro** or **Voltar aos casos**. Administrators can open the flow models from **Detalhes da publicação**. Staff can inspect the flow with read access.

The routes are `/o/horizonte/processos/ID/fluxo` and `/o/horizonte/processos/ID/registros/CASO/fluxo`. The overview resolves the current publication and the case resolves its own version pin. Neither accepts an arbitrary version ID. The page identifies historical and archived versions.

The diagram receives only names, keys, connection types and initial/final markers. Local bindings, form values, effect configuration and guards remain private. Connections whose history is restricted to their actors are omitted from the overview. On a case, the existing history policy determines which connections appear. The record page checks permission for each action. Participant page access grants no alternate route to an internal diagram. When access is revoked, invalidation and revalidation clear an open diagram.

The 1280 × 720 visual rehearsal checked navigation, keyboard selection and scrolling, updates in another tab, permitted edits, a restricted account and the access-denied state. A hook adjustment centered the current stage when opening a case diagram. The browser approval service’s earlier limitation did not recur. [D02 visual rehearsal](demo-flow-visual-rehearsal.md)

The rehearsal left case #3 in **Compra** and updated the justification on case #7. It also created unpublished draft #1 to test long labels. The published version remained v1. Setup preserves these changes. The inventory above describes a clean installation. The rehearsal report records final counts, screenshots and the visual checks that were still open for D03/D04.

At the D02 checkpoint, the focused flow/editor suite passed 20 tests (seed 830214). `mix assets.build` and `git diff --check` passed. `mix precommit` passed 360 tests (seed 636776). Implementation started at D01 commit `29156a4`. Some D01 scenarios were still pending then. D03 was implemented and rehearsed separately, and D04 was still open.

## Repeat, preserve or reset the demo

Run the same setup to create any missing cases. Each case and its initial history share a transaction with a fixed per-version key. If one step fails, the entire transaction for that case fails explicitly. Rerunning setup preserves existing cases, including any changes the presenter made. Budget allocation also uses an idempotency key. Setup restores the expected grants and leaves revoked or inactive accounts disabled.

If an active publication differs from the fixture, setup stops for review. Retired publications remain intact. A new supported version and its cases become the primary scenario. The inventory distinguishes earlier versions.

**To discard all contents of `instantflow_demo` and restore the initial scenario**, stop the demo server and run:

~~~sh
mix instantflow.demo.setup --reset --database instantflow_demo
~~~

Reset requires an explicit `instantflow_demo` target. It removes edits, new processes and accounts created in the demo, and preserves the development and test databases. Do not use `mix ecto.reset` for this walkthrough.

## Checkpoint evidence

On 2026-10-23, a clean creation of `instantflow_demo`, migrations and two setup runs succeeded. Both runs reported eight cases, one publication and the same seven stages. The local cluster used its previously provisioned runtime login. No existing database was reset and the cluster role password was preserved.

At that checkpoint, `mix precommit` passed 350 tests (seed 487092). The four new tests also passed in isolation. The CLI rejected `--reset --database instantflow_dev` before invoking any Ecto task. `git diff --check` passed. The isolated server on port 4001 returned HTTP 200 for the sign-in page. The browser was directed there for inspection. Authenticated visual testing was still pending.

Tests in `test/instantflow/demo` cover rejected destinations, invalid passwords, authorized counts, populated proposals, permitted and denied transitions, returns for review, reruns after presenter actions, password preservation, financial effects without replay, and preservation of retired versions. Full interface verification was outside this checkpoint.

## Navigation and collaboration after the redesign

**Lista**, **Quadro de Acompanhamento**, **Atribuições** and **Fluxo do Processo** appear above the records. **Calendário** appears when configured. **Iniciar registro** is a separate action. Return links from records and flows preserve the originating view, filters, publication and pagination.

In the flow, **Limpar seleção** clears the selection and fits the full diagram. **Ajustar à tela** fits the diagram while keeping the inspected stage and its connections available. **Voltar à etapa atual** appears on a record’s flow. Inspecting another stage leaves the record at its current stage. The text view includes all connections, including correction paths.

**Próxima ação** takes the user to the confirmation controls. Drafts and conflicts link to their forms. Compare values before reapplying or discarding a draft. Reapplying keeps the whole draft without an automatic field-by-field merge. Reconnecting neither saves nor repeats an action. Closing a tab discards these record drafts.

The existing publication calls its initial stage **Solicitada** and uses the key `draft`. **Enviar para análise** submits a proposal. Keep that publication in place during the presentation. [Redesign acceptance, limitations and candidate revision](ui-redesign-acceptance.md)
