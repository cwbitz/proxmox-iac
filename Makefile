SHELL := /bin/bash
.DEFAULT_GOAL := help

TF       ?= tofu
TG       ?= terragrunt
TF_DIR   := terraform
# Terraform units (env-per-unit): each unit = one independent PVE cluster/node
# with its own state. Default unit is ENV=pve_cluster_1. Terragrunt runs the unit's
# shared stack and generates the per-unit backend/encryption files.
ENVS_DIR := $(TF_DIR)/envs
ENV      ?= pve_cluster_1
UNIT_DIR := $(ENVS_DIR)/$(ENV)
# Terragrunt runs the selected Terraform/OpenTofu binary (TF=tofu|terraform).
export TG_TF_PATH := $(TF)

# Extra Ansible vars appended to every playbook invocation, e.g.
#   make host-bootstrap ANS_EXTRA='-e pbs_datastore_format_force=true'
ANS_EXTRA ?=

# Refresh SSH host keys before connecting (REFRESH=1). Useful after a PVE host
# is rebuilt: its new host key would otherwise fail the "host key changed"
# check. hostkey-init scans every inventory host and (re)writes its key into
# the control node's known_hosts. deploy/host-bootstrap call it when set.
REFRESH ?=
# known_hosts file to write (control node). Defaults to OpenSSH's user file.
KNOWN_HOSTS ?= $(HOME)/.ssh/known_hosts

# State backend selection: `local` (default) or `s3` (AWS S3 / MinIO / any
# S3-compatible). Consumed by terraform/root.hcl, which generates the per-unit
# backend.tf. Export so every `terragrunt` invocation sees it.
TF_BACKEND ?= local
export TF_BACKEND

# OpenTofu state-encryption passphrase (outside the repo; `make state-key`).
STATE_KEY_FILE ?= $(HOME)/.config/projects/proxmox-iac/state_encryption_passphrase

# OpenTofu client-side state/plan encryption key provider. `pbkdf2` (local
# passphrase) is the DEFAULT; `openbao` (remote self-hosted KMS via the Transit
# engine) is an opt-in alternative (NOT wired by default). Transition templates
# swap between them and plaintext (for Terraform):
#   pbkdf2-migrate / pbkdf2-rollback        plaintext <-> pbkdf2
#   openbao-migrate / openbao-rollback      plaintext <-> openbao
#   pbkdf2-to-openbao / openbao-to-pbkdf2   pbkdf2 <-> openbao (key rollover)
# Consumed by terraform/root.hcl, which generates each unit's encryption.auto.tofu
# from the committed terraform/templates/encryption.<name>.tofu.tpl.
ENCRYPTION ?= pbkdf2
export ENCRYPTION

# Per-tool provider lock (Terraform vs OpenTofu). The saved copy is canonical;
# `lock-restore` copies it into the unit dir (ENV=<unit>).
TF_TOOL       := $(notdir $(TF))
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

# Ansible Vault password file (outside the repo), exported under Ansible's own
# env-var name so every ansible-* invocation picks it up.
export ANSIBLE_VAULT_PASSWORD_FILE := $(HOME)/.config/projects/proxmox-iac/ansible_vault_password
# Vault used by vault-edit / vault-view when VAULT_FILE is not given: the per-host
# vault is auto-detected; pass VAULT_FILE=<path> explicitly when several hosts exist.
VAULT_FILE ?= $(shell ls -1d $(ANS_DIR)/inventory/host_vars/*/vault.yml 2>/dev/null | grep -v /example/ | head -1)

# Operator knobs for `host-init` (command-line inputs; a value inherited from the
# environment is called out, because make lets an environment variable win over
# the file default silently).
HOST    ?=
UNIT    ?=
HOST_IP ?=
$(foreach v,HOST UNIT HOST_IP,$(if $(filter environment,$(origin $(v))),$(warning $(v) is inherited from the environment; pass $(v)=... explicitly if unintended)))

# Unified operator hint, printed only when a vault command cannot decrypt a
# file (the vault password is missing or does not match).
VAULT_PASSWORD_HINT := ERROR: Ansible Vault cannot decrypt this file - the password in $(ANSIBLE_VAULT_PASSWORD_FILE) is missing or incorrect. Restore the original password, or re-encrypt the vault file with the current one.

# ------------------------------------------------ SSH agent (Keychain 3) ----
# The control node's long-running ssh-agent is provided by Keychain 3 (single
# pinned zipapp); no system ssh-agent management. Version + SHA256 live in
# keychain.pin and are kept in sync by Renovate (github-release-attachments).
# The agent runs on the CONTROL NODE only; PVE host keys are loaded into it by
# the ssh-agent-load playbook (which keeps the /mnt/c ssh-add stdin fallback).
KEYCHAIN_PIN     := $(CURDIR)/keychain.pin
KEYCHAIN_VERSION := $(shell awk '!/^#/ && NF {print $$1; exit}' $(KEYCHAIN_PIN))
KEYCHAIN_SHA256  := $(shell awk '!/^#/ && NF {print $$2; exit}' $(KEYCHAIN_PIN) | sed 's/^sha256://')
KEYCHAIN_URL     ?= https://github.com/danielrobbins/keychain/releases/download/$(KEYCHAIN_VERSION)/keychain-$(KEYCHAIN_VERSION).pyz
KEYCHAIN_BIN     ?= $(HOME)/.local/bin/keychain
KEYCHAIN_CACHE   ?= $(HOME)/.cache/proxmox-iac
KEYCHAIN_ASSET   := $(KEYCHAIN_CACHE)/keychain-$(KEYCHAIN_VERSION).pyz
# Start (or reuse) the Keychain agent in the CURRENT shell; --eval prints the
# SSH_AUTH_SOCK / SSH_AGENT_PID exports on stdout (banner goes to stderr).
KEYCHAIN_AGENT   := eval "$$($(KEYCHAIN_BIN) agent start --eval --quiet 2>/dev/null)"

export ANSIBLE_HOST_KEY_CHECKING = False
export ANSIBLE_CONFIG := $(ANS_DIR)/ansible.cfg

# ------------------------------------------------ shared ssh-agent runner ----
# Identical across the 5 IaC projects: the generic scripts/run-with-ssh-agent.sh
# is driven by the SSH_AGENT_* environment variables, so only the per-project
# values below differ (the private-key hostvar names, and the inventory/playbook
# paths already defined above). The agent is prepared proactively only when a
# configured key has permissions OpenSSH would refuse (e.g. WSL /mnt/c), and the
# runner retries once on a refused-key failure as a safety net.
SSH_AGENT_ENV   ?= $(HOME)/.cache/iac/ssh-agent.env
SSH_AGENT_RUN   ?= $(CURDIR)/scripts/run-with-ssh-agent.sh
# Per-project fork: hostvars holding the control-node private-key paths.
SSH_AGENT_KEY_VARS ?= vault_host_ansible_ssh_privkey_file vault_host_terraform_ssh_privkey_file vault_host_admin_ssh_privkey_file vault_host_root_ssh_privkey_file
export SSH_AGENT_ENV
export SSH_AGENT_KEYCHAIN_BIN  := $(KEYCHAIN_BIN)
export SSH_AGENT_ANS_PLAY      := $(ANS_PLAY)
export SSH_AGENT_INVENTORY     := $(INV)
export SSH_AGENT_LOAD_PLAYBOOK := $(ANS_DIR)/playbooks/ssh_agent_load.yml

# (shared) Probe: exit 0 when a configured private key has unsafe permissions
# (group/other bits set, e.g. 0777), i.e. OpenSSH would refuse it.
SSH_AGENT_PROBE := ansible-inventory -i $(INV) --list 2>/dev/null | SSH_AGENT_KEY_VARS="$(SSH_AGENT_KEY_VARS)" python3 -c "import json,os,sys; names=os.environ['SSH_AGENT_KEY_VARS'].split(); vs=json.load(sys.stdin).get('_meta',{}).get('hostvars',{}); ks={os.path.expanduser(h.get(v)) for h in vs.values() for v in names if h.get(v)}; sys.exit(0 if any(os.path.isfile(k) and (os.stat(k).st_mode & 0o077) for k in ks) else 1)"

# (shared) Canned recipe: prepare the Keychain ssh-agent. Reuse a loaded agent;
# otherwise start Keychain and load the configured keys. SSH_AGENT_FORCE=1 skips
# the permission probe. Writes SSH_AGENT_ENV for the runner to source.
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

# Public targets, listed by `make help` in this exact order.
HELP_TARGETS := install host-init host-bootstrap hostkey-init vault-init vault-edit vault-view \
                deploy init fmt plan apply destroy \
                lock-restore lock-save state-key tf-lint tf-docs \
                agent-setup ssh-agent-load vm-fleet pve upgrade nixos-sync nixos-images \
                help

.PHONY: help lock-restore lock-save state-key init fmt plan apply destroy tf-lint tf-docs \
        agent-setup install host-init host-bootstrap hostkey-init vm-fleet pve upgrade deploy \
        nixos-images nixos-sync ssh-agent-load vault-init vault-edit vault-view

# Internal helpers (not listed in `make help`; not part of the public interface).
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

init: lock-restore ## Init the unit; ENV=pve_cluster_1, TF=terraform|tofu, TF_BACKEND=local|s3, ENCRYPTION=<provider>
	@$(STATE_KEY_GUARD)
	$(TG) --working-dir $(UNIT_DIR) run -- init

fmt: ## Format all Terraform code + Terragrunt HCL
	$(TF) fmt -recursive $(TF_DIR)
	cd $(TF_DIR) && $(TG) hcl format

tf-lint: ## Lint Terraform (tflint; offline language ruleset)
	tflint --chdir=$(TF_DIR) --recursive --config "$(CURDIR)/.tflint.hcl"

tf-docs: ## Regenerate the node module README (terraform-docs)
	terraform-docs --config .terraform-docs.yml $(TF_DIR)/stacks/cluster/modules/node

plan: init ## Plan the unit (does not touch anything)
	$(TG) --working-dir $(UNIT_DIR) run -- plan

# Terraform needs a loaded agent (bpg provider uses `agent = true`): force the
# proactive prepare, then run through the shared retry-on-refused-key wrapper.
# The prepare is invoked from the recipe (not as a prerequisite) so it cannot be
# deduplicated away when `deploy` also runs an Ansible target in the same call.
apply: agent-ensure init ## Apply the unit (creates VMs + backup jobs)
	@$(SSH_AGENT_RUN) $(TG) --working-dir $(UNIT_DIR) run -- apply -auto-approve

destroy: agent-ensure init ## Destroy all resources of the unit
	@$(SSH_AGENT_RUN) $(TG) --working-dir $(UNIT_DIR) run -- destroy

# End-to-end flows (details in docs/runbooks.md -> Automation Paths):
#   A. host-bootstrap  provision the PVE host (auto-connects root/ansible)
#   B. vm-fleet        alias of apply; create VMs + backup jobs (Terraform)
#   C. Operational upgrade / pve / nixos-images

host-bootstrap: vault-init install agent-fallback ## Path A: PVE host bootstrap (base, upgrade, NUT, PBS-local); ANS_EXTRA=<extra -e vars>; REFRESH=1 refreshes host keys first
	@echo ""
	@echo "!! Connection user is SELECTED PER HOST (localhost probe), trying:"
	@echo "!!   root password -> root agent key -> ansible password -> ansible agent key"
	@echo "!! Root PASSWORD (fresh host, filled once): vault_host_root_password in"
	@echo "!!   host_vars/<host>/vault.yml (make vault-edit)."
	@echo "!! KEY auth uses the Keychain ssh-agent, started automatically when needed"
	@echo "!!   (or run 'make ssh-agent-load' to load keys explicitly)."
	@echo ""
	@if [ -n "$(REFRESH)" ]; then $(MAKE) --no-print-directory hostkey-init; fi
	@$(SSH_AGENT_RUN) $(ANS_PLAY) -i $(INV) $(ANS_DIR)/playbooks/pve.yml $(ANS_EXTRA)

vm-fleet: apply ## Path B: create VMs (equivalent to `apply`; Terraform cloud-init injects users/groups/keys/hardening)
	@echo "vm-fleet done: VMs created; backup jobs + RBAC managed by Terraform"

# Keychain internal helpers. `keychain-fetch` / `verify-keychain-pin` are NOT
# part of the public API; `install` -> `ensure-keychain` is the entry point.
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

# (internal) Diagnostic probe: exit 0 when a configured private key would be
# refused by OpenSSH. Shared across the 5 projects.
agent-needed: vault-init
	@$(SSH_AGENT_PROBE)

# (internal) Prepare the Keychain ssh-agent, probe-gated (Ansible targets).
agent-fallback: ensure-keychain
	$(SSH_AGENT_PREPARE)

# (internal) Prepare the Keychain ssh-agent unconditionally (Terraform targets:
# the bpg provider always needs `agent = true`). Distinct target name so it is
# never deduplicated away when `deploy` also runs an Ansible target.
agent-ensure: ensure-keychain
	$(SSH_AGENT_PREPARE)
agent-ensure: SSH_AGENT_FORCE := 1

# sshpass and passlib are control-node prerequisites. When passwordless sudo is
# unavailable (fully automated runs), fall back to a rootless install:
# sshpass into ~/.local/bin (on PATH) and passlib into the target interpreter's
# site-packages (pip, or apt-get download + dpkg-deb -x), no sudo required.
SSHPASS_BIN  ?= $(HOME)/.local/bin/sshpass

# Interpreter that actually runs `ansible-playbook` (a mise tool venv, a pipx
# venv, or a plain system/user Python). passlib MUST be importable by THIS
# interpreter, not merely by `python3` — mise/pipx give Ansible its own isolated
# venv. Resolve the mise tool path first (mise shims are symlinks to the mise
# binary, so resolving the shim alone is wrong), then read the shebang. Empty
# when Ansible is not installed (the recipe then falls back to `python3`).
ANSIBLE_PYTHON ?= $(shell \
	p=$$(command -v ansible-playbook 2>/dev/null); \
	if command -v mise >/dev/null 2>&1; then m=$$(mise which ansible-playbook 2>/dev/null); [ -n "$$m" ] && p=$$m; fi; \
	if [ -n "$$p" ]; then f=$$(readlink -f "$$p" 2>/dev/null); \
	  if [ -f "$$f" ] && head -c 2 "$$f" | grep -q '#!'; then head -1 "$$f" | sed -n 's|^#! *||; s| .*||p'; fi; fi)

# Internal dependency targets (not part of the public API; `install` calls them).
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

# Install/refresh the pinned Ansible collections into the project-local
# `ansible/collections/` dir (selected by ansible.cfg's `collections_path`, which
# REPLACES the global ~/.ansible/collections; ANSIBLE_CONFIG is exported above).
# ansible-galaxy is idempotent and version-aware: it no-ops when the pinned
# versions are present, and installs/upgrades to the exact requirements.yml pins
# otherwise. Fully automated paths (host-bootstrap / pve / upgrade / lint) rely
# on this, so they do not need an explicit `make install`.
ensure-ansible-collections:
	@ansible-galaxy collection install -r $(ANS_DIR)/requirements.yml

# Internal: apply/destroy gate on a loaded agent; not part of the public API.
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

# (internal) Syntax check + ansible-lint (invoked by CI).
lint: vault-init install
	@for p in $(ANS_DIR)/playbooks/*.yml; do \
		$(ANS_PLAY) --syntax-check -i $(INV) "$$p" || exit 1; \
	done
	@if command -v ansible-lint >/dev/null 2>&1; then \
		ansible-lint -c $(ANS_DIR)/.ansible-lint $(ANS_DIR); \
	else \
		echo "WARN: ansible-lint not installed, skipped"; \
	fi
	# The Terraform unit's tfvars.example must document every declared variable
	# (stdlib-only script).
	python3 scripts/audit_tfvars.py

# Refresh every managed host's SSH host key in the control node's known_hosts
# (removing any stale entry first). Also run automatically when REFRESH=1 is set
# on deploy / host-bootstrap.
.PHONY: hostkey-init
hostkey-init: vault-init ## Refresh every managed host's SSH host key in known_hosts
	@set -e; \
	nh="$(KNOWN_HOSTS)"; mkdir -p "$$(dirname "$$nh")"; tmp=$$(mktemp); \
	$(ANS_PLAY) -i $(INV) $(ANS_DIR)/playbooks/host_keys.yml -e host_keys_out="$$tmp" >/dev/null; \
	mapfile -t lines < <(python3 -c "import json; [print(f\"{t['name']}\t{t['host']}\t{t['port']}\") for t in json.load(open('$$tmp'))]"); \
	rm -f "$$tmp"; \
	if [ "$${#lines[@]}" -eq 0 ]; then echo "ERROR: no hosts resolved from the inventory."; exit 1; fi; \
	for line in "$${lines[@]}"; do \
		name=$$(printf '%s' "$$line" | cut -f1); host=$$(printf '%s' "$$line" | cut -f2); port=$$(printf '%s' "$$line" | cut -f3); \
		echo "host key: $$name ($$host:$$port)"; \
		ssh-keygen -R "$$host" -f "$$nh" >/dev/null 2>&1 || true; \
		if [ "$$port" != "22" ]; then ssh-keygen -R "[$$host]:$$port" -f "$$nh" >/dev/null 2>&1 || true; fi; \
		ssh-keyscan -T 5 -p "$$port" -t rsa,ecdsa,ed25519 "$$host" >> "$$nh" 2>/dev/null || { echo "ERROR: ssh-keyscan failed for $$host:$$port"; exit 1; }; \
	done; \
	echo "host keys refreshed in $$nh"

pve: vault-init install agent-fallback ## PVE host (users, base, upgrade, NUT, PBS-local + storage); ANS_EXTRA=<extra -e vars>
	@$(SSH_AGENT_RUN) $(ANS_PLAY) -i $(INV) $(ANS_DIR)/playbooks/pve.yml $(ANS_EXTRA)

upgrade: vault-init install agent-fallback ## PVE online dist-upgrade (forced; reboots interrupt running VMs)
	@echo ""
	@echo "!! WARNING: 'make upgrade' FORCES dist-upgrade on the target nodes."
	@echo "!!          Nodes with running VMs will be REBOOTED and those VMs interrupted."
	@echo "!!          Recommended: run on a fresh install BEFORE creating VMs."
	@echo "!!          For production, target one node at a time: --limit <host>"
	@echo ""
	@$(SSH_AGENT_RUN) $(ANS_PLAY) -i $(INV) $(ANS_DIR)/playbooks/pve.yml -e require_fresh_install=false $(ANS_EXTRA)

nixos-sync: init ## Generate the Terraform -> Nix per-VM NixOS bridge (gitignored; see AGENTS.md -> Conventions)
	@python3 $(ANS_DIR)/nix-flake/scripts/gen_vms.py \
		--tg $(TG) --unit-dir $(UNIT_DIR) \
		--out $(ANS_DIR)/nix-flake/generated/vms.json

nixos-images: vault-init install nixos-sync agent-fallback ## Build NixOS images (shared + per-VM) in a disposable builder LXC and place them for Terraform import
	@$(SSH_AGENT_RUN) $(ANS_PLAY) -i $(INV) $(ANS_DIR)/playbooks/nixos_templates.yml $(ANS_EXTRA)

host-init: vault-init ## Scaffold one PVE host: host_vars/<HOST> + the cluster policy + the inventory entry (HOST default pve-node-1, UNIT default pve_cluster_1, HOST_IP default CHANGE_ME_HOST_IP)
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
		python3 $(CURDIR)/scripts/render_clean_template.py $(ANS_DIR)/inventory/host_vars/example/vault.yml.example "$$d/vault.yml"; \
		ansible-vault encrypt "$$d/vault.yml"; \
		echo "encrypted host vault created: $$d/vault.yml"; \
	else \
		echo "host vault exists: $$d/vault.yml"; \
	fi; \
	python3 $(CURDIR)/scripts/ensure_inventory_host.py $(INV) "$$host" --group "$$unit" --ansible-host "$$ip"; \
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

vault-edit: vault-init ## Edit a per-host vault (plaintext auto-encrypted first, keys re-sorted alphabetically; VAULT_FILE=<path>)
	@f="$(VAULT_FILE)"; \
	test -f "$$f" || { echo "No such vault file: $$f" >&2; exit 1; }; \
	if grep -q 'ANSIBLE_VAULT' "$$f"; then :; else \
		echo "Encrypting plaintext $$f before editing..."; \
		ansible-vault encrypt "$$f" >/dev/null; \
	fi; \
	edit_rc=0; ansible-vault edit "$$f" || edit_rc=$$?; \
	if [ $$edit_rc -eq 0 ]; then \
		b=$$(mktemp); a=$$(mktemp); rc=0; \
		ansible-vault view "$$f" > "$$b" || rc=1; \
		if [ $$rc -eq 0 ]; then cp "$$b" "$$a" || rc=1; fi; \
		if [ $$rc -eq 0 ]; then keys=$$(python3 $(CURDIR)/scripts/sort_vault_keys.py "$$a") || rc=1; fi; \
		if [ $$rc -ne 0 ]; then \
			echo "ERROR: could not normalise the key order of $$f; it is unchanged (as edited)" >&2; \
		elif ! cmp -s "$$b" "$$a"; then \
			ansible-vault encrypt --output "$$f" "$$a" >/dev/null || rc=1; \
		fi; \
		rm -f "$$b" "$$a"; \
		if [ $$rc -ne 0 ]; then exit $$rc; fi; \
		echo "Encryption successful! (Total keys: $$keys)"; \
	fi; \
	exit $$edit_rc

vault-view: vault-init ## View a per-host vault (read-only; VAULT_FILE=<path>)
	@test -f $(VAULT_FILE) || { echo "No such vault file: $(VAULT_FILE)" >&2; exit 1; }
	@printf '\n\033[1m== %s ==\033[0m\n' "$(VAULT_FILE)"
	@if grep -q 'ANSIBLE_VAULT' $(VAULT_FILE); then \
		ansible-vault view $(VAULT_FILE) 2>/dev/null \
			|| { printf '%s\n' "$(VAULT_PASSWORD_HINT)" >&2; exit 1; }; \
	else cat $(VAULT_FILE); fi

deploy: host-bootstrap apply ## End-to-end: PVE host bootstrap -> Terraform apply; REFRESH=1 refreshes host keys first
	@if [ -n "$(REFRESH)" ]; then $(MAKE) --no-print-directory hostkey-init; fi
	@echo "deploy done: PVE host + VM fleet provisioned"
