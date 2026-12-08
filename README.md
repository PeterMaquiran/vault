# Vault on Docker Swarm (single node)

One Vault instance with integrated Raft storage, pinned to one Swarm node. Raft is used even for a single node,
so you can add more nodes later without migrating data.

## Prerequisites

- Docker Engine 20.10+ with Swarm initialised (`docker swarm init`).
- Swap disabled on the host (`disable_mlock = true` is set because Swarm cannot grant `IPC_LOCK`).
- For [Option A (Ansible)](#option-a--ansible-init-unseal-keys-approle--swarm-secrets): Ansible on the machine that runs the playbook (same host as the Swarm manager is fine).

  ```bash
  # macOS (Homebrew)
  brew install ansible

  # or: pipx (any OS)
  pipx install ansible

  ansible --version   # should print 2.x / ansible-core 2.x
  ```

## 1. Label the node

Vault and the agent only schedule on nodes with **`vault=ok`** (see `deploy.placement.constraints` in the compose files).

One command (works on Docker Desktop and Linux; avoids `self`, which some installs reject):

```bash
docker node update --label-add vault=ok "$(docker node ls -q)"
```

Check (use the same node ID):

```bash
docker node inspect "$(docker node ls -q)" --format '{{.Spec.Labels}}'   # expect map[vault:ok]
```

If you still have **`vault=vault-1`** from an older README, `label-add vault=ok` replaces it. Compose requires **`vault=ok`** or the service stays **`0/1`** (`no suitable node`).

Without this label, services stay at **`0/1`** until the label is set (no redeploy needed).

## 2. Deploy

**Fresh cluster (reset / first time):** use `docker-compose.init.yml` (no unseal secrets yet).

```bash
docker stack deploy -c docker-compose.init.yml vault
docker stack services vault
```

**After Ansible bootstrap:** the playbook redeploys `docker-compose.yml`, which mounts Swarm secrets `vault_unseal_key_*` and **auto-unseals** on every container start.

Manual deploy (only if `vault_unseal_key_1` … already exist):

```bash
docker stack deploy -c docker-compose.yml vault
```

Wait until `docker stack services vault` shows `1/1`. If it stays at `0/1`, see [Troubleshooting](#troubleshooting).

`./scripts/reset-vault-data.sh` uses the init compose, then you run bootstrap.

Vault starts **sealed** until unseal keys exist; after bootstrap it should come up **unsealed** automatically.

## 3. Initialise and unseal (once)

### Option A — Ansible (init, unseal keys, AppRole → Swarm secrets)

Complete **[§2 Deploy](#2-deploy)** first (`docker stack services vault` must show **1/1**). Ansible calls `http://127.0.0.1:8200` on the Swarm manager. If `ansible-galaxy` is not found, install Ansible first (see [Prerequisites](#prerequisites)).

```bash
cp ansible/inventory/hosts.example.yml ansible/inventory/hosts.yml
ansible-playbook ansible/playbooks/bootstrap.yml
```

Docker CLI must be on `PATH` (Swarm secrets use `docker secret create`, not the Python Docker SDK).

The playbook will:

1. Initialize Vault (if needed) and unseal it.
2. Pause so you can copy the **root token** and unseal keys (one-time).
3. Create Swarm secrets `vault_unseal_key_1` … (from init).
4. Enable KV v2, AppRole, and an `agent` policy; create role `vault-agent`.
5. Create Swarm secrets `vault_role_id` and `vault_secret_id` for Vault Agent.

If Vault was initialized earlier, set `vault_root_token` in `ansible/inventory/group_vars/all.yml` (or `-e vault_root_token=…`) and run the playbook again; init is skipped but AppRole secrets are refreshed.

Deploy the agent after bootstrap:

```bash
docker stack deploy -c docker-compose.agent.yml vault-agent
docker service logs -f vault-agent_vault-agent
```

If logs show **`invalid role or secret ID`**, Swarm secrets are probably stale (bootstrap skipped create when secrets already existed). Refresh credentials:

```bash
docker stack rm vault-agent
until ! docker stack ls --format '{{.Name}}' | grep -qx vault-agent; do sleep 2; done
ansible-playbook ansible/playbooks/bootstrap.yml -e vault_root_token='hvs.…'
docker stack deploy -c docker-compose.agent.yml vault-agent
```

Successful auth looks like `agent.auth.handler: authentication successful` (no repeated 400 errors).

### Option B — Manual CLI

Run on the host that runs the container:

```bash
CID=$(docker ps -q -f name=vault_vault-1)
echo "CID=$CID"
docker exec -it -e VAULT_ADDR=http://127.0.0.1:8200 "$CID" vault operator init -key-shares=5 -key-threshold=3
```

`CID` must not be empty. If it is, the service isn't running (see Troubleshooting). Use the same `"$CID"` form in the unseal commands below.

> Don't paste shell comments (`# ...`) into zsh (the macOS default). Interactive zsh doesn't treat `#` as a comment, so an apostrophe in the comment opens an unclosed quote and you get a `quote>` prompt.

**Save the 5 unseal keys and the root token somewhere safe. They are shown only once.**

Unseal with 3 different keys:

```bash
docker exec -it -e VAULT_ADDR=http://127.0.0.1:8200 $CID vault operator unseal   # x3
docker exec -it -e VAULT_ADDR=http://127.0.0.1:8200 $CID vault status
```

## 4. Use it

| From | URL |
|------|-----|
| **Browser / CLI on your Mac** (host) | `http://127.0.0.1:8200` or `http://localhost:8200` |
| **Another container** on `vault_vault_net` | `http://vault-1:8200` (Swarm DNS hostname only inside the overlay) |

`http://vault-1:8200` does **not** work in a normal browser on the host — that name exists only on the Docker overlay network.

```bash
export VAULT_ADDR=http://<node-ip>:8200
vault login
vault secrets enable -path=secret kv-v2
vault kv put secret/myapp/config password=s3cret
```

The agent writes that secret to `/vault/secrets/myapp/config.json`. Each service gets its own directory, and each file keeps whatever name and extension it needs: `/vault/secrets/<service>/<name>.<ext>`. Add another file by putting a secret at `secret/<service>/<name>` and adding a template block in `agent.hcl`.

Revoke the root token when initial setup is done: `vault token revoke <root-token>`.

## Operations

- After bootstrap, **auto-unseal** on restart uses `config/vault-entrypoint.sh` and Swarm secrets `vault_unseal_key_1` … (see `docker-compose.yml`). Test: `docker service update --force vault_vault-1`, then `curl -s http://127.0.0.1:8200/v1/sys/health` → **200**.
- Backup: `vault operator raft snapshot save backup.snap` (store off the node).
- Config change: edit `vault.hcl`, rename the config (e.g. `vault_config_v2`) in the compose file, redeploy, unseal.

## Growing to multiple nodes later

1. Label two more nodes (`vault-2`, `vault-3`).
2. Add `vault-2` and `vault-3` services and volumes (copy `vault-1`, change hostname, volume and placement label).
3. Move `node_id`, `api_addr`, `cluster_addr` into per-service env vars (`VAULT_RAFT_NODE_ID`, `VAULT_API_ADDR`, `VAULT_CLUSTER_ADDR`).
4. Add a `retry_join` block per node in `vault.hcl`.
5. Redeploy, then unseal the new nodes. They join the existing Raft cluster, no data migration needed.

The earlier 3-node version in `vault-swarm/` already has this layout.

## Production notes

Enable TLS (or front with a reverse proxy), use auto-unseal via a cloud KMS, restrict port 8200 with a firewall,
enable audit logging (`vault audit enable file file_path=/vault/file/audit.log`), and pin the image to a tested patch version.

## Troubleshooting

### `Error response from daemon: No such container: vault`

`$CID` was empty, so Docker treated `vault` (the command) as the container name. The service isn't running. Diagnose:

```bash
docker stack ls
docker stack services vault
docker service ps vault_vault-1 --no-trunc    # read the ERROR column
docker service logs vault_vault-1
```

| Symptom | Cause | Fix |
|---------|-------|-----|
| `no suitable node (scheduling constraints not satisfied)` | Wrong/missing label (`vault=ok`) | `docker node update --label-add vault=ok "$(docker node ls -q)"` |
| `0/1` and nothing in `docker service ps` | Stack deployed under a different name | Check `docker stack ls` and use that name in the container filter |
| Task keeps `Failed` / `Rejected` | Vault crashes on startup | Read `docker service logs vault_vault-1` |
| `permission denied` on `/vault/file` | Volume ownership | Fix ownership of the volume to uid 100 / gid 1000 (the `vault` user in the official image) |
| `docker exec` can't find the container | You're on a different host than the one running `vault-1` | Run the command on the labelled node |

Once the label is set, Swarm schedules the pending task automatically; no redeploy is needed.

### `Vault is already initialized`

Init only runs on an empty store. Raft data lives on the `vault_vault_data` volume, not in the container. Removing the stack (`docker stack rm vault`) does **not** delete that volume, so a redeploy still sees the old cluster.

- If you still have unseal keys and the root token: redeploy the stack and run `vault operator unseal` three times. Do **not** run `init` again.
- If you lost the keys and want a blank Vault: remove the stack, then `docker volume rm vault_vault_data`, redeploy, and `operator init` again.

### Vault is sealed after a restart

If you deployed **`docker-compose.yml`** (post-bootstrap), the entrypoint should unseal automatically — check `docker service logs vault_vault-1` for `vault unsealed via /run/secrets/...`.

Still sealed?

1. Confirm the stack uses the auto-unseal compose: `docker service inspect vault_vault-1 --format '{{.Spec.TaskTemplate.ContainerSpec.Secrets}}'`
2. Re-run bootstrap (creates keys + redeploys): `ansible-playbook ansible/playbooks/bootstrap.yml -e vault_root_token=hvs.…`
3. **Manual** (2 base64 keys, threshold 2): `docker exec -it -e VAULT_ADDR=http://127.0.0.1:8200 $(docker ps -q -f name=vault_vault-1) vault operator unseal` twice.

If you only deployed **`docker-compose.init.yml`**, unseal keys are not mounted — run bootstrap or unseal manually.

### Ansible bootstrap: init skipped / no root token

Health **503** means initialized and **sealed**; **501** means not initialized. If an earlier run called `init` but failed at the backup pause, the Raft volume has a cluster you cannot unlock without the unseal keys you never saved.

Reset and run bootstrap again. **Wait for `docker stack rm` to finish** before `docker volume rm`; otherwise you get `volume is in use` and the old Raft data stays (bootstrap keeps seeing HTTP **503**).

`./scripts/reset-vault-data.sh` removes **everything** from this playground: `vault-agent` + `vault` stacks, all `vault_*` Swarm secrets, agent and Raft volumes, then deploys a blank Vault (**501**).

```bash
./scripts/reset-vault-data.sh
ansible-playbook ansible/playbooks/bootstrap.yml
docker stack deploy -c docker-compose.agent.yml vault-agent
```

Run each line separately (no trailing `#` comments on the same line in zsh).

Manual (one command per line):

```bash
docker stack rm vault
until ! docker stack ls --format '{{.Name}}' | grep -qx vault; do sleep 2; done
docker ps -aq --filter volume=vault_vault_data | xargs docker rm -f
docker volume rm vault_vault_data
docker stack deploy -c docker-compose.yml vault
docker stack services vault
curl -s -o /dev/null -w '%{http_code}\n' http://127.0.0.1:8200/v1/sys/health
ansible-playbook ansible/playbooks/bootstrap.yml
```

`curl` should print **501** before Ansible init runs.

If you still have the root token and unseal keys from a prior init, set `vault_root_token` and optionally `vault_unseal_keys_b64` in `ansible/inventory/group_vars/all.yml` instead of wiping the volume.

## Teardown / full reset

**Recommended** — same as “start over” (agent, secrets, volumes, fresh Vault):

```bash
./scripts/reset-vault-data.sh
```

Optional bootstrap + agent after that (see script output).

**Manual teardown only** (leaves Swarm / volumes unless you run the same steps as the script):

```bash
docker stack rm vault-agent
docker stack rm vault
```

Wait until both stacks disappear, remove `vault_*` secrets, then `vault_vault_data` and `vault-agent_vault_agent_rendered` volumes. The script does this in the right order so `docker volume rm` does not hit `volume is in use`.# vault
# vault
