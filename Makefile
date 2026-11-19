SHELL := /bin/bash
.DEFAULT_GOAL := help

ENGINE     ?= tofu
TERRAGRUNT ?= terragrunt
TF_DIR     := terraform
ENVS_DIR   := $(TF_DIR)/envs
ENV        ?= pve_cluster_1
UNIT_DIR   := $(ENVS_DIR)/$(ENV)
export TG_TF_PATH := $(ENGINE)

TAGS ?=
SKIP_TAGS ?=

REFRESH ?=
REBUILD ?=
PRUNE_REBUILD_SECRETS ?= 1
REBUILD_BACKUP_DIR ?= backup/vaults
REBUILD_VAULT_KEYS := vault_pve_exporter_token_secret
KNOWN_HOSTS ?= $(HOME)/.ssh/known_hosts

STATE_BACKEND ?= local
export STATE_BACKEND

STATE_KEY_FILE ?= $(HOME)/.config/projects/proxmox-iac/state_encryption_passphrase

ENCRYPTION ?= pbkdf2
export ENCRYPTION

TF_TOOL       := $(notdir $(ENGINE))
TF_LOCK       := $(UNIT_DIR)/.terraform.lock.hcl
TF_LOCK_SAVED := $(TF_DIR)/.terraform.lock.hcl.$(if $(filter tofu,$(TF_TOOL)),opentofu,terraform)
ifeq ($(TF_TOOL),tofu)
STATE_KEY_GUARD := test -s "$(STATE_KEY_FILE)" || { echo "ERROR: OpenTofu state encryption passphrase missing: $(STATE_KEY_FILE)"; echo "Run 'make state-key' first (and back it up)."; exit 1; }
else
STATE_KEY_GUARD := true
endif

ANS_DIR  := ansible
ANS_PLAY := ansible-playbook
INV      := $(ANS_DIR)/inventory/hosts.yml

export ANSIBLE_VAULT_PASSWORD_FILE := $(HOME)/.config/projects/proxmox-iac/ansible_vault_password
VAULT_FILE ?= $(shell ls -1d $(ANS_DIR)/inventory/host_vars/*/vault.yml 2>/dev/null | grep -v /example/ | head -1)

HOST    ?=
UNIT    ?=
HOST_IP ?=
$(foreach v,HOST UNIT HOST_IP,$(if $(filter environment,$(origin $(v))),$(warning $(v) is inherited from the environment; pass $(v)=... explicitly if unintended)))

VAULT_PASSWORD_HINT := ERROR: Ansible Vault cannot decrypt this file - the password in $(ANSIBLE_VAULT_PASSWORD_FILE) is missing or incorrect. Restore the original password, or re-encrypt the vault file with the current one.

ANSIBLE_FLAGS = $(if $(HOST),--limit $(HOST),) $(if $(TAGS),--tags $(TAGS),) $(if $(SKIP_TAGS),--skip-tags $(SKIP_TAGS),)

KEYCHAIN_PIN     := $(CURDIR)/keychain.pin
KEYCHAIN_VERSION := $(shell awk '!/^#/ && NF {print $$1; exit}' $(KEYCHAIN_PIN))
KEYCHAIN_SHA256  := $(shell awk '!/^#/ && NF {print $$2; exit}' $(KEYCHAIN_PIN) | sed 's/^sha256://')
KEYCHAIN_URL     ?= https://github.com/danielrobbins/keychain/releases/download/$(KEYCHAIN_VERSION)/keychain-$(KEYCHAIN_VERSION).pyz
KEYCHAIN_BIN     ?= $(HOME)/.local/bin/keychain
KEYCHAIN_CACHE   ?= $(HOME)/.cache/proxmox-iac
KEYCHAIN_ASSET   := $(KEYCHAIN_CACHE)/keychain-$(KEYCHAIN_VERSION).pyz
KEYCHAIN_AGENT   := eval "$$($(KEYCHAIN_BIN) agent start --eval --quiet 2>/dev/null)"

export ANSIBLE_CONFIG := $(ANS_DIR)/ansible.cfg

SSH_AGENT_ENV   ?= $(HOME)/.cache/iac/ssh-agent.env
SSH_AGENT_RUN   ?= $(CURDIR)/scripts/run-with-ssh-agent.sh
SSH_AGENT_KEY_VARS ?= host_iac_ssh_privkey_file host_admin_ssh_privkey_file host_root_ssh_privkey_file
export SSH_AGENT_ENV
export SSH_AGENT_KEYCHAIN_BIN  := $(KEYCHAIN_BIN)
export SSH_AGENT_ANS_PLAY      := $(ANS_PLAY)
export SSH_AGENT_INVENTORY     := $(INV)
export SSH_AGENT_LOAD_PLAYBOOK := $(ANS_DIR)/playbooks/ssh_agent_load.yml

SSH_AGENT_PROBE := ansible-inventory -i $(INV) --list 2>/dev/null | SSH_AGENT_KEY_VARS="$(SSH_AGENT_KEY_VARS)" python3 -c "import json,os,sys; names=os.environ['SSH_AGENT_KEY_VARS'].split(); vs=json.load(sys.stdin).get('_meta',{}).get('hostvars',{}); ks={os.path.expanduser(h.get(v)) for h in vs.values() for v in names if h.get(v)}; sys.exit(0 if any(os.path.isfile(k) and (os.stat(k).st_mode & 0o077) for k in ks) else 1)"

define SSH_AGENT_PREPARE
	@set -e; \
	mkdir -p "$$(dirname "$(SSH_AGENT_ENV)")"; \
	rm -f "$(SSH_AGENT_ENV)"; \
	if [ -n "$${SSH_AUTH_SOCK:-}" ] && ssh-add -l >/dev/null 2>&1; then \
		echo "ssh-agent: reusing loaded agent"; \
		echo "export SSH_AUTH_SOCK='$$SSH_AUTH_SOCK'" > "$(SSH_AGENT_ENV)"; exit 0; \
	fi; \
	if [ "$(SSH_AGENT_FORCE)" != "1" ] && ! $(SSH_AGENT_PROBE); then \
		echo "ssh-agent: not needed (keys usable or password auth)"; exit 0; \
	fi; \
	echo "ssh-agent: starting Keychain and loading keys"; \
	eval "$$($(KEYCHAIN_BIN) agent start --eval --quiet 2>/dev/null)"; \
	echo "export SSH_AUTH_SOCK='$$SSH_AUTH_SOCK'" > "$(SSH_AGENT_ENV)"; \
	$(ANS_PLAY) -i $(INV) $(SSH_AGENT_LOAD_PLAYBOOK)
endef

HELP_TARGETS := install host-init bootstrap host-bootstrap hostkey-init vault-init vault-edit vault-view \
                deploy init fmt plan apply destroy \
                lock-restore lock-save state-key tf-lint tf-docs \
                agent-setup ssh-agent-load vm-fleet pve upgrade nixos-sync nixos-images \
                help

.PHONY: help lock-restore lock-save state-key init fmt plan apply destroy tf-lint tf-docs \
        agent-setup install host-init bootstrap host-bootstrap hostkey-init vm-fleet vms pve upgrade deploy \
        nixos-images nixos-sync ssh-agent-load vault-init vault-edit vault-view

.PHONY: ensure-python ensure-sshpass ensure-passlib ensure-ansible-collections \
        ensure-keychain keychain-fetch verify-keychain-pin lint \
        agent-needed agent-fallback agent-ensure

help: ## Show this help
	@printf '\nUsage: make <target> [VAR=value ...]\n\n'
	@awk -v order="$(HELP_TARGETS)" 'BEGIN { FS=":.*?## "; n=split(order, a, " "); for (i=1;i<=n;i++) rank[a[i]]=i } \
		/^[a-zA-Z0-9_-]+:.*?## / { if ($$1 in rank) desc[$$1]=$$2 } \
		END { for (i=1;i<=n;i++) { t=a[i]; if (t in desc) printf "  \033[36m%-25s\033[0m %s\n", t, desc[t] } }' \
		$(MAKEFILE_LIST)
	@printf '\n'

lock-restore: ## Restore the unit's provider lock (.terraform.lock.hcl.<tool>) (ENV=<unit>)
	@mkdir -p "$(UNIT_DIR)"
	@if [ -f "$(TF_LOCK_SAVED)" ]; then cp "$(TF_LOCK_SAVED)" "$(TF_LOCK)"; echo "lock: restored $(TF_LOCK_SAVED) -> $(TF_LOCK)"; else echo "lock: no saved lock for '$(TF_TOOL)' (init will create one)"; fi

lock-save: ## Save the unit's active provider lock for the current tool (ENV=<unit>)
	@if [ -f "$(TF_LOCK)" ]; then cp "$(TF_LOCK)" "$(TF_LOCK_SAVED)"; echo "lock: saved $(TF_LOCK) -> $(TF_LOCK_SAVED)"; else echo "lock: nothing to save at $(TF_LOCK)"; fi

state-key: ## Generate the OpenTofu state encryption passphrase (outside the repo; never overwrites); STATE_KEY_FILE=<path>
	@mkdir -p $(dir $(STATE_KEY_FILE))
	@if [ ! -s "$(STATE_KEY_FILE)" ]; then \
		openssl rand -base64 48 > "$(STATE_KEY_FILE)"; \
		chmod 600 "$(STATE_KEY_FILE)"; \
		echo "state encryption passphrase generated: $(STATE_KEY_FILE) (BACK IT UP)"; \
	else \
		echo "state encryption passphrase exists: $(STATE_KEY_FILE)"; \
	fi

init: lock-restore ## Init the unit; ENV=pve_cluster_1, ENGINE=terraform|tofu, STATE_BACKEND=local|s3, ENCRYPTION=<provider>
	@$(STATE_KEY_GUARD)
	$(TERRAGRUNT) --working-dir $(UNIT_DIR) run -- init

fmt: ## Format all Terraform code + Terragrunt HCL
	$(ENGINE) fmt -recursive $(TF_DIR)
	cd $(TF_DIR) && $(TERRAGRUNT) hcl format

tf-lint: ## Lint Terraform (tflint; offline language ruleset)
	tflint --chdir=$(TF_DIR) --recursive --config "$(CURDIR)/.tflint.hcl"

tf-docs: ## Regenerate the node module README (terraform-docs)
	terraform-docs --config .terraform-docs.yml $(TF_DIR)/stacks/cluster/modules/node

plan: init ## Plan the unit (does not touch anything)
	$(TERRAGRUNT) --working-dir $(UNIT_DIR) run -- plan

apply: agent-ensure init ## Apply the unit (creates VMs + backup jobs)
	@$(SSH_AGENT_RUN) $(TERRAGRUNT) --working-dir $(UNIT_DIR) run -- apply -auto-approve

destroy: agent-ensure init ## Destroy all resources of the unit
	@$(SSH_AGENT_RUN) $(TERRAGRUNT) --working-dir $(UNIT_DIR) run -- destroy

bootstrap: vault-init rebuild-reset validate-knobs install hostkey-init agent-fallback ## Bootstrap: probe root/iac and create the iac automation account; HOST=<pattern>, TAGS=<tags>, SKIP_TAGS=<tags>
	@echo ""
	@echo "!! Bootstrap probes each PVE host: root password -> root agent key -> iac password -> iac agent key"
	@echo "!! Root PASSWORD (fresh host): vault_host_root_password in host_vars/<host>/vault.yml"
	@echo "!! KEY auth uses the Keychain ssh-agent (started automatically when needed)"
	@echo ""
	@$(SSH_AGENT_RUN) $(ANS_PLAY) -i $(INV) $(ANS_DIR)/playbooks/bootstrap.yml $(ANSIBLE_FLAGS)

pve: bootstrap ## PVE host (iac bootstrap + base, upgrade, NUT, PBS-local + storage); HOST=<pattern>, TAGS=<tags>, SKIP_TAGS=<tags>
	@$(SSH_AGENT_RUN) $(ANS_PLAY) -i $(INV) $(ANS_DIR)/playbooks/site.yml $(ANSIBLE_FLAGS)

host-bootstrap: rebuild-reset pve ## Path A: PVE host bootstrap + full host baseline; HOST=<pattern>, TAGS=<tags>, SKIP_TAGS=<tags>; REFRESH=1 refreshes host keys first; REBUILD=1 after a host rebuild


vms: ## VM runtime config (optional Ansible layer; hosts.yml + inventory/vms.yml)
	$(ANS_PLAY) -i $(INV) -i $(ANS_DIR)/inventory/vms.yml $(ANS_DIR)/playbooks/vms.yml

vm-fleet: apply ## Path B: create VMs (equivalent to `apply`; Terraform cloud-init injects users/groups/keys/hardening)
	@echo "vm-fleet done: VMs created; backup jobs + RBAC managed by Terraform"

keychain-fetch:
	@set -e; \
	mkdir -p "$(KEYCHAIN_CACHE)"; \
	if [ -f "$(KEYCHAIN_ASSET)" ] \
	   && printf '%s  %s\n' "$(KEYCHAIN_SHA256)" "$(KEYCHAIN_ASSET)" | sha256sum -c - >/dev/null 2>&1; then \
		exit 0; \
	fi; \
	echo "downloading keychain $(KEYCHAIN_VERSION)..."; \
	curl -fsSL -o "$(KEYCHAIN_ASSET).tmp" "$(KEYCHAIN_URL)" || { \
		echo "ERROR: failed to download Keychain $(KEYCHAIN_VERSION)." >&2; \
		echo "Download it manually and place it at:" >&2; \
		echo "  $(KEYCHAIN_ASSET)" >&2; \
		echo "then re-run 'make install'." >&2; \
		rm -f "$(KEYCHAIN_ASSET).tmp"; \
		exit 1; }; \
	mv "$(KEYCHAIN_ASSET).tmp" "$(KEYCHAIN_ASSET)"

verify-keychain-pin: keychain-fetch
	@set -e; \
	printf '%s  %s\n' "$(KEYCHAIN_SHA256)" "$(KEYCHAIN_ASSET)" | sha256sum -c -; \
	echo "keychain pin OK: v$(KEYCHAIN_VERSION)"

ensure-keychain: verify-keychain-pin
	@set -e; \
	if [ -f "$(KEYCHAIN_BIN)" ] \
	   && printf '%s  %s\n' "$(KEYCHAIN_SHA256)" "$(KEYCHAIN_BIN)" | sha256sum -c - >/dev/null 2>&1; then \
		echo "keychain:  present (v$(KEYCHAIN_VERSION), $(KEYCHAIN_BIN))"; exit 0; \
	fi; \
	mkdir -p "$$(dirname "$(KEYCHAIN_BIN)")"; \
	install -m 0755 "$(KEYCHAIN_ASSET)" "$(KEYCHAIN_BIN)"; \
	echo "keychain installed: $(KEYCHAIN_BIN) (v$(KEYCHAIN_VERSION))"

agent-setup: ensure-keychain ## Append Keychain agent startup to ~/.bashrc (idempotent)
	@set -e; \
	rc="$$HOME/.bashrc"; \
	begin="# >>> proxmox-iac keychain >>>"; \
	end="# <<< proxmox-iac keychain <<<"; \
	touch "$$rc"; \
	if grep -qF "$$begin" "$$rc"; then \
		echo "agent-setup: block already present in $$rc"; exit 0; \
	fi; \
	{ \
		echo ""; \
		echo "$$begin"; \
		echo 'if command -v keychain >/dev/null 2>&1; then'; \
		echo '  eval "$$(keychain agent start --eval --quiet 2>/dev/null)"'; \
		echo 'fi'; \
		echo "$$end"; \
	} >> "$$rc"; \
	echo "agent-setup: appended Keychain block to $$rc (run: source $$rc)"

ssh-agent-load: ensure-keychain ## Load the PVE OS-user private keys into the Keychain ssh-agent
	@$(KEYCHAIN_AGENT); \
	$(ANS_PLAY) -i $(INV) $(ANS_DIR)/playbooks/ssh_agent_load.yml

agent-needed: vault-init
	@$(SSH_AGENT_PROBE)

agent-fallback: ensure-keychain
	$(SSH_AGENT_PREPARE)

agent-ensure: ensure-keychain
	$(SSH_AGENT_PREPARE)
agent-ensure: SSH_AGENT_FORCE := 1

SSHPASS_BIN  ?= $(HOME)/.local/bin/sshpass

ANSIBLE_PYTHON ?= $(shell \
	p=$$(command -v ansible-playbook 2>/dev/null); \
	if command -v mise >/dev/null 2>&1; then m=$$(mise which ansible-playbook 2>/dev/null); [ -n "$$m" ] && p=$$m; fi; \
	if [ -n "$$p" ]; then f=$$(readlink -f "$$p" 2>/dev/null); \
	  if [ -f "$$f" ] && head -c 2 "$$f" | grep -q '#!'; then head -1 "$$f" | sed -n 's|^#! *||; s| .*||p'; fi; fi)

ensure-python:
	@command -v python3 >/dev/null 2>&1 || { \
		echo "ERROR: python3 not found on the control node."; \
		echo "  Required (standard library only) by:"; \
		echo "    terraform/stacks/cluster/modules/node/scripts/hash_password.py  (plan-time password hashing)"; \
		echo "    ansible/roles/pve/files/mapping_bridge.py        (passthrough mapping bridge)"; \
		exit 1; }
	@python3 -c 'import sys; raise SystemExit(0 if sys.version_info >= (3, 8) else 1)' \
		|| { echo "ERROR: python3 >= 3.8 required; found $$(python3 --version 2>&1)."; exit 1; }

ensure-sshpass:
	@if command -v sshpass >/dev/null 2>&1; then \
		echo "sshpass: $$(command -v sshpass)"; \
	elif [ -x "$(SSHPASS_BIN)" ]; then \
		echo "sshpass: $(SSHPASS_BIN)"; \
	elif sudo -n true >/dev/null 2>&1; then \
		echo "sshpass not found — installing via sudo apt-get..."; \
		sudo -n apt-get install -y sshpass; \
	else \
		echo "sshpass not found and no passwordless sudo — installing rootless to ~/.local..."; \
		$(MAKE) install-sshpass-local || exit 1; \
	fi

ensure-passlib:
	@py="$(ANSIBLE_PYTHON)"; [ -n "$$py" ] || py=$$(command -v python3); \
	if "$$py" -c 'import passlib' >/dev/null 2>&1; then \
		echo "passlib: present ($$py)"; \
	elif "$$py" -m pip install --quiet passlib >/dev/null 2>&1; then \
		echo "passlib: installed with pip ($$py)"; \
	else \
		echo "passlib: pip unavailable for $$py — using rootless deb fallback..."; \
		$(MAKE) install-passlib-local PY="$$py" || exit 1; \
	fi

install-sshpass-local:
	@set -e; \
	if ! command -v apt-get >/dev/null 2>&1 || ! command -v dpkg-deb >/dev/null 2>&1; then \
		echo "Cannot auto-install sshpass (apt-get/dpkg-deb not found on the control node)." >&2; \
		echo "Install sshpass manually, or use key-only credentials (load a PVE user key into the Keychain agent)." >&2; \
		exit 1; \
	fi; \
	tmp=$$(mktemp -d); \
	trap 'rm -rf "$$tmp"' EXIT; \
	cd "$$tmp"; \
	apt-get download sshpass >/dev/null 2>&1; \
	dpkg-deb -x sshpass_*.deb root; \
	mkdir -p "$(dir $(SSHPASS_BIN))"; \
	install -m 0755 root/usr/bin/sshpass "$(SSHPASS_BIN)"; \
	echo "sshpass installed: $(SSHPASS_BIN)"

install-passlib-local:
	@set -e; \
	py="$(PY)"; [ -n "$$py" ] || py=python3; \
	dest=$$("$$py" -c "import sys,site; print(site.getsitepackages()[0] if sys.prefix != sys.base_prefix else site.getusersitepackages())"); \
	tmp=$$(mktemp -d); \
	trap 'rm -rf "$$tmp"' EXIT; \
	cd "$$tmp"; \
	apt-get download python3-passlib >/dev/null 2>&1; \
	dpkg-deb -x python3-passlib_*.deb root; \
	mkdir -p "$$dest"; \
	cp -a root/usr/lib/python3/dist-packages/passlib "$$dest/"; \
	echo "passlib installed: $$dest/passlib"

ensure-ansible-collections:
	@ansible-galaxy collection install -r $(ANS_DIR)/requirements.yml

check-ssh-agent: ensure-keychain
	@$(KEYCHAIN_AGENT); \
	if ssh-add -l >/dev/null 2>&1; then \
		echo "ssh-agent: Keychain agent running with identities loaded"; \
	else \
		echo "ERROR: the Keychain ssh-agent has no identities loaded."; \
		echo "Load the PVE users' keys (from the vault private-key paths):"; \
		echo "  make ssh-agent-load"; \
		exit 1; \
	fi

install: ensure-python ensure-sshpass ensure-passlib ensure-ansible-collections ensure-keychain ## Install the pinned toolchain, collections, and control-node dependencies

.PHONY: test
test: ## Run the unit tests for the control-node helpers
	pytest -q tests

lint: vault-init validate-knobs install
	@for p in $(ANS_DIR)/playbooks/*.yml; do \
		$(ANS_PLAY) --syntax-check -i $(INV) "$$p" || exit 1; \
	done
	@if command -v ansible-lint >/dev/null 2>&1; then \
		ansible-lint -c $(ANS_DIR)/.ansible-lint $(ANS_DIR); \
	else \
		echo "WARN: ansible-lint not installed, skipped"; \
	fi
	@if command -v yamllint >/dev/null 2>&1; then \
		yamllint -c .yamllint $(ANS_DIR) terraform .github renovate.json; \
	else \
		echo "WARN: yamllint not installed, skipped"; \
	fi
	python3 scripts/audit_tfvars.py
	python3 scripts/audit_example_knobs.py
	python3 scripts/check_host_keys.py
	python3 scripts/check_repo_privacy.py
	python3 scripts/check_script_modes.py

.PHONY: rebuild-reset
rebuild-reset: vault-init
	@set -e; if [ -n "$(REBUILD)" ]; then \
		echo "REBUILD=1: a changed host key will be accepted, cached facts and generated state are dropped"; \
		rm -rf .cache/facts; \
		if [ "$(PRUNE_REBUILD_SECRETS)" != "1" ]; then \
			echo "           PRUNE_REBUILD_SECRETS=$(PRUNE_REBUILD_SECRETS): leaving host-returned vault secrets untouched"; \
		else \
			host="$(HOST)"; \
			if [ -z "$$host" ]; then \
				hosts="$$(ansible-inventory -i $(INV) --list 2>/dev/null | python3 -c 'import json,sys; h=sorted(json.load(sys.stdin).get("_meta",{}).get("hostvars",{})); print("\n".join(h))')"; \
				set -- $$hosts; \
				if [ "$$#" -eq 1 ]; then host="$$1"; else \
					echo "ERROR: REBUILD=1 needs HOST=<name> to prune host-returned vault secrets (the inventory has $$# hosts)." >&2; \
					exit 1; \
				fi; \
			else \
				matches="$$(ansible-inventory -i $(INV) --list 2>/dev/null | H="$$host" python3 -c 'import json,os,fnmatch,sys; h=sorted(json.load(sys.stdin).get("_meta",{}).get("hostvars",{})); print("\n".join(x for x in h if fnmatch.fnmatch(x, os.environ["H"])))')"; \
				set -- $$matches; \
				if [ "$$#" -ne 1 ]; then \
					echo "ERROR: REBUILD=1 needs HOST to match exactly one host for the vault prune (matched: $$*)." >&2; \
					exit 1; \
				fi; \
				host="$$1"; \
			fi; \
			vault="$(ANS_DIR)/inventory/host_vars/$$host/vault.yml"; \
			if [ -f "$$vault" ]; then \
				python3 scripts/prune_rebuild_secrets.py "$$vault" \
					--backup-dir "$(REBUILD_BACKUP_DIR)/$$host" \
					$(foreach key,$(REBUILD_VAULT_KEYS),--key $(key)); \
			else \
				echo "           no vault at $$vault; nothing to prune"; \
			fi; \
		fi; \
	fi

.PHONY: hostkey-init
hostkey-init: vault-init ## Refresh every managed host's SSH host key in known_hosts (FORCE=1 or REBUILD=1 replaces a changed key)
	@set -e; \
	nh="$(KNOWN_HOSTS)"; mkdir -p "$$(dirname "$$nh")"; tmp=$$(mktemp); targets=$$(mktemp); tsv=$$(mktemp); pub=$$(mktemp); failures=0; \
	trap 'rm -f "$$tmp" "$$targets" "$$tsv" "$$pub"' EXIT; \
	if [ -f "$$nh" ]; then cp "$$nh" "$$tmp"; else : > "$$tmp"; fi; \
	$(ANS_PLAY) -i $(INV) $(ANS_DIR)/playbooks/host_keys.yml -e host_keys_out="$$targets" -e host_keys_host='$(HOST)' >/dev/null; \
	python3 -c 'import json,sys; [print("{}\t{}\t{}".format(t["name"],t["host"],t["port"])) for t in json.load(open(sys.argv[1]))]' "$$targets" > "$$tsv"; \
	mv "$$tsv" "$$targets"; \
	test -s "$$targets" || { echo "ERROR: no hosts resolved from the inventory."; exit 1; }; \
	while IFS=$$'\t' read -r name host port; do \
		[ -n "$$name" ] || continue; \
		echo "host key: $$name ($$host:$$port)"; \
		if ! keys="$$(ssh-keyscan -T 5 -p "$$port" "$$host" 2>/dev/null)" || [ -z "$$keys" ]; then \
			echo "ERROR: ssh-keyscan returned no host key for $$host:$$port; entry left unchanged" >&2; failures=1; continue; \
		fi; \
		if [ "$$port" = "22" ]; then key="$$host"; else key="[$$host]:$$port"; fi; \
		old=$$(ssh-keygen -F "$$key" -f "$$tmp" 2>/dev/null | awk '!/^#/ && NF {print $$2" "$$3}' | sort); \
		new=$$(printf '%s\n' "$$keys" | awk '{print $$2" "$$3}' | sort); \
	printf '%s\n' "$$keys" | awk '{print $$2" "$$3}' > "$$pub"; \
	ssh-keygen -lf "$$pub" 2>/dev/null | sed 's/^/  fingerprint: /' >&2 || true; \
		if [ -n "$$old" ] && [ -n "$$(comm -23 <(printf '%s\n' "$$old") <(printf '%s\n' "$$new"))" ]; then \
			if [ "$(FORCE)" != "1" ] && [ "$(REBUILD)" != "1" ]; then \
				echo "ERROR: host key changed for $$key; verify the fingerprint, then re-run with FORCE=1 (or REBUILD=1 after a host rebuild)" >&2; failures=1; continue; \
			fi; \
			echo "  changed: replacing the recorded key" >&2; \
		fi; \
		ssh-keygen -R "$$key" -f "$$tmp" >/dev/null 2>&1 || true; \
		printf '%s\n' "$$keys" >> "$$tmp"; \
	done < "$$targets"; \
	chmod 600 "$$tmp"; mv "$$tmp" "$$nh"; \
	[ "$$failures" -eq 0 ] || { echo "some host keys were not refreshed; known_hosts updated for the rest" >&2; exit 1; }; \
	echo "host keys refreshed in $$nh"


upgrade: bootstrap ## PVE online dist-upgrade (forced; reboots interrupt running VMs)
	@echo ""
	@echo "!! WARNING: 'make upgrade' FORCES dist-upgrade on the target nodes."
	@echo "!!          Nodes with running VMs will be REBOOTED and those VMs interrupted."
	@echo "!!          Recommended: run on a fresh install BEFORE creating VMs."
	@echo "!!          For production, target one node at a time: --limit <host>"
	@echo ""
	@$(SSH_AGENT_RUN) $(ANS_PLAY) -i $(INV) $(ANS_DIR)/playbooks/site.yml -e require_fresh_install=false --tags upgrade $(if $(HOST),--limit $(HOST),) $(if $(SKIP_TAGS),--skip-tags $(SKIP_TAGS),)

nixos-sync: init ## Generate the Terraform -> Nix per-VM NixOS bridge (gitignored; see AGENTS.md -> Conventions)
	@python3 $(ANS_DIR)/nix-flake/scripts/gen_vms.py \
		--tg $(TERRAGRUNT) --unit-dir $(UNIT_DIR) \
		--out $(ANS_DIR)/nix-flake/generated/vms.json

nixos-images: vault-init install nixos-sync agent-fallback ## Build NixOS images (shared + per-VM) in a disposable builder LXC and place them for Terraform import
	@$(SSH_AGENT_RUN) $(ANS_PLAY) -i $(INV) $(ANS_DIR)/playbooks/nixos_templates.yml $(ANSIBLE_FLAGS)

host-init: vault-init ## Scaffold one PVE host: host_vars/<HOST> + the cluster policy + the inventory entry (HOST default pve-node-1, UNIT default pve_cluster_1, HOST_IP default CHANGE_ME_HOST_IP), FORCE=1 replaces an existing entry
	@host="$(HOST)"; host="$${host:-pve-node-1}"; \
	unit="$(UNIT)"; unit="$${unit:-pve_cluster_1}"; \
	ip="$(HOST_IP)"; [ -n "$$ip" ] || ip="CHANGE_ME_HOST_IP"; \
	[ -e $(INV) ] || { python3 $(CURDIR)/scripts/render_clean_template.py $(INV).example $(INV); echo "created $(INV) from example (comments stripped)"; }; \
	g="$(ANS_DIR)/inventory/group_vars/$$unit"; mkdir -p "$$g"; \
	if [ ! -s "$$g/main.yml" ]; then \
		python3 $(CURDIR)/scripts/render_clean_template.py "$$g/main.yml.example" "$$g/main.yml"; \
		echo "cluster policy created: $$g/main.yml"; \
	else \
		echo "cluster policy exists: $$g/main.yml"; \
	fi; \
	d="$(ANS_DIR)/inventory/host_vars/$$host"; mkdir -p "$$d"; \
	if [ ! -s "$$d/main.yml" ]; then \
		python3 $(CURDIR)/scripts/render_clean_template.py $(ANS_DIR)/inventory/host_vars/example/main.yml "$$d/main.yml"; \
		echo "host config created: $$d/main.yml"; \
	else \
		echo "host config exists: $$d/main.yml"; \
	fi; \
	if [ ! -s "$$d/vault.yml" ]; then \
		python3 $(CURDIR)/scripts/render_clean_template.py --strip-blank-lines $(ANS_DIR)/inventory/host_vars/example/vault.yml.example "$$d/vault.yml"; \
		ansible-vault encrypt "$$d/vault.yml"; \
		echo "encrypted host vault created: $$d/vault.yml"; \
	else \
		echo "host vault exists: $$d/vault.yml"; \
	fi; \
	python3 $(CURDIR)/scripts/ensure_inventory_host.py $(INV) "$$host" --group "$$unit" --ansible-host "$$ip" $(if $(FORCE),--force); \
	printf '%s\n' \
		"" \
		"Scaffold ready: $(INV) (host $$host in cluster $$unit, ansible_host: $$ip)" \
		"                $$d/main.yml + $$d/vault.yml (encrypted) + $$g/main.yml (cluster policy)" \
		"next: fill in your real values — make vault-edit VAULT_FILE=$$d/vault.yml" \
		"      and the cluster policy ($$g/main.yml: terraform_env / api_endpoint_*)" \
		"      then: make host-bootstrap / make pve"

vault-init: ## One-time: generate the vault password (idempotent)
	@mkdir -p $(dir $(ANSIBLE_VAULT_PASSWORD_FILE))
	@if [ ! -s $(ANSIBLE_VAULT_PASSWORD_FILE) ]; then \
		openssl rand -base64 32 > $(ANSIBLE_VAULT_PASSWORD_FILE); \
		chmod 600 $(ANSIBLE_VAULT_PASSWORD_FILE); \
		echo "vault password generated: $(ANSIBLE_VAULT_PASSWORD_FILE) (BACK IT UP in a password manager)"; \
	fi
	@test "$$(wc -c < $(ANSIBLE_VAULT_PASSWORD_FILE))" -ge 44 || { echo "ERROR: vault password too weak"; exit 1; }
	@f=""; \
	for c in $$(find "$(ANS_DIR)/inventory" -type f -name 'vault*.yml' 2>/dev/null); do \
		if head -c 16 "$$c" | grep -q 'ANSIBLE_VAULT'; then f="$$c"; break; fi; \
	done; \
	if [ -n "$$f" ] && command -v ansible-vault >/dev/null 2>&1; then \
		ansible-vault view "$$f" >/dev/null 2>&1 \
			|| { printf '%s\n' "$(VAULT_PASSWORD_HINT)" >&2; exit 1; }; \
	fi

vault-edit: vault-init ## Edit a per-host vault (keys re-sorted alphabetically; refuses a save when the vault changed during the edit; VAULT_FILE=<path>)
	@f="$(VAULT_FILE)"; \
	test -f "$$f" || { echo "No such vault file: $$f" >&2; exit 1; }; \
	if grep -q 'ANSIBLE_VAULT' "$$f"; then :; else \
		echo "Encrypting plaintext $$f before editing..."; \
		ansible-vault encrypt "$$f" >/dev/null; \
	fi; \
	python3 $(CURDIR)/scripts/edit_vault.py "$$f"

vault-view: vault-init ## View a per-host vault (read-only; VAULT_FILE=<path>)
	@test -f $(VAULT_FILE) || { echo "No such vault file: $(VAULT_FILE)" >&2; exit 1; }
	@printf '\n\033[1m== %s ==\033[0m\n' "$(VAULT_FILE)"
	@if grep -q 'ANSIBLE_VAULT' $(VAULT_FILE); then \
		ansible-vault view $(VAULT_FILE) 2>/dev/null \
			|| { printf '%s\n' "$(VAULT_PASSWORD_HINT)" >&2; exit 1; }; \
	else cat $(VAULT_FILE); fi

deploy: host-bootstrap apply ## End-to-end: PVE host bootstrap -> Terraform apply; REFRESH=1 refreshes host keys first; REBUILD=1 after a host rebuild
	@echo "deploy done: PVE host + VM fleet provisioned"

.PHONY: validate-knobs
validate-knobs: vault-init
	@if [ -f $(INV) ]; then $(ANS_PLAY) -i $(INV) $(ANS_DIR)/playbooks/validate_knobs.yml; else echo "validate-knobs: $(INV) missing, skipped"; fi
