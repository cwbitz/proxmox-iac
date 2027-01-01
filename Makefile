SHELL := /bin/bash

SUPPORTED_MAKE_VARS := ANSIBLE_FLAGS ANSIBLE_PYTHON ANSIBLE_VAULT_PASSWORD_FILE ANS_DIR ANS_PLAY CLUSTER CURDIR DEPLOY_ARG DEPLOY_GROUP DEPLOY_HOSTS DEPLOY_LIST EFFECTIVE_HOST ENVS_DIR FORCE FORCE_PRUNE HELP_TARGETS HOME HOST HOST_ARG HOST_LIST HOST_LITERAL_BAD HOST_RETURNED_VAULT_KEYS HOST_SINGLE_GUARD INV INVENTORY_HOST_COUNT IP KEYCHAIN_AGENT KEYCHAIN_ASSET KEYCHAIN_BIN KEYCHAIN_CACHE KEYCHAIN_PIN KEYCHAIN_SHA256 KEYCHAIN_URL KEYCHAIN_VERSION KNOWN_HOSTS MAKE MAKECMDGOALS MAKEFILE_LIST PY ROTATE_APPLY ROTATE_POSITIONAL ROTATE_SECRETS SECRET SHELL SSHPASS_BIN SSH_AGENT_ENV SSH_AGENT_FORCE SSH_AGENT_KEYS_MAP SSH_AGENT_LOAD_PLAYBOOK SSH_AGENT_PREPARE SSH_AGENT_PROBE SSH_AGENT_RUN STATE_BACKEND STATE_ENC STATE_KEY_FILE STATE_KEY_GUARD TAGS TAGS_ARG TF_BACKEND TF_DIR TF_LOCK TF_LOCK_SAVED TF_TOOL UNIT_DIR VAULT_PASSWORD_HINT VM VMS_INVENTORY VMS_NODE_HOST_MAP comma key mktemp secret v
UNKNOWN_MAKE_VARS := $(filter-out $(SUPPORTED_MAKE_VARS),$(foreach v,$(.VARIABLES),$(if $(filter command line,$(origin $(v))),$(v))))
ifneq ($(UNKNOWN_MAKE_VARS),)
$(error unsupported variable(s): $(UNKNOWN_MAKE_VARS))
endif

.DEFAULT_GOAL := help

TF_BACKEND ?= tofu
TF_DIR     := terraform
ENVS_DIR   := $(TF_DIR)/envs
CLUSTER    ?= pve_cluster_1
UNIT_DIR   := $(ENVS_DIR)/$(CLUSTER)
export TG_TF_PATH := $(TF_BACKEND)

TAGS ?=

HOST_RETURNED_VAULT_KEYS := vault_pve_exporter_token_secret
KNOWN_HOSTS ?= $(HOME)/.ssh/known_hosts
VMS_NODE_HOST_MAP ?=
VMS_INVENTORY := $(CURDIR)/scripts/vm_inventory_dynamic.py

STATE_BACKEND ?= local
export STATE_BACKEND

STATE_KEY_FILE ?= $(HOME)/.config/projects/proxmox-iac/state_encryption_passphrase

STATE_ENC ?= pbkdf2
export STATE_ENC

TF_TOOL       := $(notdir $(TF_BACKEND))
TF_LOCK       := $(UNIT_DIR)/.terraform.lock.hcl
TF_LOCK_SAVED := $(TF_DIR)/.terraform.lock.hcl.$(if $(filter tofu,$(TF_TOOL)),opentofu,terraform)
ifeq ($(TF_TOOL),tofu)
STATE_KEY_GUARD := test -s "$(STATE_KEY_FILE)" || { echo "ERROR: OpenTofu state encryption passphrase missing: $(STATE_KEY_FILE)"; echo "Run 'make key' first (and back it up)."; exit 1; }
else
STATE_KEY_GUARD := true
endif

ANS_DIR  := ansible
ANS_PLAY := ansible-playbook
INV      := $(ANS_DIR)/inventory/hosts.yml

export ANSIBLE_VAULT_PASSWORD_FILE := $(HOME)/.config/projects/proxmox-iac/ansible_vault_password

HOST    ?=
VM      ?=
FORCE ?=
FORCE_PRUNE := $(if $(filter dry-run,$(MAKECMDGOALS)),0,1)
IP      ?=

comma := ,
HOST_LITERAL_BAD = $(strip $(findstring *,$(HOST))$(findstring ?,$(HOST))$(findstring [,$(HOST))$(findstring ],$(HOST))$(findstring !,$(HOST))$(findstring :,$(HOST)))
$(if $(HOST_LITERAL_BAD),$(error HOST must be comma-separated literal host names (no Ansible pattern syntax); got '$(HOST)'))
$(if $(word 2,$(HOST)),$(error HOST must be comma-separated literal host names (no spaces); got '$(HOST)'))
HOST_LIST = $(strip $(subst $(comma), ,$(HOST)))
VM_LITERAL_BAD = $(strip $(findstring *,$(VM))$(findstring ?,$(VM))$(findstring [,$(VM))$(findstring ],$(VM))$(findstring !,$(VM))$(findstring :,$(VM)))
$(if $(VM_LITERAL_BAD),$(error VM must be comma-separated literal guest names (no Ansible pattern syntax); got '$(VM)'))
$(if $(word 2,$(VM)),$(error VM must be comma-separated literal guest names (no spaces); got '$(VM)'))
VM_LIST = $(strip $(subst $(comma), ,$(VM)))
HOST_ARG = $(if $(HOST),--limit '$(HOST):localhost',)
HOST_SINGLE_GUARD = test "$$(printf '%s' '$(HOST_LIST)' | wc -w)" -le 1 || { echo "ERROR: this target needs exactly one HOST; got '$(HOST)'." >&2; exit 2; }
DEPLOY_GROUP := all_clusters
DEPLOY_HOSTS  = $(if $(HOST),$(HOST),$(shell python3 $(CURDIR)/scripts/deploy_hosts.py $(INV) $(DEPLOY_GROUP) 2>/dev/null))
DEPLOY_ARG    = $(if $(DEPLOY_HOSTS),--limit '$(DEPLOY_HOSTS):localhost',)
DEPLOY_LIST   = $(strip $(subst $(comma), ,$(DEPLOY_HOSTS)))
EFFECTIVE_HOST = $(if $(HOST),$(HOST),$(shell ansible-inventory -i $(INV) --list 2>/dev/null | python3 -c 'import json,sys; h=list(json.load(sys.stdin).get("_meta",{}).get("hostvars",{}) or {}); print(h[0] if len(h)==1 else "")'))
INVENTORY_HOST_COUNT = $(or $(shell ansible-inventory -i $(INV) --list 2>/dev/null | python3 -c 'import json,sys; print(len(json.load(sys.stdin).get("_meta",{}).get("hostvars",{}) or {}))' 2>/dev/null),0)

$(foreach v,HOST IP CLUSTER VM,$(if $(filter environment,$(origin $(v))),$(warning $(v) is inherited from the environment; pass $(v)=... explicitly if unintended)))

VAULT_PASSWORD_HINT := ERROR: Ansible Vault cannot decrypt this file - the password in $(ANSIBLE_VAULT_PASSWORD_FILE) is missing or incorrect. Restore the original password, or re-encrypt the vault file with the current one.

TAGS_ARG = $(if $(TAGS),--tags $(TAGS),)
ANSIBLE_FLAGS = $(DEPLOY_ARG) $(TAGS_ARG)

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
SSH_AGENT_KEYS_MAP ?= users
export SSH_AGENT_KEYS_MAP
export SSH_AGENT_ENV
export SSH_AGENT_KEYCHAIN_BIN  := $(KEYCHAIN_BIN)
export SSH_AGENT_ANS_PLAY      := $(ANS_PLAY)
export SSH_AGENT_INVENTORY     := $(INV)
export SSH_AGENT_LOAD_PLAYBOOK := $(ANS_DIR)/playbooks/ssh_agent_load.yml

SSH_AGENT_PROBE := ansible-inventory -i $(INV) --list 2>/dev/null | python3 -c "import json,os,sys; m=os.environ.get('SSH_AGENT_KEYS_MAP','users'); vs=json.load(sys.stdin).get('_meta',{}).get('hostvars',{}); ks={os.path.expanduser(p) for h in vs.values() for i in ((h.get(m) or {}).values()) for p in [((((i or {}).get('ssh') or {}).get('private_key') or ''))] if p}; sys.exit(0 if any(os.path.isfile(k) and (os.stat(k).st_mode & 0o077) for k in ks) else 1)"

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

HELP_TARGETS := install prep edit view rotate set \
                pve fleet configure deploy \
                help

.PHONY: help restore save key init fmt plan destroy tf-lint tf-docs \
        agent-setup install prep bootstrap hostkeys fleet configure pve upgrade deploy \
        nixos-images nixos-sync ssh-agent-load vault-init edit view

.PHONY: ensure-python ensure-sshpass ensure-passlib ensure-ansible-collections \
        ensure-keychain keychain-fetch verify-keychain-pin lint \
        install-sshpass-local install-passlib-local check-ssh-agent \
        agent-needed agent-prepare

help: ## Show this help
	@printf '\nUsage: make <target> [VAR=value ...]\n\n'
	@printf 'CLUSTER=<name> selects the Terraform cluster (default pve_cluster_1).\n'
	@printf 'HOST=<name> selects the Ansible hosts; VM=<guest> selects specific runtime-managed guests for configure.\n\n'
	@awk -v order="$(HELP_TARGETS)" 'BEGIN { FS=":.*?## "; n=split(order, a, " "); for (i=1;i<=n;i++) rank[a[i]]=i } \
		/^[a-zA-Z0-9_-]+:.*?## / { if ($$1 in rank) desc[$$1]=$$2 } \
		END { for (i=1;i<=n;i++) { t=a[i]; if (t in desc) printf "  \033[36m%-25s\033[0m %s\n", t, desc[t] } }' \
		$(MAKEFILE_LIST)
	@printf '\n'

restore: ## Restore the cluster's saved provider lock for the current tool
	@mkdir -p "$(UNIT_DIR)"
	@if [ -f "$(TF_LOCK_SAVED)" ]; then cp "$(TF_LOCK_SAVED)" "$(TF_LOCK)"; echo "lock: restored $(TF_LOCK_SAVED) -> $(TF_LOCK)"; else echo "lock: no saved lock for '$(TF_TOOL)' (init will create one)"; fi

save: ## Save the cluster's active provider lock for the current tool
	@if [ -f "$(TF_LOCK)" ]; then cp "$(TF_LOCK)" "$(TF_LOCK_SAVED)"; echo "lock: saved $(TF_LOCK) -> $(TF_LOCK_SAVED)"; else echo "lock: nothing to save at $(TF_LOCK)"; fi

key: ## Generate the state encryption passphrase outside the repo (never overwritten); STATE_KEY_FILE=<path>
	@mkdir -p $(dir $(STATE_KEY_FILE))
	@if [ ! -s "$(STATE_KEY_FILE)" ]; then \
		openssl rand -base64 48 > "$(STATE_KEY_FILE)"; \
		chmod 600 "$(STATE_KEY_FILE)"; \
		echo "state encryption passphrase generated: $(STATE_KEY_FILE) (BACK IT UP)"; \
	else \
		echo "state encryption passphrase exists: $(STATE_KEY_FILE)"; \
	fi

init: restore ## Initialise the cluster; only needed to switch TF_BACKEND, STATE_BACKEND or STATE_ENC (plan, fleet and destroy do it)
	@$(STATE_KEY_GUARD)
	terragrunt --working-dir $(UNIT_DIR) run -- init

fmt: ## Format all Terraform code + Terragrunt HCL
	$(TF_BACKEND) fmt -recursive $(TF_DIR)
	cd $(TF_DIR) && terragrunt hcl format

tf-lint: ## Lint Terraform (tflint; offline language ruleset)
	tflint --chdir=$(TF_DIR) --recursive --config "$(CURDIR)/.tflint.hcl"

tf-docs: ## Regenerate the node module README (terraform-docs)
	terraform-docs --config .terraform-docs.yml $(TF_DIR)/stacks/cluster/modules/node

plan: agent-prepare init ## Show the cluster plan without changing anything
	@$(SSH_AGENT_RUN) terragrunt --working-dir $(UNIT_DIR) run -- plan

destroy: agent-prepare init ## Destroy every resource of the cluster
	@$(SSH_AGENT_RUN) terragrunt --working-dir $(UNIT_DIR) run -- destroy

fleet: agent-prepare init ## Create/update the cluster's VM fleet and per-VM backup jobs
	@$(SSH_AGENT_RUN) terragrunt --working-dir $(UNIT_DIR) run -- apply -auto-approve
	@echo "fleet done: VM fleet and per-VM backup jobs applied"

bootstrap: vault-init rebuild-reset validate-knobs install hostkeys agent-prepare ## Bootstrap: probe root/iac and create the iac automation account; HOST=<name>, TAGS=<tags>
	@test -n "$(DEPLOY_HOSTS)" || { echo "ERROR: inventory group $(DEPLOY_GROUP) has no hosts." >&2; exit 1; }
	@echo ""
	@echo "!! Bootstrap probes each PVE host: iac (password/key) -> root (password/key) -> admin (key/password + password sudo)"
	@echo "!! Root PASSWORD (fresh host): vault_user_root_pam_password in host_vars/<host>/vault.yml"
	@echo "!! KEY auth uses the Keychain ssh-agent (started automatically when needed)"
	@echo ""
	@$(SSH_AGENT_RUN) $(ANS_PLAY) -i $(INV) $(ANS_DIR)/playbooks/bootstrap.yml $(ANSIBLE_FLAGS)

pve: bootstrap ## Converge the PVE host: baseline, guarded upgrade, NUT and PBS; HOST=<name>, TAGS=<tags>
	@$(SSH_AGENT_RUN) $(ANS_PLAY) -i $(INV) $(ANS_DIR)/playbooks/site.yml $(ANSIBLE_FLAGS)


configure: vault-init agent-prepare ## Apply the guest runtime modules over SSH; HOST=<pve-host>, VM=<guest>
	@set -e; \
	export VMS_UNIT_DIRS='$(CURDIR)/$(UNIT_DIR)' VMS_NODE_HOST_MAP='$(VMS_NODE_HOST_MAP)' VMS_HOST_VARS_DIR='$(CURDIR)/$(ANS_DIR)/inventory/host_vars'; \
	guests="$$(ansible-inventory -i $(VMS_INVENTORY) --list \
		| HOSTS='$(HOST_LIST)' VMS='$(VM_LIST)' python3 -c 'import json,os,sys; host_sel=set(os.environ["HOSTS"].split()); vm_sel=set(os.environ["VMS"].split()); hv=json.load(sys.stdin).get("_meta",{}).get("hostvars",{}); print(",".join(sorted(n for n,v in hv.items() if (not host_sel or v.get("pve_host") in host_sel) and (not vm_sel or n in vm_sel))))')"; \
	test -n "$$guests" || { \
		if [ -n "$(VM)" ] && [ -n "$(HOST)" ]; then \
			echo "ERROR: VM '$(VM)' is not a runtime-managed guest on HOST '$(HOST)' in the dynamic VM inventory (check the vms map, host_vars/<pve_host>/vms/<guest>/main.yml and VMS_NODE_HOST_MAP)." >&2; \
		elif [ -n "$(VM)" ]; then \
			echo "ERROR: VM '$(VM)' is not a runtime-managed guest in the dynamic VM inventory (check the vms map, host_vars/<pve_host>/vms/<guest>/main.yml and VMS_NODE_HOST_MAP)." >&2; \
		elif [ -n "$(HOST)" ]; then \
			echo "ERROR: HOST='$(HOST)' owns no guest in the dynamic VM inventory (check pve_host values and VMS_NODE_HOST_MAP)." >&2; \
		else \
			echo "ERROR: the dynamic VM inventory has no guests (check host_vars/<pve_host>/vms/<guest>/main.yml)." >&2; \
		fi; exit 1; }; \
	$(SSH_AGENT_RUN) $(ANS_PLAY) -i $(INV) -i $(VMS_INVENTORY) $(ANS_DIR)/playbooks/vms.yml --limit $$guests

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

agent-prepare: ensure-keychain
	$(SSH_AGENT_PREPARE)

plan: SSH_AGENT_FORCE := 1
fleet: SSH_AGENT_FORCE := 1
destroy: SSH_AGENT_FORCE := 1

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
		echo "    ansible/roles/host/files/mapping_bridge.py        (passthrough mapping bridge)"; \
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

install: ensure-python ensure-sshpass ensure-passlib ensure-ansible-collections ensure-keychain ## Install the pinned toolchain, Ansible collections and control-node dependencies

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
	python3 scripts/rotate_vault.py --check-policy rotate_policy.yml
	python3 scripts/check_host_keys.py
	python3 scripts/check_repo_privacy.py
	python3 scripts/check_script_modes.py
	gitleaks dir . --config .gitleaks.toml --no-banner --redact

.PHONY: rebuild-reset
rebuild-reset: vault-init
	@set -e; if [ -n "$(FORCE)" ]; then \
		echo "FORCE=1: a changed host key will be accepted, cached facts and generated state are dropped"; \
		rm -rf .cache/facts; \
		if [ "$(FORCE_PRUNE)" != "1" ]; then \
			echo "           leaving host-returned vault secrets untouched"; \
		else \
			hosts="$(DEPLOY_LIST)"; \
			set -- $$hosts; \
			if [ "$$#" -ne 1 ]; then \
				if [ "$$#" -eq 0 ]; then \
					echo "ERROR: FORCE=1 could not resolve a host from $(INV) (the inventory is empty)." >&2; \
				else \
					echo "ERROR: FORCE=1 requires a single HOST=<name> to prune host-returned vault secrets (the selection has $$# hosts)." >&2; \
				fi; \
				exit 1; \
			fi; \
			host="$$1"; \
			if ! ansible-inventory -i $(INV) --list 2>/dev/null | H="$$host" python3 -c 'import json,os,sys; h=json.load(sys.stdin).get("_meta",{}).get("hostvars",{}); sys.exit(0 if os.environ["H"] in h else 1)'; then \
				echo "ERROR: FORCE=1 HOST=$$host is not an exact inventory host." >&2; exit 1; \
			fi; \
			vault="$(ANS_DIR)/inventory/host_vars/$$host/vault.yml"; \
			if [ -f "$$vault" ]; then \
				python3 scripts/prune_rebuild_secrets.py "$$vault" \
					--backup-dir "backup/vaults/$$host" \
					$(foreach key,$(HOST_RETURNED_VAULT_KEYS),--key $(key)); \
			else \
				echo "           no vault at $$vault; nothing to prune"; \
			fi; \
		fi; \
	fi

.PHONY: hostkeys
hostkeys: vault-init
	@set -e; \
	nh="$(KNOWN_HOSTS)"; mkdir -p "$$(dirname "$$nh")"; tmp=$$(mktemp); targets=$$(mktemp); tsv=$$(mktemp); pub=$$(mktemp); failures=0; \
	trap 'rm -f "$$tmp" "$$targets" "$$tsv" "$$pub"' EXIT; \
	if [ -f "$$nh" ]; then cp "$$nh" "$$tmp"; else : > "$$tmp"; fi; \
	$(ANS_PLAY) -i $(INV) $(ANS_DIR)/playbooks/host_keys.yml -e host_keys_out="$$targets" -e host_keys_hosts='$(DEPLOY_HOSTS)' >/dev/null; \
	python3 -c 'import json,sys; [print("{}\t{}\t{}".format(t["name"],t["host"],t["port"])) for t in json.load(open(sys.argv[1]))]' "$$targets" > "$$tsv"; \
	mv "$$tsv" "$$targets"; \
	test -s "$$targets" || { echo "ERROR: no hosts resolved from the inventory."; exit 1; }; \
	while IFS=$$'\t' read -r name host port; do \
		[ -n "$$name" ] || continue; \
		echo "host key: $$name ($$host:$$port)"; \
		keys=""; \
		for attempt in 1 2 3 4 5; do \
			keys="$$(ssh-keyscan -T 5 -p "$$port" "$$host" 2>/dev/null | awk '$$2 ~ /^(ssh|ecdsa)-/')" || true; \
			[ -n "$$keys" ] && break; \
			[ "$$attempt" -eq 5 ] || sleep 2; \
		done; \
		if [ -z "$$keys" ]; then \
			echo "ERROR: ssh-keyscan returned no host key for $$host:$$port; entry left unchanged" >&2; failures=1; continue; \
		fi; \
		if [ "$$port" = "22" ]; then key="$$host"; else key="[$$host]:$$port"; fi; \
		old=$$(ssh-keygen -F "$$key" -f "$$tmp" 2>/dev/null | tr -d '\r' | awk '!/^#/ && NF {print $$2" "$$3}' | sort -u); \
		new=$$(printf '%s\n' "$$keys" | tr -d '\r' | awk '{print $$2" "$$3}' | sort -u); \
	printf '%s\n' "$$keys" | awk '{print $$2" "$$3}' > "$$pub"; \
	ssh-keygen -lf "$$pub" 2>/dev/null | sed 's/^/  fingerprint: /' >&2 || true; \
		if [ -n "$$old" ] && [ -n "$$(comm -23 <(printf '%s\n' "$$old") <(printf '%s\n' "$$new"))" ]; then \
			if [ "$(FORCE)" != "1" ]; then \
				echo "ERROR: host key changed for $$key; verify the fingerprint, then re-run with FORCE=1" >&2; failures=1; continue; \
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
	@echo "!!          For production, target one node at a time: HOST=<name>"
	@echo ""
	@$(SSH_AGENT_RUN) $(ANS_PLAY) -i $(INV) $(ANS_DIR)/playbooks/site.yml -e system_upgrade_require_fresh_install=false --tags upgrade $(HOST_ARG)

nixos-sync: init ## Generate the Terraform -> Nix per-VM NixOS bridge (gitignored; see AGENTS.md -> Conventions)
	@python3 $(ANS_DIR)/nix-flake/scripts/gen_vms.py \
		--tg terragrunt --unit-dir $(UNIT_DIR) \
		--out $(ANS_DIR)/nix-flake/generated/vms.json

nixos-images: vault-init install nixos-sync agent-prepare ## Build NixOS images (shared + per-VM) in a disposable builder LXC and place them for Terraform import
	@$(SSH_AGENT_RUN) $(ANS_PLAY) -i $(INV) $(ANS_DIR)/playbooks/nixos_templates.yml $(ANSIBLE_FLAGS)

prep: vault-init ## Scaffold a PVE host: inventory entry, host_vars and cluster policy; HOST=<name> defaults to the single inventory host, else pve-node-1; FORCE=1 overwrites
	@$(HOST_SINGLE_GUARD); host="$(EFFECTIVE_HOST)"; \
	if [ -z "$$host" ] && [ "$(INVENTORY_HOST_COUNT)" -gt 1 ]; then \
		echo "ERROR: $(INV) holds $(INVENTORY_HOST_COUNT) hosts; pass HOST=<name>." >&2; exit 1; \
	fi; \
	[ -n "$$host" ] || host="pve-node-1"; \
	unit="$(CLUSTER)"; \
	ip="$(IP)"; [ -n "$$ip" ] || ip="CHANGE_ME_HOST_IP"; \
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
		"next: fill in your real values — make edit HOST=$$host" \
		"      and the cluster policy ($$g/main.yml: terraform_env / api_endpoint_*)" \
		"      then: make deploy"

vault-init:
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

edit: vault-init ## Edit one host's vault, keys sorted; HOST=<name> required when the inventory has several hosts
	@$(HOST_SINGLE_GUARD); f="$(ANS_DIR)/inventory/host_vars/$(EFFECTIVE_HOST)/vault.yml"; \
	test -n "$(EFFECTIVE_HOST)" || { echo "ERROR: cannot determine the host (several hosts in the inventory); pass HOST=<name>." >&2; exit 1; }; \
	test -f "$$f" || { echo "No such vault file: $$f" >&2; exit 1; }; \
	if grep -q 'ANSIBLE_VAULT' "$$f"; then :; else \
		echo "Encrypting plaintext $$f before editing..."; \
		ansible-vault encrypt "$$f" >/dev/null; \
	fi; \
	python3 $(CURDIR)/scripts/edit_vault.py "$$f"

view: vault-init ## Print one host's vault; HOST=<name> required when the inventory has several hosts
	@$(HOST_SINGLE_GUARD); f="$(ANS_DIR)/inventory/host_vars/$(EFFECTIVE_HOST)/vault.yml"; \
	test -n "$(EFFECTIVE_HOST)" || { echo "ERROR: cannot determine the host (several hosts in the inventory); pass HOST=<name>." >&2; exit 1; }; \
	test -f "$$f" || { echo "No such vault file: $$f" >&2; exit 1; }; \
	printf '\n\033[1m== %s ==\033[0m\n' "$$f"; \
	if grep -q 'ANSIBLE_VAULT' "$$f"; then \
		ansible-vault view "$$f" 2>/dev/null \
			|| { printf '%s\n' "$(VAULT_PASSWORD_HINT)" >&2; exit 1; }; \
	else cat "$$f"; fi

deploy: pve fleet ## Converge the PVE host, then create/update the cluster's VM fleet; HOST=<name> narrows the Ansible half (test hosts are skipped unless named), FORCE=1 after a rebuild
	@echo "deploy done: PVE host + VM fleet provisioned"

.PHONY: validate-knobs
validate-knobs: vault-init
	@if [ -f $(INV) ]; then $(ANS_PLAY) -i $(INV) $(ANS_DIR)/playbooks/validate_knobs.yml; else echo "validate-knobs: $(INV) missing, skipped"; fi

SECRET ?=
ROTATE_POSITIONAL := $(filter-out rotate,$(MAKECMDGOALS))
ROTATE_SECRETS := $(strip $(subst $(comma), ,$(SECRET)) $(ROTATE_POSITIONAL))
ifneq ($(filter rotate,$(MAKECMDGOALS)),)
$(foreach secret,$(ROTATE_POSITIONAL),$(eval $(secret):; @:))
endif
ROTATE_APPLY := pve
POLICY := rotate_policy.yml

.PHONY: rotate
rotate: vault-init ## Rotate eligible vault secrets per rotate_policy.yml; make rotate <SECRET>... HOST=<host> (default: all eligible)
	@set -e; hosts="$(strip $(subst $(comma), ,$(DEPLOY_HOSTS)))"; set -- $$hosts; if [ "$$#" -ne 1 ]; then echo "ERROR: rotate needs exactly one HOST; pass HOST=<host>." >&2; exit 2; fi; host="$$1"; \
	python3 $(CURDIR)/scripts/rotate_vault.py "$(ANS_DIR)/inventory/host_vars/$$host/vault.yml" \
		--policy "$(POLICY)" \
		--backup-dir "backup/vaults/$$host" \
		--host "$$host" \
		--inventory "$(INV)" \
		$(if $(ROTATE_SECRETS),--keys "$(ROTATE_SECRETS)") \
		--apply "$(MAKE) --no-print-directory $(ROTATE_APPLY) HOST=$$host"

SET_APPLY := pve
SET_POSITIONAL := $(if $(filter set,$(MAKECMDGOALS)),$(filter-out set,$(MAKECMDGOALS)),)
SET_SECRETS := $(strip $(subst $(comma), ,$(SECRET)) $(SET_POSITIONAL))
ifneq ($(filter set,$(MAKECMDGOALS)),)
$(foreach secret,$(SET_POSITIONAL),$(eval $(secret):; @:))
endif

.PHONY: set
set: vault-init ## Set vault secrets from hidden input, then apply; make set <VAULT>... HOST=<host>
	@set -e; hosts="$(strip $(subst $(comma), ,$(DEPLOY_HOSTS)))"; set -- $$hosts; if [ "$$#" -ne 1 ]; then echo "ERROR: set needs exactly one HOST; pass HOST=<host>." >&2; exit 2; fi; host="$$1"; \
	python3 $(CURDIR)/scripts/set_vault_secret.py "$(ANS_DIR)/inventory/host_vars/$$host/vault.yml" \
		--policy "$(POLICY)" \
		--backup-dir "backup/vaults/$$host" \
		--host "$$host" \
		--inventory "$(INV)" \
		--keys "$(SET_SECRETS)" \
		--apply "$(MAKE) --no-print-directory $(SET_APPLY) HOST=$$host"
