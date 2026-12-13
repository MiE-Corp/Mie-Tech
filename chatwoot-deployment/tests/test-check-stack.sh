#!/usr/bin/env bash
# Tests for check-stack.sh: the repository files pass, a filled-in .env passes,
# and each common mistake is caught. Run from anywhere.
set -uo pipefail

dir="$(cd "$(dirname "$0")/.." && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
passed=0
failed=0

# A copy of the stack that each case can change without touching the repo.
reset() {
  rm -rf "$work/stack"
  mkdir -p "$work/stack"
  cp "$dir/docker-compose.yml" "$dir/.env.example" "$dir/check-stack.sh" "$work/stack/"
  sed -e "s/^SECRET_KEY_BASE=.*/SECRET_KEY_BASE=$(printf 'a%.0s' $(seq 64))/" \
      -e "s/=change_me$/=s3cretvalue0123456789/" \
      "$dir/.env.example" >"$work/stack/.env"
}

# expect <pass|fail> <name> <message to find or ""> -- <check-stack args>
expect() {
  local want="$1" name="$2" needle="$3"
  shift 4
  local out code
  out="$("$work/stack/check-stack.sh" "$@" 2>&1)"
  code=$?
  if { [ "$want" = pass ] && [ $code -eq 0 ]; } ||
     { [ "$want" = fail ] && [ $code -ne 0 ] && grep -qF -- "$needle" <<<"$out"; }; then
    echo "ok   - $name"
    passed=$((passed + 1))
  else
    echo "FAIL - $name (exit $code)"
    sed 's/^/       /' <<<"$out"
    failed=$((failed + 1))
  fi
}

compose="$work/stack/docker-compose.yml"
envf="$work/stack/.env"

reset; expect pass "repository files pass" "" --
reset; expect pass "filled-in .env passes" "" -- "$envf"
reset; expect fail "example .env is not deployable" "placeholder value" -- "$work/stack/.env.example"

reset; python3 - "$compose" <<'PY'
import re, sys
p = sys.argv[1]; s = open(p).read()
open(p, "w").write(re.sub(r"  sidekiq:\n.*?\n\n", "", s, flags=re.S))
PY
expect fail "missing sidekiq worker" "service 'sidekiq' is missing" --

reset; sed -i 's/CHATWOOT_VERSION=.*/CHATWOOT_VERSION=latest/' "$envf"
expect fail "unpinned chatwoot image" "pinned chatwoot release" -- "$envf"

reset; sed -i 's/db:chatwoot_prepare && //' "$compose"
expect fail "no database prepare step" "db:chatwoot_prepare" --

reset; sed -i 's#pgvector/pgvector:pg16#postgres:14#' "$compose"
expect fail "postgres without pgvector" "pgvector" --

reset; sed -i 's/POSTGRES_PASSWORD: \${POSTGRES_PASSWORD:?Set POSTGRES_PASSWORD in .env}/POSTGRES_PASSWORD: change_me/' "$compose"
expect fail "password written into compose" "literal secret" --

reset; sed -i 's/"127.0.0.1:3000:3000"/"3000:3000"/' "$compose"
expect fail "port open on all interfaces" "all interfaces" --

reset; sed -i 's#storage_data:/app/storage#storage_data:/tmp/storage#' "$compose"
expect fail "uploads not persisted" "/app/storage" --

reset; sed -i 's/condition: service_healthy/condition: service_started/' "$compose"
expect fail "starts before database is healthy" "to be healthy" --

reset; sed -i 's/ENABLE_ACCOUNT_SIGNUP=false/ENABLE_ACCOUNT_SIGNUP=true/' "$envf"
expect fail "public sign-up open" "ENABLE_ACCOUNT_SIGNUP" -- "$envf"

reset; sed -i '/^REDIS_PASSWORD=/d' "$envf"
expect fail "redis password missing" "REDIS_PASSWORD" -- "$envf"

reset; sed -i 's#^FRONTEND_URL=.*#FRONTEND_URL=http://chat.mie.ngo#' "$envf"
expect fail "frontend url not https" "https://" -- "$envf"

reset; sed -i 's/^POSTGRES_PASSWORD=.*/POSTGRES_PASSWORD=short/' "$envf"
expect fail "weak database password" "at least 16 characters" -- "$envf"

echo
echo "$passed passed, $failed failed"
[ "$failed" -eq 0 ]
