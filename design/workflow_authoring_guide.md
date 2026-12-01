# Workflow template authoring guide

This guide covers the implemented `format_version: "1.0"` contract. [Design index](index.md)

Give the AI the versioned schema, capability catalog and a valid example. Use the typed example for workflows that depend on field types. The server checks the structure against the supplied schema, then validates references, condition types and paths through the workflow. The AI drafts the definition. An administrator reviews the rules, permissions and paths before publishing. [JSON schema](../priv/templates/workflow-1.0.schema.json) · [Capability catalog](../priv/templates/capabilities-1.0.json) · [Simple example](examples/simple_approval.json) · [Typed example](examples/typed_approval.json)

## Information to gather

- The purpose of the process, who can submit a request and who makes each decision.
- The stages and the conditions for advancing, requesting corrections, rejecting, canceling and completing a request.
- The fields, their types, when each becomes required and which information is confidential.
- Who can read or edit each section and what external users can see.
- The rules for self-approval, budgets and changes after approval.
- The views and simulated actions the process needs.

Use fictional data. Keep student information, real documents, credentials and unnecessary internal data out of prompts sent to an AI service.

The administrator chooses the organization where the template will be installed. Use symbolic roles and references and omit real organization, user and resource IDs. Bind the symbols to local resources in the destination organization. Sharing a template creates an independent installation. Requests, student data, permissions and future updates stay in their respective organizations.

## Rules for the template

1. Produce declarative JSON for the requested version. Use only documented properties, types, operators and actions.
2. Give technical keys stable names and write display text in Brazilian Portuguese.
3. Declare symbolic roles for local mapping. A template cannot create users or global permissions or carry actual user identifiers.
4. Give each transition a source stage, a destination and authorized actors. Provide a valid path from every stage to a terminal stage.
5. Put confidential data in sections with explicit access rules. Specify reading, editing and approval privileges independently.
6. Use capabilities from the supplied catalog. Keep executable code, SQL, execution URLs, secrets and server instructions out of the definition.
7. Ask about missing business rules before generating the final JSON.
8. This version supports one active stage per request. Parallel approvals are outside its scope.
9. Explicitly label simulations of payments, messages and account creation.

## Reusable prompt

> Draft a declarative workflow template for InstantFlow. Follow the attached JSON schema and capability catalog for the specified version. Use the example as a structural reference. First identify ambiguous business rules and ask specific questions. After receiving the answers, produce one valid JSON object with no comments or executable code. Write display text in Brazilian Portuguese. Declare symbolic roles and leave access grants to the local administrator. Include the required correction and completion paths and separate confidential sections. Use only integrations and capabilities listed in the catalog. Process requirements: [describe the process here].

## Review before publication

Check who can approve, whether any path bypasses a mandatory review, who can read each section, when cancellations are allowed and how approved amounts can change. Review the local mappings. Exercise success, correction, rejection and access-denied scenarios with fictional data.

Import creates a draft. Passing structural validation still leaves business rules to review. Importing a definition does not execute actions, create users or grant access. Publication requires explicit action by the administrator after review.

## Format 1.0 contract

- Set `format_version: "1.0"`, `locale: "pt-BR"` and `capabilities: ["core"]`. Use `["core", "finance"]` for financial effects. Supply an author-controlled `template_version` in the form `1.0.0`. The server assigns the publication version separately.
- Include every required schema property, including `description`, `views`, `bindings`, `creation` and `assignment`. Additional properties are invalid.
- Technical keys must match `[a-z][a-z0-9_]{0,63}`. Field references use the form `section.field`. Keys are unique within each collection. Keep existing keys stable across revisions.
- `role_requirements` declares symbolic roles. `creation.roles` lists the roles that can open requests. Administrators create local roles and grant them by department under **Equipe e convites**, then select the local identities in the template editor. Exported definitions retain the symbolic roles. Each organization chooses its own mappings when importing.
- `bindings` declares symbols of type `department` and `budget`. `assignment.department_binding` refers to the department binding. Select actual departments and budget accounts locally, outside the JSON, using the mapping group for each type.
- Each section declares a `classification` of `internal` or `restricted`, its fields and its `access` rules. Each rule combines a role, `scope`, `read` and `edit_stages`. Explicit rules determine access even for a restricted section.
- Use at most one rule per role and scope in a section. Combine the editable stages in that rule. Within a transition, declare each action with a given type and behavior only once.
- The `requester` scope limits a rule to the requester. The `assigned_department` scope requires the mapped profile in the assigned department. Profiles held in other organizations do not apply.
- `guardian` requires an active, verified local relationship to the enrollment record. Names and email addresses cannot establish that relationship. The external portal has its own projection that excludes internal history. A `workflow_department` rule requires a symbolic `department_binding` bound to the matching local profile and department.
- A transition can declare a `department_binding` to transfer its queue to the destination department in the same transaction.
- Declare exactly one `initial` stage and at least one `terminal` stage. Every stage must be reachable and lead to a terminal stage. Terminal stages prohibit silent edits. Only `reopening` transitions can leave them.
- Every transition declares `actors`, `required_fields`, `require_reason`, `kind` and `actions`. The actor list must contain at least one entry. Other lists may be empty. Corrections, rejections, cancellations and reopenings require a reason. A `resubmission` must have a correction transition in the opposite direction.
- Use `disallow_requester: true` to exclude the requester from a transition. `finance_sensitive: true` also prevents requesters from approving their own financial requests, even when they hold multiple profiles. Set `history_visibility` to `participants` or `actors`.

## Types, conditions and effects

`short_text` accepts up to 200 characters and `long_text` up to 10,000. The `integer` type accepts safe integers from −9,007,199,254,740,991 to 9,007,199,254,740,991. The `money` type uses nonnegative integer cents and a three-letter uppercase `currency` such as `BRL`. Decimal amounts are invalid.

A `date` is an ISO date such as `2026-10-20`. A `datetime` is an ISO instant with an explicit offset such as `2026-10-20T14:00:00-03:00` or `2026-10-20T17:00:00Z`. Booleans use JSON `true` and `false`. Both `single_choice` and `multiple_choice` require unique `options`. A value is one option or a list of distinct options, respectively. Only these two types accept `options`, and only money accepts `currency`. Use `null` for a missing value. Each transition declares its required fields in `required_fields`.

A `guard` is a declarative condition tree. Use `present` with `field`. The operators `eq`, `gt`, `gte`, `lt` and `lte` take a `field` and a `value`. Use `in` with a list of compatible values, and `all` or `any` with `args`. Ordered comparisons accept integers, money, dates and instants. Conditions can be at most eight levels deep, with at most 20 arguments per group. For `delivery_succeeded`, set `kind` to a registered simulated action. [Typed example](examples/typed_approval.json)

The supported actions are `simulate_notification`, `simulate_provisioning` and `simulate_payment`. Each sets `behavior` to `success`, `fail_once` or `failure`. The durable queue delivers these simulations. Omit endpoints, credentials, code, SQL and Python. Python is planned as a separate extension and the current contract rejects it.

The original contract reserved `directory_reference` and rejected non-null values. The Sprint 11 field rules below describe support for declared internal selectors. An `attachment` accepts only the opaque key of a private file uploaded through an authorized context for the same organization, request, section and field. Keep real file keys out of templates. The server evaluates `attachment_ready` against the file’s release and validity. Files listed in `required_fields` must also be ready. The enrollment portal and private sections with named assignments support uploading and manually reviewing fictional documents. Real payments remain outside the contract.

## Named assignments and budgets

The `assigned_user` scope requires an `assignment_key` identifying a section with an `assignment` configuration. That configuration declares `managers` (authorized actors), `role`, `department_binding` and the `stages` that allow assignment. An operational assignment identifies an active person with the required profile and department in the same organization. Exports omit the assignment. Changes require the expected revision and a reason, create an audit record and revoke the previous assignee’s access. Revocation remains available after closure. New assignments require one of the configured stages. Use the advanced editor to configure the structure. Typed controls preserve its semantics. Never export personal IDs or follow-up notes.

With the `finance` capability, a transition can declare a `finance` effect. Set `operation` to `reserve`, `post`, `release`, `reverse` or `complete` and point `account_binding` to a `budget` binding. Reserve and post require a BRL `money` field in `amount_field`. Completion requires integer `quantity_field` and `received_field` references. Financial effects occur in the stage transaction, outside the integration queue. Reservations require a local financial profile and prohibit self-approval. Allocation and reversal require separate permissions. These audited effects do not transfer money or issue credit. The requisition and field trip templates and the financial operations documentation describe the demonstration limits.

## Views

Each entry in `views` has a `key`, `label`, `type` and `columns`. The supported types are `table`, `board`, `calendar` and `assignments`. Columns may refer to field keys or the special `stage` and `assigned_department` columns. The requests screen offers these views. The calendar is an agenda ordered by a readable date field and labeled with its stage. The assignment view shows the current department. Boards show authorized workflow counts. Each row uses the request’s pinned version and projects readable fields. Mapping a restricted column does not make it public.

## Import and review in the application

1. Open **Modelos de fluxo** as an administrator in the destination organization. Paste JSON or upload a `.json` file of up to 1 MiB.
2. Use a new key for an independent copy. To update an existing process, explicitly select the destination and use its matching key. A matching name is insufficient.
3. Correct structural errors, invalid references and broken paths. Duplicate JSON keys, unknown properties and unsupported versions are rejected. Limits are 20 levels of JSON nesting, 100 stages, 500 transitions and 300 fields in total.
4. Resolve role and department mappings in the destination organization. Every import starts without mappings, including updates to an existing process.
5. Compare the draft with its source version, review warnings about excessive privileges and check the role preview. The preview uses no real requests or people.
6. Publish explicitly. You can save an incomplete draft, but publication requires a complete one. Concurrent edits submitted against an old revision conflict. Compare and recover the values before reloading.
7. Review the content before exporting. The export includes the definition and a SHA-256 digest for verification and excludes actual mappings, grants, requests and attachments. The screen and the exported file identify drafts. Labels and rules may still reveal internal practices.

New requests use the latest published version. In-progress requests keep their original version. Importing into another organization creates an independent installation without synchronizing data or future updates.

## Operations contract v1

On the operations page panel, select the accepted payment methods and save before publishing. The `interface.operations` contract covers the recorded responsible person’s name, manual receipt of the full amount in BRL, cash, card and Pix, the current organization time zone and estimated product units consumed. Partial payments, reversals, deposits and inventory control are outside the contract.

Open service records use the published rules in effect when they were opened, with current permissions. New commands use `responsible_actor`. The old `waiter` input was retired. Historical columns preserve previously captured names. New operational publications require an explicit contract and closing transition. Historical versions classified by the operator are read-only. Retrieve their data without reactivating retired invitations, routes or effects.

## Fields and surfaces verified in Sprint 11

Check the support matrix before selecting fields for forms, views or messages. Internal and participant forms share the nine scalar types. Single-choice and yes/no fields allow “Não informado”. Empty text and empty multiple-choice lists are subject to the transition’s required-field rules. Money uses nonnegative integer cents in BRL. Instants require ISO 8601 with an explicit offset. [Field support and evidence matrix](../docs/sprint11-field-surface-checkpoint.md)

Directory references use the internal selector with a declared binding. Participant forms cannot edit them. Attachments use the document workflow with a declared policy, exact field selection and a fresh authorization check at download. Messages can select only scalar values. Attachments and local references are excluded. Filters and sorting exclude long text, multiple-choice values, files and references. Calendar sources must be dates or instants. Selecting a field does not grant access.

When a pinned version has multiple participant pages, any page the viewer can currently access may release the specific file it selects. The first page need not list every document. An inaccessible page cannot release its files. Selecting a field still requires permission to read its section. Internal access has its own explicit role and scope requirements. Revoking the relationship removes the recipient’s pages, files and messages. Revoking only a page role still leaves deliveries subject to their independent relationship check. [Participant release matrix](../docs/sprint11-participant-release-checkpoint.md)
