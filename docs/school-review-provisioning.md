# Provision the school review demonstration

This fixture accompanies the Portuguese [recording and assessor guide](presentation/roteiro-visita-pedagogica.md). It creates three independent organizations on the deployment with the configurable-role migration applied. Use the pinned image that serves the web application and its existing one-off `instantflow-migrate` Compose service.

| Organization | Purpose | Teacher | Coordinator | Family |
|---|---|---|---|---|
| `escola-gravacao` | Recording | `ana@gravacao.example` | `bia@gravacao.example` | `familia@gravacao.example` |
| `escola-banca1` | First assessor | `ana@banca1.example` | `bia@banca1.example` | `familia@banca1.example` |
| `escola-banca2` | Second assessor | `ana@banca2.example` | `bia@banca2.example` | `familia@banca2.example` |

## Run the installer

Place the [operator script](../scripts/school_review.exs) and [individual participation template](../scripts/fixtures/autorizacao-individual.json) on the host. From the private Compose project directory, set `SCHOOL_REVIEW_SCRIPT` and `SCHOOL_FAMILY_TEMPLATE` to their respective absolute paths. Choose a memorable password of 12–128 characters for each group and enter it at the prompts. Give each assessor the password for their own group separately.

```bash
image=$(sed -n 's/^INSTANTFLOW_IMAGE=//p' instantflow.image.env)
test -n "$image" || exit 1
read -rsp 'Recording password: ' SCHOOL_DEMO_PASSWORD_GRAVACAO && echo
read -rsp 'First assessor password: ' SCHOOL_DEMO_PASSWORD_BANCA1 && echo
read -rsp 'Second assessor password: ' SCHOOL_DEMO_PASSWORD_BANCA2 && echo
# Send the three values on standard input to the one-off release VM.
printf '%s\n' "$SCHOOL_DEMO_PASSWORD_GRAVACAO" "$SCHOOL_DEMO_PASSWORD_BANCA1" "$SCHOOL_DEMO_PASSWORD_BANCA2" | \
  sudo -n env "INSTANTFLOW_IMAGE=$image" docker compose -f compose.yml -f projects/instantflow.compose.yml \
  --profile tools run --rm --no-deps -T \
  --volume "${SCHOOL_REVIEW_SCRIPT:?Set the absolute script path}:/tmp/school_review.exs:ro" \
  --volume "${SCHOOL_FAMILY_TEMPLATE:?Set the absolute template path}:/tmp/school_family.json:ro" \
  instantflow-migrate /app/bin/instantflow eval \
  'for group <- ~w(GRAVACAO BANCA1 BANCA2) do
     password = IO.read(:stdio, :line) |> String.trim_trailing("\n")
     System.put_env("SCHOOL_DEMO_PASSWORD_" <> group, password)
   end
   Code.require_file("/tmp/school_review.exs")
   Instantflow.Demo.SchoolReview.run!("/tmp/school_family.json")'
unset SCHOOL_DEMO_PASSWORD_GRAVACAO SCHOOL_DEMO_PASSWORD_BANCA1 SCHOOL_DEMO_PASSWORD_BANCA2
```

The migration service supplies the runtime and operator database URLs. The command starts a temporary application instance with its HTTP listener and background workers disabled. It emits one JSON line per verified organization with both workflow IDs, the family login, the class visit reference, and the two individual record IDs. This command uses the existing database and runs no migrations.

## What is created

The operator provisions each reserved slug with an idempotency key and an empty role catalog. An undistributed administrator identity with a random password accepts the bootstrap invitation. Via the regular tenant APIs, it creates the `Equipe pedagógica` department, two staff accounts and two local roles. `Docência` can create, edit and resubmit the teacher’s requests. `Coordenação pedagógica` can review requests assigned to that department. Neither role has finance, calculation or organization administration permissions.

The published workflow adapts the built-in approval example to a school trip, including the correction loop. It requires the class, destination and learning objective before submission. The example has no external delivery dependency. Each organization starts with one submitted visit and one approved visit, including recorded decisions in the history. The recording and assessment accounts use separate organizations and may run simultaneously.

The complementary publication, **Participação individual em visita pedagógica**, uses the existing coordination role and the external membership profile. For each student, the coordinator creates a separate ticket, enters the approved class visit number in an internal section, saves the trip details, and verifies the responsible adult for that ticket. The visit number is a manually entered reference. Approval of the group visit and each family’s decision are independent.

Each school has two fictional external accounts. Luciana Martins uses the family login in the table and the password on that group’s card. Rafael Martins has one response pending when first installed. Marcos Duarte has a randomly generated, undistributed password. The installer records his refusal for Helena Duarte through the participant portal’s transition adapter. Both cases refer to the existing approved 8º A trip to the Jardim Botânico. The portal exposes the student, destination, date, trip instructions and decision. Only the coordination workspace includes the class record number and internal history.

## Hosted verification

On November 30, 2026 (São Paulo time), the production web container reported revision `283deb331984aa1840818fbecfff01b99918a072`. The database recorded migration `20261201022923` at 23:55:47 after a 284,577-byte backup. The web and database health checks passed. The CI run also completed its migration and restore rehearsals before rollout. [Deployment run](https://github.com/iagobg/instantflow/actions/runs/46563648343)

Chromium signed in as both staff members in each organization over the public HTTPS endpoint. Their queues showed records 1–2 for the recording, 3–4 for the first assessor and 5–6 for the second. The recording teacher then created record 7, saved a library visit and submitted it. The coordinator approved it in a separate browser session. Reloading the teacher's view showed the approved stage and four history entries. The assessors' examples are ready for use. [Hosted login](https://instantflow.iagobussoletti.com.br/entrar)

On December 1, 2026 (São Paulo time), the family model was installed using the healthy production image `b0393cbf1ad280c43f7c425fd0346726a1ca158b`. Chromium signed in as Luciana and Beatriz over HTTPS in each organization. Each family portal listed only Rafael’s record and offered both decisions. Beatriz could read both students’ records and the refusal by Marcos Duarte in Helena’s history. The installer also verified that neither family could access the other student’s record. All three Rafael examples remained pending after verification.

| School | Approved class visit | Individual workflow | Rafael, awaiting a decision | Helena, declined |
|---|---:|---:|---:|---:|
| Recording | 2 | 4 | 9 | 10 |
| First assessor | 4 | 5 | 11 | 12 |
| Second assessor | 6 | 6 | 13 | 14 |

A subsequent recording rehearsal used the signed-in coordinator to create individual record 15 manually for Rafael Martins. It refers to approved class visit 8, **9º A no Museu da Cidade**. Beatriz filled both forms, located Luciana Martins, added and verified her relationship, and requested a decision. In a separate Chromium session Luciana authorized the visit. Beatriz read the decision and actor in the history and checked that visit 8 remained approved. The recording portal now contains pending Jardim Botânico record 9 and authorized Museu da Cidade record 15. The two assessor lanes retain their original pending examples. [Recording coordinator record](https://instantflow.iagobussoletti.com.br/o/escola-gravacao/solicitacoes/15) · [Recording family record](https://instantflow.iagobussoletti.com.br/o/escola-gravacao/processos/4/participacao/familia/registros/15)

## Repeat or retire

Re-run with the original passwords to verify the installed accounts and grants. A lane-level lock serializes concurrent provisioners. The initial account setup, publication and sample histories commit in a single runtime database transaction. An interrupted bootstrap can be retried. A replay checks the identities and grants, leaves completed or in-progress requests where the users placed them, and reports changed access or invalid credentials. The family extension creates both invited identities, its publication and its two linked records in a single runtime transaction per group. Replays check their recorded provenance and preserve decisions already made by assessors. For another rehearsal, create a new individual request as the coordinator, fill in the approved visit reference and trip details, request a decision, and link and verify Luciana for the new record.

When a review period ends, an operator can suspend each of the three named demonstration organizations using the project's [organization status procedure](organizations-operations.md). The school history remains available for later authorized review.
