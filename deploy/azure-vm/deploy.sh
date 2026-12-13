#!/usr/bin/env bash
# Updates Chatwoot on the VM to the latest main branch and restarts it.
# Run on the VM as azureuser, or from the "Deploy Chatwoot to VM" workflow.
set -euo pipefail

repo="${REPO_DIR:-/opt/mie-tech}"
cd "$repo"
git fetch --quiet origin main
git checkout --quiet main
git merge --quiet --ff-only origin/main
echo "Deploying $(git log -1 --format='%h %s')"

cd chatwoot-deployment
if [ ! -f .env ]; then
  echo "No .env on this VM. Copy .env.example to .env and fill it in first." >&2
  exit 1
fi
./check-stack.sh .env

docker compose pull --quiet
docker compose up -d --remove-orphans

# The first start prepares the database, which can take a few minutes.
for _ in $(seq 1 60); do
  if curl -fsS -o /dev/null http://127.0.0.1:3000/api; then
    echo "Chatwoot is up."
    docker compose ps
    exit 0
  fi
  sleep 5
done
echo "Chatwoot did not answer on port 3000 within 5 minutes. Recent logs:" >&2
docker compose logs --tail 50 rails >&2
exit 1
