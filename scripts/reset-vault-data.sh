#!/usr/bin/env bash
# Full local reset: agent stack, Vault stack, all vault_* Swarm secrets, volumes, then fresh Vault (HTTP 501).
# Destroys every secret in Raft and on Swarm from this playground.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
STACK="${VAULT_STACK_NAME:-vault}"
AGENT_STACK="${VAULT_AGENT_STACK_NAME:-vault-agent}"
VOLUME="${VAULT_DATA_VOLUME:-vault_vault_data}"
AGENT_VOLUME="${VAULT_AGENT_VOLUME:-vault-agent_vault_agent_rendered}"
COMPOSE="${ROOT}/docker-compose.init.yml"

stack_present() {
  docker stack ls 2>/dev/null | awk 'NR>1 {print $1}' | grep -qx "$1"
}

wait_stack_gone() {
  local name="$1"
  echo "==> Waiting for stack ${name} to finish draining"
  for _ in $(seq 1 90); do
    stack_present "$name" || return 0
    sleep 2
  done
  echo "ERROR: stack ${name} still listed after timeout" >&2
  docker stack ps "$name" 2>&1 || true
  exit 1
}

remove_stack_if_present() {
  local name="$1"
  if stack_present "$name"; then
    echo "==> Removing stack ${name}"
    docker stack rm "$name"
  else
    echo "==> Stack ${name} not present"
  fi
}

remove_stack_if_present "$AGENT_STACK"
wait_stack_gone "$AGENT_STACK"

remove_stack_if_present "$STACK"
wait_stack_gone "$STACK"

NET="${STACK}_vault_net"
echo "==> Waiting for overlay network ${NET} to be removed"
for _ in $(seq 1 30); do
  if ! docker network inspect "$NET" >/dev/null 2>&1; then
    break
  fi
  sleep 1
done

echo "==> Removing Swarm secrets (name prefix vault_)"
while read -r secret; do
  [ -z "$secret" ] && continue
  echo "    docker secret rm ${secret}"
  docker secret rm "$secret" || true
done < <(docker secret ls --format '{{.Name}}' 2>/dev/null | grep -E '^vault_' || true)

for vol in "$VOLUME" "$AGENT_VOLUME"; do
  echo "==> Removing containers still attached to ${vol}"
  while read -r cid; do
    [ -z "$cid" ] && continue
    echo "    docker rm -f ${cid}"
    docker rm -f "$cid"
  done < <(docker ps -aq --filter "volume=${vol}" 2>/dev/null || true)

  if docker volume inspect "$vol" >/dev/null 2>&1; then
    echo "==> Removing volume ${vol}"
    docker volume rm "$vol"
  else
    echo "==> Volume ${vol} not present"
  fi
done

echo "==> Deploying stack ${STACK}"
deploy_ok=0
for attempt in 1 2 3 4 5; do
  if docker stack deploy -c "$COMPOSE" "$STACK"; then
    deploy_ok=1
    break
  fi
  echo "    deploy failed (attempt ${attempt}/5), retrying..."
  sleep 3
done
if [ "$deploy_ok" -ne 1 ]; then
  echo "ERROR: docker stack deploy failed" >&2
  exit 1
fi

echo "==> Waiting for 1/1 and uninitialized health (HTTP 501)"
for _ in $(seq 1 60); do
  reps="$(docker stack services "$STACK" --format '{{.Replicas}}' 2>/dev/null | head -1 || true)"
  code="$(curl -s -o /dev/null -w '%{http_code}' --connect-timeout 2 http://127.0.0.1:8200/v1/sys/health || echo 000)"
  if [ "$reps" = "1/1" ] && [ "$code" = "501" ]; then
    echo "    Ready (replicas ${reps}, health ${code})"
    echo ""
    echo "Next:"
    echo "  ansible-playbook ${ROOT}/ansible/playbooks/bootstrap.yml"
    echo "    (ends by redeploying ${ROOT}/docker-compose.yml for auto-unseal)"
    echo "  docker stack deploy -c ${ROOT}/docker-compose.agent.yml ${AGENT_STACK}"
    exit 0
  fi
  if [ "$code" = "503" ]; then
    echo "    Still sealed initialized Vault (503) — volume may not have been cleared" >&2
  fi
  sleep 2
done

echo "ERROR: timed out (check: docker stack services ${STACK}, curl health)" >&2
exit 1