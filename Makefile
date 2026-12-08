# up:    start Vault, and the agent when its Swarm secrets already exist
# down:  remove both stacks; keep the Raft volume and Swarm secrets
# purge: remove both stacks, vault_* Swarm secrets, and volumes

SHELL := /bin/bash

STACK       := vault
AGENT_STACK := vault-agent
VOLUME      := vault_vault_data
AGENT_VOLUME := vault-agent_vault_agent_rendered

.PHONY: up down purge

up:
	docker node update --label-add vault=ok "$$(docker node ls -q)"
	@if docker secret inspect vault_unseal_key_1 >/dev/null 2>&1; then \
		echo "==> Deploying $(STACK) with auto-unseal"; \
		docker stack deploy -c docker-compose.yml $(STACK); \
	else \
		echo "==> Deploying $(STACK) uninitialized (no unseal secrets yet)"; \
		docker stack deploy -c docker-compose.init.yml $(STACK); \
		echo "Next: ansible-playbook ansible/playbooks/bootstrap.yml && make up"; \
	fi
	@if docker secret inspect vault_role_id >/dev/null 2>&1 \
		&& docker secret inspect vault_secret_id >/dev/null 2>&1; then \
		echo "==> Deploying $(AGENT_STACK)"; \
		ok=0; \
		for attempt in 1 2 3 4 5; do \
			if docker stack deploy -c docker-compose.agent.yml $(AGENT_STACK); then \
				ok=1; \
				break; \
			fi; \
			echo "    agent deploy failed (attempt $$attempt/5), retrying..."; \
			sleep 3; \
		done; \
		if [ "$$ok" -ne 1 ]; then \
			echo "ERROR: docker stack deploy $(AGENT_STACK) failed" >&2; \
			exit 1; \
		fi; \
	else \
		echo "==> Skipping $(AGENT_STACK) (vault_role_id / vault_secret_id not created yet)"; \
	fi

down:
	@set -eu; \
	remove_stack() { \
		name="$$1"; \
		if docker stack ls 2>/dev/null | awk 'NR>1 {print $$1}' | grep -qx "$$name"; then \
			echo "==> Removing stack $$name"; \
			docker stack rm "$$name"; \
		else \
			echo "==> Stack $$name not present"; \
		fi; \
		for _ in $$(seq 1 90); do \
			docker stack ls 2>/dev/null | awk 'NR>1 {print $$1}' | grep -qx "$$name" || return 0; \
			sleep 2; \
		done; \
		echo "ERROR: stack $$name still listed after timeout" >&2; \
		exit 1; \
	}; \
	remove_stack $(AGENT_STACK); \
	remove_stack $(STACK)

purge: down
	@set -eu; \
	echo "==> Waiting for overlay network $(STACK)_vault_net to be removed"; \
	for _ in $$(seq 1 30); do \
		if ! docker network inspect $(STACK)_vault_net >/dev/null 2>&1; then \
			break; \
		fi; \
		sleep 1; \
	done; \
	echo "==> Removing Swarm secrets (name prefix vault_)"; \
	while read -r secret; do \
		[ -z "$$secret" ] && continue; \
		echo "    docker secret rm $$secret"; \
		docker secret rm "$$secret" || true; \
	done < <(docker secret ls --format '{{.Name}}' 2>/dev/null | grep -E '^vault_' || true); \
	for vol in $(VOLUME) $(AGENT_VOLUME); do \
		echo "==> Removing containers still attached to $$vol"; \
		while read -r cid; do \
			[ -z "$$cid" ] && continue; \
			echo "    docker rm -f $$cid"; \
			docker rm -f "$$cid"; \
		done < <(docker ps -aq --filter "volume=$$vol" 2>/dev/null || true); \
		if docker volume inspect "$$vol" >/dev/null 2>&1; then \
			echo "==> Removing volume $$vol"; \
			docker volume rm "$$vol"; \
		else \
			echo "==> Volume $$vol not present"; \
		fi; \
	done
