#!/usr/bin/env bash
# Run from the repository root. Requires PostgreSQL 16 tools, Python 3 and Mix.
set -euo pipefail
umask 077
mode=${1:?Usage: bash scripts/role_evidence/run.sh backend\|browser OUTPUT_DIR}
case "$mode" in backend|browser) ;; *) exit 2 ;; esac
output=$(realpath -m "${2:?Specify a fresh evidence directory}")
mkdir -p "$output"
if [[ -n $(ls -A "$output") ]]; then
  echo "Choose an empty output directory" >&2
  exit 2
fi
scratch=$(mktemp -d)
cleanup() {
  if [[ -s "$scratch/pg/postmaster.pid" ]]; then pg_ctl -D "$scratch/pg" -m fast -w stop >/dev/null; fi
  rm -rf -- "$scratch"
}
trap cleanup EXIT
unset DATABASE_URL OPERATOR_DATABASE_URL MIGRATION_DATABASE INSTANTFLOW_DEMO_DATABASE PHX_SERVER MIX_TEST_PARTITION
export MIX_ENV=test PGHOST=127.0.0.1 MIGRATION_PGUSER=postgres
export PGPORT=$(python3 -c "import socket; s=socket.socket(); s.bind(('127.0.0.1',0)); print(s.getsockname()[1]); s.close()")
export RUNTIME_DB_PASSWORD=$(openssl rand -hex 24)
export MIGRATION_PGPASSWORD=$(openssl rand -hex 24)
printf '%s\n' "$MIGRATION_PGPASSWORD" >"$scratch/pgpass"
initdb -D "$scratch/pg" -L "$(pg_config --sharedir)" -U postgres -A scram-sha-256 --pwfile="$scratch/pgpass" -E UTF8 --no-locale >"$scratch/init.log"
pg_ctl -D "$scratch/pg" -l "$scratch/postgres.log" -o "-h 127.0.0.1 -p $PGPORT -k $scratch" -w start >/dev/null
mix ecto.create -r Instantflow.OperatorRepo --quiet
mix ecto.migrate -r Instantflow.OperatorRepo --quiet
mix instantflow.db_roles
export EVIDENCE_MODE="$mode"
if [[ "$mode" == browser ]]; then mix assets.deploy; fi
python3 scripts/role_evidence/provenance.py "$output/environment.json"
case "$mode" in
  backend)
    for run in 1 2 3; do
      CYCLE_BENCHMARK_REPORT="$output/cycle-$run.json" mix run --no-start scripts/benchmark_cycle.exs
      BENCHMARK_REPORT="$output/load-$run.json" BENCHMARK_ITERATIONS=10 BENCHMARK_POOL_SIZE=10 BENCHMARK_MIXED=true BENCHMARK_POLL_MS=250 mix run --no-start scripts/benchmark.exs
    done
    ;;
  browser)
    EVIDENCE_OUTPUT="$output/browser.json" mix run --no-start scripts/role_evidence/browser.exs
    ;;
esac
python3 scripts/role_evidence/provenance.py "$scratch/end.json"
python3 - "$output/environment.json" "$scratch/end.json" <<'PY'
import json, sys
a, b = [json.load(open(file)) for file in sys.argv[1:]]
if a["source_sha256"] != b["source_sha256"] or a["harness_sha256"] != b["harness_sha256"]:
    raise SystemExit("Application inputs changed during this run; discard evidence and rerun.")
PY
