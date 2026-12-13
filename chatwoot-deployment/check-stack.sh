#!/usr/bin/env bash
# Checks the Chatwoot stack before it is deployed. Needs Docker Compose and
# python3, but not a running Docker daemon.
#
#   ./check-stack.sh                 check the repository files (uses .env.example)
#   ./check-stack.sh .env            also check a real .env before `docker compose up`
#
# Exits non-zero and lists every problem it finds.
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
env_file="${1:-$here/.env.example}"
strict=1
if [ "$#" -eq 0 ]; then
  strict=0 # the example file is allowed to hold placeholders
fi

if [ ! -f "$env_file" ]; then
  echo "FAIL: env file not found: $env_file" >&2
  exit 1
fi

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
cp "$here/docker-compose.yml" "$work/docker-compose.yml"
cp "$env_file" "$work/.env"

if ! docker compose --project-directory "$work" -f "$work/docker-compose.yml" \
  config --format json >"$work/config.json" 2>"$work/config.err"; then
  echo "FAIL: docker compose could not read the stack:" >&2
  cat "$work/config.err" >&2
  exit 1
fi

python3 - "$work/config.json" "$work/.env" "$here/docker-compose.yml" "$strict" <<'PY'
import json
import re
import sys

config_path, env_path, compose_path, strict = sys.argv[1:5]
strict = strict == "1"
config = json.load(open(config_path))
services = config.get("services", {})
compose_text = open(compose_path).read()

env = {}
for line in open(env_path):
    line = line.strip()
    if not line or line.startswith("#") or "=" not in line:
        continue
    key, value = line.split("=", 1)
    env[key.strip()] = value.strip().strip('"').strip("'")

problems = []

def fail(message):
    problems.append(message)

# Every service Chatwoot needs is present.
for name in ("rails", "sidekiq", "postgres", "redis"):
    if name not in services:
        fail(f"service '{name}' is missing")

# Chatwoot images are pinned to a release.
for name in ("rails", "sidekiq"):
    image = services.get(name, {}).get("image", "")
    if not re.fullmatch(r"chatwoot/chatwoot:v\d+\.\d+\.\d+(-ce)?", image):
        fail(f"{name} image must be a pinned chatwoot release, got '{image}'")
if services.get("rails", {}).get("image") != services.get("sidekiq", {}).get("image"):
    fail("rails and sidekiq must run the same chatwoot image")

# Rails waits for postgres, prepares the database, and starts the server.
rails = services.get("rails", {})
rails_cmd = " ".join(rails.get("command") or [])
if "db:chatwoot_prepare" not in rails_cmd:
    fail("rails must run db:chatwoot_prepare before starting")
if "rails s" not in rails_cmd:
    fail("rails must start the web server")
if "docker/entrypoints/rails.sh" not in " ".join(rails.get("entrypoint") or []):
    fail("rails must use chatwoot's docker/entrypoints/rails.sh entrypoint")
sidekiq_cmd = " ".join(services.get("sidekiq", {}).get("command") or [])
if "sidekiq" not in sidekiq_cmd:
    fail("sidekiq service must run sidekiq")

# Uploads survive container restarts.
for name in ("rails", "sidekiq"):
    targets = [v.get("target") for v in services.get(name, {}).get("volumes", [])]
    if "/app/storage" not in targets:
        fail(f"{name} must mount a volume at /app/storage")

# The database supports pgvector.
if not services.get("postgres", {}).get("image", "").startswith("pgvector/pgvector:pg"):
    fail("postgres must use a pgvector/pgvector image")

# Chatwoot services wait until postgres and redis are healthy.
for name in ("rails", "sidekiq"):
    deps = services.get(name, {}).get("depends_on", {})
    for dep in ("postgres", "redis"):
        if deps.get(dep, {}).get("condition") != "service_healthy":
            fail(f"{name} must wait for {dep} to be healthy")
for name in ("postgres", "redis"):
    if not services.get(name, {}).get("healthcheck"):
        fail(f"{name} needs a healthcheck")

# Nothing is published beyond localhost, and only rails is published.
for name, svc in services.items():
    for port in svc.get("ports", []):
        if port.get("host_ip") != "127.0.0.1":
            fail(f"{name} publishes port {port.get('target')} on all interfaces")
        if name != "rails":
            fail(f"{name} should not publish ports")

# No secrets are written into the compose file itself.
for pattern in (r"^\s*-?\s*[A-Z_]*(PASSWORD|SECRET_KEY_BASE)\s*[:=]\s*[^$\s]",):
    if re.search(pattern, compose_text, re.MULTILINE):
        fail("docker-compose.yml contains a literal secret; read it from .env")

# Redis requires a password and Chatwoot knows it.
redis_cmd = " ".join(services.get("redis", {}).get("command") or [])
if "--requirepass" not in redis_cmd:
    fail("redis must start with --requirepass")

# The env file sets what Chatwoot needs.
required = [
    "FRONTEND_URL", "SECRET_KEY_BASE", "POSTGRES_HOST", "POSTGRES_USERNAME",
    "POSTGRES_PASSWORD", "REDIS_URL", "REDIS_PASSWORD", "ACTIVE_STORAGE_SERVICE",
    "MAILER_SENDER_EMAIL", "SMTP_ADDRESS",
]
for key in required:
    if not env.get(key):
        fail(f"{key} is not set in the env file")
if env.get("ENABLE_ACCOUNT_SIGNUP", "").lower() != "false":
    fail("ENABLE_ACCOUNT_SIGNUP must be false so strangers cannot create accounts")
if env.get("FORCE_SSL", "").lower() != "true":
    fail("FORCE_SSL must be true")
if not env.get("FRONTEND_URL", "").startswith("https://"):
    fail("FRONTEND_URL must be an https:// address")
if env.get("SECRET_KEY_BASE") and not re.fullmatch(r"[A-Za-z0-9_]+", env["SECRET_KEY_BASE"]):
    fail("SECRET_KEY_BASE must be alphanumeric")

if strict:
    for key, value in env.items():
        if value.lower() in ("change_me", "please_change", "change_this_password") or value.startswith("replace_with"):
            fail(f"{key} still has the placeholder value '{value}'")
    if len(env.get("SECRET_KEY_BASE", "")) < 64:
        fail("SECRET_KEY_BASE must be at least 64 characters (openssl rand -hex 32)")
    for key in ("POSTGRES_PASSWORD", "REDIS_PASSWORD"):
        if 0 < len(env.get(key, "")) < 16:
            fail(f"{key} must be at least 16 characters")

if problems:
    for problem in problems:
        print(f"FAIL: {problem}", file=sys.stderr)
    sys.exit(1)
print(f"OK: Chatwoot stack checks passed ({len(services)} services)")
PY
