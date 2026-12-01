# Provision the school review demonstration

This fixture accompanies the Portuguese [recording and assessor guide](presentation/roteiro-visita-pedagogica.md). It creates three independent organizations on the deployment with the configurable-role migration applied. Use the pinned image that serves the web application and its existing one-off `instantflow-migrate` Compose service.

| Organization | Purpose | Teacher | Coordinator |
|---|---|---|---|
| `escola-gravacao` | Recording | `ana@gravacao.example` | `bia@gravacao.example` |
| `escola-banca1` | First assessor | `ana@banca1.example` | `bia@banca1.example` |
| `escola-banca2` | Second assessor | `ana@banca2.example` | `bia@banca2.example` |

## Run the installer

Place [the standalone operator script](../scripts/school_review.exs) on the host. From the private Compose project directory, set `SCHOOL_REVIEW_SCRIPT` to its absolute path. Choose a memorable password of 12–128 characters for each group and enter it at the prompts. Give each assessor the password for their own group separately.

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
  instantflow-migrate /app/bin/instantflow eval \
  'for group <- ~w(GRAVACAO BANCA1 BANCA2) do
     password = IO.read(:stdio, :line) |> String.trim_trailing("\n")
     System.put_env("SCHOOL_DEMO_PASSWORD_" <> group, password)
   end
   Code.require_file("/tmp/school_review.exs")
   Instantflow.Demo.SchoolReview.run!()'
unset SCHOOL_DEMO_PASSWORD_GRAVACAO SCHOOL_DEMO_PASSWORD_BANCA1 SCHOOL_DEMO_PASSWORD_BANCA2
```

The migration service supplies the runtime and operator database URLs. The command starts a temporary application instance with its HTTP listener and background workers disabled. It emits one JSON line per verified organization with the workflow ID and staff emails. This command uses the existing database and runs no migrations.

## What is created

The operator provisions each reserved slug with an idempotency key and an empty role catalog. An undistributed administrator identity with a random password accepts the bootstrap invitation. Via the regular tenant APIs, it creates the `Equipe pedagógica` department, two staff accounts and two local roles. `Docência` can create, edit and resubmit the teacher’s requests. `Coordenação pedagógica` can review requests assigned to that department. Neither role has finance, calculation or organization administration permissions.

The published workflow adapts the built-in approval example to a school trip, including the correction loop. It requires the class, destination and learning objective before submission. The example has no external delivery dependency. Each organization starts with one submitted visit and one approved visit, including recorded decisions in the history. The recording and assessment accounts use separate organizations and may run simultaneously.

## Hosted verification

On November 30, 2026 (São Paulo time), the production web container reported revision `283deb331984aa1840818fbecfff01b99918a072`. The database recorded migration `20261201022923` at 23:55:47 after a 284,577-byte backup. The web and database health checks passed. The CI run also completed its migration and restore rehearsals before rollout. [Deployment run](https://github.com/iagobg/instantflow/actions/runs/46563648343)

Chromium signed in as both staff members in each organization over the public HTTPS endpoint. Their queues showed records 1–2 for the recording, 3–4 for the first assessor and 5–6 for the second. The recording teacher then created record 7, saved a library visit and submitted it. The coordinator approved it in a separate browser session. Reloading the teacher's view showed the approved stage and four history entries. The assessors' examples are ready for use. [Hosted login](https://instantflow.iagobussoletti.com.br/entrar)

## Repeat or retire

Re-run with the original passwords to verify the installed accounts and grants. A lane-level lock serializes concurrent provisioners. The initial account setup, publication and sample histories commit in a single runtime database transaction. An interrupted bootstrap can be retried. A replay checks the identities and grants, leaves completed or in-progress requests where the users placed them, and reports changed access or invalid credentials. For another rehearsal, create a new request in the interface.

When a review period ends, an operator can suspend each of the three named demonstration organizations using the project's [organization status procedure](organizations-operations.md). The school history remains available for later authorized review.
