#!/bin/sh
# Start Vault, then unseal using Swarm secrets vault_unseal_key_* (created by Ansible bootstrap).
set -eu

if [ "$(id -u)" -eq 0 ]; then
  mkdir -p /vault/file
  chown -R 100:1000 /vault/file
fi

vault server -config=/vault/config/vault.hcl &
pid=$!

term() {
  kill "$pid" 2>/dev/null || true
  wait "$pid" 2>/dev/null || true
  exit 0
}
trap term TERM INT

export VAULT_ADDR=http://127.0.0.1:8200

post_unseal_key() {
  keyfile=$1
  [ -r "$keyfile" ] || return 0
  [ -s "$keyfile" ] || return 0
  printf '{"key":"%s"}' "$(tr -d '\n\r' <"$keyfile")" >/dev/shm/unseal.json
  wget -qO- --header='Content-Type: application/json' \
    --post-file=/dev/shm/unseal.json \
    http://127.0.0.1:8200/v1/sys/unseal >/dev/null 2>&1 || true
  rm -f /dev/shm/unseal.json
}

vault_sealed() {
  code=0
  vault status >/dev/null 2>&1 || code=$?
  [ "$code" -eq 2 ]
}

i=0
while [ "$i" -lt 90 ]; do
  if vault_sealed; then
    for keyfile in /run/secrets/vault_unseal_key_1 /run/secrets/vault_unseal_key_2 /run/secrets/vault_unseal_key_3; do
        post_unseal_key "$keyfile"
        if ! vault_sealed; then
          echo "vault unsealed via ${keyfile}" >&2
          break
        fi
      done
    break
  fi
  if vault status >/dev/null 2>&1; then
    break
  fi
  i=$((i + 1))
  sleep 1
done

wait "$pid"