"""Record tracked and untracked application inputs, independently of git status output."""
import hashlib
import json
import os
import platform
from pathlib import Path
import subprocess
import sys
from datetime import datetime, timezone


def output(*args):
    return subprocess.check_output(args, text=True).strip()


paths = sorted(set(subprocess.check_output([
    "git", "ls-files", "-co", "--exclude-standard", "-z", "--", "lib", "config",
    "priv", "assets", "mix.exs", "mix.lock", "test/support",
    "design/examples"
]).decode().split("\0")) - {""})
digest = hashlib.sha256()
for name in paths:
    path = Path(name)
    if path.is_file():
        digest.update(name.encode() + b"\0" + hashlib.sha256(path.read_bytes()).digest())
instruments = ["scripts/role_evidence/run.sh", "scripts/role_evidence/provenance.py"]
if os.environ["EVIDENCE_MODE"] == "backend":
    instruments.extend(["scripts/benchmark.exs", "scripts/benchmark_cycle.exs"])
else:
    instruments.extend(["scripts/role_evidence/browser.cjs", "scripts/role_evidence/browser.exs",
                        "scripts/school_review.exs", "priv/static/assets/js/app.js",
                        "priv/static/assets/css/app.css"])
report = {
    "started_utc": datetime.now(timezone.utc).isoformat(),
    "harness_sha256": {p: hashlib.sha256(Path(p).read_bytes()).hexdigest() for p in instruments},
    "git_head": output("git", "rev-parse", "HEAD"),
    "source_sha256": digest.hexdigest(),
    "source_paths_changed_from_head": output("git", "status", "--short", "--", *paths).splitlines(),
    "host": platform.platform(),
    "cpu": next(line.split(":")[1].strip() for line in Path("/proc/cpuinfo").read_text().splitlines() if line.startswith("model name")),
    "logical_cpus": os.cpu_count(),
    "mem_total_kib": int(Path("/proc/meminfo").read_text().splitlines()[0].split()[1]),
    "elixir_otp": output("elixir", "--version").splitlines(),
    "postgres": output("pg_config", "--version"),
    "mix_env": os.environ["MIX_ENV"],
    "erlang_flags": os.environ.get("ERL_FLAGS", ""),
    "database": "temporary loopback PostgreSQL cluster with authenticated runtime and operator roles"
}
Path(sys.argv[1]).write_text(json.dumps(report, indent=2) + "\n")
