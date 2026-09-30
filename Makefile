SHELL := /bin/bash
.DEFAULT_GOAL := help

TF       ?= terraform
TF_DIR   := terraform
TFVARS   := -var-file=terraform.tfvars

# Extra Ansible vars appended to every playbook invocation, e.g.
#   make host-bootstrap ANS_EXTRA='-e pbs_datastore_format_force=true'
ANS_EXTRA ?=

# State backend selection: `local` (default) or `s3` (AWS S3 / MinIO / any
# S3-compatible). `make tf-backend` writes terraform/backend.auto.tf accordingly.
TF_BACKEND ?= local
ifeq ($(TF_BACKEND),local)
TF_BACKEND_CONFIG :=
else
TF_BACKEND_CONFIG := -backend-config=$(CURDIR)/$(TF_DIR)/backends/$(TF_BACKEND).tfbackend
endif

# OpenTofu state-encryption passphrase (outside the repo; `make state-key`).
STATE_KEY_FILE ?= $(HOME)/.config/projects/proxmox-iac/state_encryption_passphrase

# OpenTofu client-side state/plan encryption key provider. `pbkdf2` (local
# passphrase) is the DEFAULT; `openbao` (remote self-hosted KMS via the Transit
# engine) is an opt-in alternative (NOT wired by default). Transition templates
# swap between them and plaintext (for Terraform):
#   pbkdf2-migrate / pbkdf2-rollback        plaintext <-> pbkdf2
#   openbao-migrate / openbao-rollback      plaintext <-> openbao
#   pbkdf2-to-openbao / openbao-to-pbkdf2   pbkdf2 <-> openbao (key rollover)
# `make encryption` renders terraform/encryption.auto.tofu from
# encryption.<name>.tofu.tpl.
ENCRYPTION ?= pbkdf2

# Per-tool provider lock (Terraform vs OpenTofu); restored/saved by make.
TF_TOOL       := $(notdir $(TF))
TF_LOCK       := $(TF_DIR)/.terraform.lock.hcl
TF_LOCK_SAVED := $(TF_DIR)/.terraform.lock.hcl.$(if $(filter tofu,$(TF_TOOL)),opentofu,terraform)
ifeq ($(TF_TOOL),tofu)
STATE_KEY_GUARD := test -s "$(STATE_KEY_FILE)" || { echo "ERROR: OpenTofu state encryption passphrase missing: $(STATE_KEY_FILE)"; echo "Run 'make state-key' first (and back it up)."; exit 1; }
else
STATE_KEY_GUARD := true
endif

ANS_DIR  := ansible
ANS_PLAY := ansible-playbook
INV      := $(ANS_DIR)/inventory/hosts.yml
VARS_FILE := $(ANS_DIR)/inventory/group_vars/pve/vars.yml

ANSIBLE_VAULT_PASSWORD := $(HOME)/.config/projects/proxmox-iac/ansible_vault_password
VAULT_FILE ?= $(ANS_DIR)/inventory/group_vars/pve/vault.yml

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
KEYCHAIN_PYZ     ?=
# Start (or reuse) the Keychain agent in the CURRENT shell; --eval prints the
# SSH_AUTH_SOCK / SSH_AGENT_PID exports on stdout (banner goes to stderr).
KEYCHAIN_AGENT   := eval "$$($(KEYCHAIN_BIN) agent start --eval --quiet 2>/dev/null)"

export ANSIBLE_HOST_KEY_CHECKING = False
export ANSIBLE_CONFIG := $(ANS_DIR)/ansible.cfg
export ANSIBLE_VAULT_PASSWORD_FILE := $(ANSIBLE_VAULT_PASSWORD)

.PHONY: help tf-backend encryption tf-lock-restore tf-lock-save state-key tf-init tf-fmt tf-plan tf-apply tf-destroy \
        check-deps check-ansible-collections install-sshpass-local install-passlib-local check-ssh-agent check-keychain \
        keychain-fetch verify-keychain-pin agent-setup \
        ans-deps ans-lint host-bootstrap ans-pve ans-upgrade \
        ans-nixos-templates nixos-images-sync ssh-agent-load ans-vault-init ans-vault-edit ans-vault-view \
        deploy-all clean

##@ General

help: ## Show grouped targets and overridable variables
	@printf '\nUsage: make <target> [VAR=value ...]\n'
	@awk 'BEGIN {FS = ":.*?## "} \
		/^##@/ { printf "\n\033[1m%s\033[0m\n", substr($$0, 5); next } \
		/^[a-zA-Z0-9_-]+:.*?## / { printf "  \033[36m%-25s\033[0m %s\n", $$1, $$2 }' \
		$(MAKEFILE_LIST)
	@printf '\n\033[1mVariables (override on the command line)\033[0m\n'
	@printf '  \033[36m%-25s\033[0m %s\n' \
		'TF'             'terraform | tofu (default: terraform)' \
		'TF_BACKEND'     'local | s3 (default: local); see make tf-backend' \
		'ENCRYPTION'     'pbkdf2 | openbao | *-migrate/-rollback (default: pbkdf2)' \
		'STATE_KEY_FILE' 'OpenTofu state passphrase file (default: ~/.config/projects/proxmox-iac/state_encryption_passphrase)' \
		'ANS_EXTRA'      "extra Ansible -e vars, e.g. ANS_EXTRA='-e key=value'" \
		'VAULT_FILE'     'vault for ans-vault-edit/view (default: group_vars/pve/vault.yml)' \
		'KEYCHAIN_PYZ'   'path to a local Keychain asset (offline install)'
	@printf '\n'

##@ Terraform

tf-backend: ## Generate terraform/backend.auto.tf for TF_BACKEND (local|s3)
	@if [ "$(TF_BACKEND)" = "local" ]; then \
		rm -f $(TF_DIR)/backend.auto.tf; \
		echo "state backend: local"; \
	else \
		test -f $(TF_DIR)/backends/$(TF_BACKEND).tfbackend || { \
			echo "ERROR: $(TF_DIR)/backends/$(TF_BACKEND).tfbackend not found — copy the .example and fill it in."; exit 1; }; \
		printf '# Generated by `make tf-backend` (TF_BACKEND=%s) — DO NOT EDIT.\nterraform {\n  backend "%s" {}\n}\n' \
			"$(TF_BACKEND)" "$(TF_BACKEND)" > $(TF_DIR)/backend.auto.tf; \
		echo "state backend: $(TF_BACKEND) (terraform/backend.auto.tf)"; \
	fi

encryption: ## Generate terraform/encryption.auto.tofu from ENCRYPTION=<key provider / transition>
	@test -f $(TF_DIR)/encryption.$(ENCRYPTION).tofu.tpl || { \
		echo "ERROR: $(TF_DIR)/encryption.$(ENCRYPTION).tofu.tpl not found (implemented: pbkdf2, pbkdf2-migrate, pbkdf2-rollback, pbkdf2-to-openbao, openbao, openbao-migrate, openbao-rollback, openbao-to-pbkdf2)."; exit 1; }; \
	cp $(TF_DIR)/encryption.$(ENCRYPTION).tofu.tpl $(TF_DIR)/encryption.auto.tofu; \
	echo "encryption: $(ENCRYPTION) (terraform/encryption.auto.tofu)"

tf-lock-restore: ## Restore the per-tool provider lock (.terraform.lock.hcl.terraform|opentofu)
	@if [ -f "$(TF_LOCK_SAVED)" ]; then cp "$(TF_LOCK_SAVED)" "$(TF_LOCK)"; echo "lock: restored $(TF_LOCK_SAVED)"; else echo "lock: no saved lock for '$(TF_TOOL)' (init will create one)"; fi

tf-lock-save: ## Save the active provider lock for the current tool
	@if [ -f "$(TF_LOCK)" ]; then cp "$(TF_LOCK)" "$(TF_LOCK_SAVED)"; echo "lock: saved $(TF_LOCK) -> $(TF_LOCK_SAVED)"; else echo "lock: nothing to save"; fi

state-key: ## Generate the OpenTofu state encryption passphrase (outside the repo; never overwrites)
	@mkdir -p $(dir $(STATE_KEY_FILE))
	@if [ ! -s "$(STATE_KEY_FILE)" ]; then \
		openssl rand -base64 48 > "$(STATE_KEY_FILE)"; \
		chmod 600 "$(STATE_KEY_FILE)"; \
		echo "state encryption passphrase generated: $(STATE_KEY_FILE) (BACK IT UP)"; \
	else \
		echo "state encryption passphrase exists: $(STATE_KEY_FILE)"; \
	fi

tf-init: tf-backend tf-lock-restore encryption ## Init environment; ENCRYPTION=<see `make help encryption`>, TF=terraform|tofu, TF_BACKEND=local|s3
	@$(STATE_KEY_GUARD)
	$(TF) -chdir=$(TF_DIR) init $(TF_BACKEND_CONFIG)

tf-fmt: ## Format all Terraform code
	$(TF) fmt -recursive

tf-plan: tf-init ## Plan changes (does not touch anything)
	$(TF) -chdir=$(TF_DIR) plan $(TFVARS)

tf-apply: ssh-agent-load check-ssh-agent tf-init ## Apply; creates VMs + backup jobs + RBAC (no inventory render)
	@$(KEYCHAIN_AGENT); \
	$(TF) -chdir=$(TF_DIR) apply $(TFVARS) -auto-approve

tf-destroy: ssh-agent-load check-ssh-agent tf-init ## Destroy all resources of the environment
	@$(KEYCHAIN_AGENT); \
	$(TF) -chdir=$(TF_DIR) destroy $(TFVARS)

##@ Automation paths
# End-to-end flows (details in docs/runbooks.md -> Automation Paths):
#   A. host-bootstrap  provision the PVE host (auto-connects root/ansible)
#   B. vm-fleet    create VMs + backup jobs (Terraform)
#   C. Operational ans-upgrade / ans-pve / ans-nixos-templates

host-bootstrap: check-deps check-ansible-collections check-keychain ## Path A: PVE host bootstrap (base, upgrade, NUT, PBS-local)
	@echo ""
	@echo "!! Connection user is SELECTED PER HOST (localhost probe), trying:"
	@echo "!!   root password -> root agent key -> ansible password -> ansible agent key"
	@echo "!! Root PASSWORD (fresh host, filled once): vault_host_root_password in"
	@echo "!!   group_vars/pve/vault.yml (make ans-vault-edit)."
	@echo "!! KEY auth uses the Keychain ssh-agent: run 'make ssh-agent-load' to load keys."
	@echo ""
	@$(KEYCHAIN_AGENT); \
	$(ANS_PLAY) -i $(INV) $(ANS_DIR)/playbooks/pve.yml $(ANS_EXTRA)

vm-fleet: tf-apply ## Path B: create VMs (Terraform; cloud-init injects users/groups/keys/hardening)
	@echo "vm-fleet done: VMs created; backup jobs + RBAC managed by Terraform"

##@ Keychain (SSH agent)

keychain-fetch: ## (internal) download the pinned Keychain asset into the cache
	@set -e; \
	mkdir -p "$(KEYCHAIN_CACHE)"; \
	if [ -n "$(KEYCHAIN_PYZ)" ] || [ -f "$(KEYCHAIN_ASSET)" ]; then exit 0; fi; \
	echo "downloading keychain $(KEYCHAIN_VERSION)..."; \
	curl -fsSL -o "$(KEYCHAIN_ASSET).tmp" "$(KEYCHAIN_URL)"; \
	mv "$(KEYCHAIN_ASSET).tmp" "$(KEYCHAIN_ASSET)"

verify-keychain-pin: keychain-fetch ## Verify the pinned Keychain asset SHA256 (no install)
	@set -e; \
	src="$(if $(KEYCHAIN_PYZ),$(KEYCHAIN_PYZ),$(KEYCHAIN_ASSET))"; \
	printf '%s  %s\n' "$(KEYCHAIN_SHA256)" "$$src" | sha256sum -c -; \
	echo "keychain pin OK: v$(KEYCHAIN_VERSION)"

check-keychain: keychain-fetch ## Ensure Keychain 3 (pinned) is installed (auto-download + SHA256)
	@set -e; \
	if [ -f "$(KEYCHAIN_BIN)" ] \
	   && printf '%s  %s\n' "$(KEYCHAIN_SHA256)" "$(KEYCHAIN_BIN)" | sha256sum -c - >/dev/null 2>&1; then \
		echo "keychain: v$(KEYCHAIN_VERSION) ($(KEYCHAIN_BIN))"; exit 0; \
	fi; \
	src="$(if $(KEYCHAIN_PYZ),$(KEYCHAIN_PYZ),$(KEYCHAIN_ASSET))"; \
	printf '%s  %s\n' "$(KEYCHAIN_SHA256)" "$$src" | sha256sum -c -; \
	mkdir -p "$$(dirname "$(KEYCHAIN_BIN)")"; \
	install -m 0755 "$$src" "$(KEYCHAIN_BIN)"; \
	echo "keychain installed: $(KEYCHAIN_BIN) (v$(KEYCHAIN_VERSION))"

agent-setup: check-keychain ## Append Keychain agent startup to ~/.bashrc (idempotent)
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

##@ Ansible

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

check-deps: ## Ensure control-node prerequisites (python3 + sshpass + passlib; rootless fallback when no sudo)
	@command -v python3 >/dev/null 2>&1 || { \
		echo "ERROR: python3 not found on the control node."; \
		echo "  Required (standard library only) by:"; \
		echo "    terraform/modules/node/scripts/hash_password.py  (plan-time password hashing)"; \
		echo "    ansible/roles/pve/files/mapping_bridge.py        (passthrough mapping bridge)"; \
		exit 1; }
	@python3 -c 'import sys; raise SystemExit(0 if sys.version_info >= (3, 8) else 1)' \
		|| { echo "ERROR: python3 >= 3.8 required; found $$(python3 --version 2>&1)."; exit 1; }
	@if command -v sshpass >/dev/null 2>&1; then \
		echo "sshpass: $$(command -v sshpass)"; \
	elif [ -x "$(SSHPASS_BIN)" ]; then \
		echo "sshpass: $(SSHPASS_BIN)"; \
	elif sudo -n true >/dev/null 2>&1; then \
		echo "sshpass not found — installing via sudo apt-get..."; \
		sudo -n apt-get install -y sshpass; \
	else \
		echo "sshpass not found and no passwordless sudo — installing rootless to ~/.local..."; \
		$(MAKE) install-sshpass-local; \
	fi
	@py="$(ANSIBLE_PYTHON)"; [ -n "$$py" ] || py=$$(command -v python3); \
	if "$$py" -c 'import passlib' >/dev/null 2>&1; then \
		echo "passlib: present ($$py)"; \
	elif "$$py" -m pip install --quiet passlib >/dev/null 2>&1; then \
		echo "passlib: installed with pip ($$py)"; \
	else \
		echo "passlib: pip unavailable for $$py — using rootless deb fallback..."; \
		$(MAKE) install-passlib-local PY="$$py"; \
	fi

install-sshpass-local: ## (internal) install sshpass into ~/.local without root
	@set -e; \
	tmp=$$(mktemp -d); \
	trap 'rm -rf "$$tmp"' EXIT; \
	cd "$$tmp"; \
	apt-get download sshpass >/dev/null 2>&1; \
	dpkg-deb -x sshpass_*.deb root; \
	mkdir -p "$(dir $(SSHPASS_BIN))"; \
	install -m 0755 root/usr/bin/sshpass "$(SSHPASS_BIN)"; \
	echo "sshpass installed: $(SSHPASS_BIN)"

install-passlib-local: ## (internal) install python3-passlib without root (into PY, else python3)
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

# Install collections only when missing, so fully automated paths
# (host-bootstrap / ans-*) do not require a separate `make ans-deps`.
check-ansible-collections: ## Ensure required Ansible collections are installed (only if missing)
	@cols="$$(ansible-galaxy collection list 2>/dev/null)"; \
	if printf '%s\n' "$$cols" | grep -qE '^community\.general[[:space:]]' \
	   && printf '%s\n' "$$cols" | grep -qE '^ansible\.posix[[:space:]]'; then \
		echo "ansible collections: present"; \
	else \
		echo "ansible collections: missing — installing"; \
		ansible-galaxy collection install -r $(ANS_DIR)/requirements.yml -p $(ANS_DIR)/collections; \
	fi

check-ssh-agent: check-keychain ## Ensure the Keychain ssh-agent is running with identities loaded
	@$(KEYCHAIN_AGENT); \
	if ssh-add -l >/dev/null 2>&1; then \
		echo "ssh-agent: Keychain agent running with identities loaded"; \
	else \
		echo "ERROR: the Keychain ssh-agent has no identities loaded."; \
		echo "Load the PVE users' keys (from the vault private-key paths):"; \
		echo "  make ssh-agent-load"; \
		exit 1; \
	fi

ssh-agent-load: check-keychain ## Load the PVE OS-user private keys into the Keychain ssh-agent
	@$(KEYCHAIN_AGENT); \
	$(ANS_PLAY) -i $(INV) $(ANS_DIR)/playbooks/ssh-agent-load.yml

ans-deps: check-deps check-ansible-collections ## Install control-node prerequisites + collections (only if missing)

ans-lint: ans-deps ## Syntax check + ansible-lint
	@for p in $(ANS_DIR)/playbooks/*.yml; do \
		$(ANS_PLAY) --syntax-check -i $(INV) "$$p" || exit 1; \
	done
	@if command -v ansible-lint >/dev/null 2>&1; then \
		ansible-lint -c $(ANS_DIR)/.ansible-lint $(ANS_DIR); \
	else \
		echo "WARN: ansible-lint not installed, skipped"; \
	fi

ans-pve: check-deps check-ansible-collections check-keychain ## PVE host (users, base, upgrade, NUT, PBS-local + storage)
	@$(KEYCHAIN_AGENT); \
	$(ANS_PLAY) -i $(INV) $(ANS_DIR)/playbooks/pve.yml $(ANS_EXTRA)

ans-upgrade: check-deps check-ansible-collections check-keychain ## PVE online dist-upgrade (forced; reboots interrupt running VMs)
	@echo ""
	@echo "!! WARNING: 'make ans-upgrade' FORCES dist-upgrade on the target nodes."
	@echo "!!          Nodes with running VMs will be REBOOTED and those VMs interrupted."
	@echo "!!          Recommended: run on a fresh install BEFORE creating VMs."
	@echo "!!          For production, target one node at a time: --limit <host>"
	@echo ""
	@$(KEYCHAIN_AGENT); \
	$(ANS_PLAY) -i $(INV) $(ANS_DIR)/playbooks/pve.yml -e require_fresh_install=false $(ANS_EXTRA)

nixos-images-sync: tf-init ## Generate the Terraform -> Nix per-VM NixOS bridge (gitignored; see AGENTS.md "generated bridge")
	@python3 $(ANS_DIR)/nix-flake/scripts/gen_vms.py \
		--tf $(TF) --tf-dir $(TF_DIR) --var-file terraform.tfvars \
		--out $(ANS_DIR)/nix-flake/generated/vms.json

ans-nixos-templates: check-ansible-collections check-keychain nixos-images-sync ## Build NixOS images (shared + per-VM) in a disposable builder LXC and place them for Terraform import
	@$(KEYCHAIN_AGENT); \
	$(ANS_PLAY) -i $(INV) $(ANS_DIR)/playbooks/nixos-templates.yml $(ANS_EXTRA)

##@ Vault

ans-vault-init: ## One-time: generate vault password (idempotent)
	@mkdir -p $(dir $(ANSIBLE_VAULT_PASSWORD))
	@if [ ! -s $(ANSIBLE_VAULT_PASSWORD) ]; then \
		openssl rand -base64 32 > $(ANSIBLE_VAULT_PASSWORD); \
		chmod 600 $(ANSIBLE_VAULT_PASSWORD); \
		echo "vault password generated: $(ANSIBLE_VAULT_PASSWORD) (BACK IT UP in a password manager)"; \
	else \
		echo "vault password exists: $(ANSIBLE_VAULT_PASSWORD)"; \
	fi
	@test "$$(wc -c < $(ANSIBLE_VAULT_PASSWORD))" -ge 44 || { echo "ERROR: vault password too weak"; exit 1; }

ans-vault-edit: ## Edit a vault file (vi); pass FILE=<path> (default pve vault)
	@ansible-vault edit $(VAULT_FILE)

ans-vault-view: ## View a vault file (read-only); pass FILE=<path>
	@ansible-vault view $(VAULT_FILE)

##@ Pipeline & maintenance

deploy-all: host-bootstrap vm-fleet ## PVE host bootstrap -> Terraform VM lifecycle
	@echo "deploy-all done: PVE host + VM fleet provisioned"

clean: ## Remove caches and collections
	rm -rf $(ANS_DIR)/.cache $(ANS_DIR)/collections
	rm -rf $(TF_DIR)/.terraform
	rm -f $(TF_DIR)/backend.auto.tf $(TF_DIR)/encryption.auto.tofu