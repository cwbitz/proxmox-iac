SHELL := /bin/bash
.DEFAULT_GOAL := help

TF       ?= terraform
TF_DIR   := terraform
TFVARS   := -var-file=terraform.tfvars

ANS_DIR  := ansible
ANS_PLAY := ansible-playbook
INV      := $(ANS_DIR)/inventory/hosts.yml

VAULT_PASS := $(HOME)/.config/projects/proxmox-iac/vault_pass
VAULT_FILE ?= $(ANS_DIR)/inventory/group_vars/pve/vault.yml

export ANSIBLE_HOST_KEY_CHECKING = False
export ANSIBLE_CONFIG := $(ANS_DIR)/ansible.cfg
export ANSIBLE_VAULT_PASSWORD_FILE := $(VAULT_PASS)

.PHONY: help tf-init tf-fmt tf-plan tf-apply tf-destroy \
        ans-deps ans-lint pve-day0 ans-pve ans-upgrade ans-templates ans-nixos-templates \
        ans-vault-init ans-vault-edit ans-vault-view \
        deploy-all clean

help: ## Show available targets
	@grep -E '^[a-zA-Z_-]+:.*?## ' $(MAKEFILE_LIST) \
		| awk 'BEGIN {FS = ":.*?## "}; {printf "  \033[36m%-14s\033[0m %s\n", $$1, $$2}'

# ------------------------------------------------------------- Terraform ----

tf-init: ## Init environment (terraform/)
	$(TF) -chdir=$(TF_DIR) init

tf-fmt: ## Format all Terraform code
	$(TF) fmt -recursive

tf-plan: tf-init ## Plan changes (does not touch anything)
	$(TF) -chdir=$(TF_DIR) plan $(TFVARS)

tf-apply: tf-init ## Apply; creates VMs + backup jobs + RBAC (no inventory render)
	$(TF) -chdir=$(TF_DIR) apply $(TFVARS) -auto-approve

tf-destroy: tf-init ## Destroy all resources of the environment
	$(TF) -chdir=$(TF_DIR) destroy $(TFVARS)

# ------------------------------------------------------------ Automation paths ----
# End-to-end flows (details in docs/runbooks.md -> Automation Paths):
#   A. pve-day0    provision the PVE host (auto-connects root/ansible)
#   B. vm-fleet    create VMs + backup jobs + RBAC (Terraform)
#   C. Operational ans-upgrade / ans-templates / ans-pve

pve-day0: ## Path A: PVE host day-0 (base, upgrade, NUT, PBS-local, templates)
	@echo ""
	@echo "!! Connection user is AUTO-SELECTED (localhost probe):"
	@echo "!!   - 'ansible' user reachable (password/key)  -> connect as ansible (re-run)"
	@echo "!!   - otherwise (fresh host)                   -> connect as root"
	@echo "!! Root credentials (filled once): pve_root_password in"
	@echo "!!   group_vars/pve/vault.yml (make ans-vault-edit); optional"
	@echo "!!   pve_root_ssh_key_file in group_vars/pve/vars.yml."
	@echo ""
	$(ANS_PLAY) -i $(INV) $(ANS_DIR)/playbooks/pve.yml

vm-fleet: tf-apply ## Path B: create VMs (Terraform; cloud-init injects users/groups/keys/hardening)
	@echo "vm-fleet done: VMs created; backup jobs + RBAC managed by Terraform"

# -------------------------------------------------------------- Ansible ----

ans-deps: ## Install control-node prerequisites + collections
	@command -v sshpass >/dev/null 2>&1 || sudo apt-get install -y sshpass
	ansible-galaxy collection install -r $(ANS_DIR)/requirements.yml -p $(ANS_DIR)/collections

ans-lint: ans-deps ## Syntax check + ansible-lint
	@for p in $(ANS_DIR)/playbooks/*.yml; do \
		$(ANS_PLAY) --syntax-check -i $(INV) "$$p" || exit 1; \
	done
	@if command -v ansible-lint >/dev/null 2>&1; then \
		ansible-lint -c $(ANS_DIR)/.ansible-lint $(ANS_DIR); \
	else \
		echo "WARN: ansible-lint not installed, skipped"; \
	fi

ans-pve: ## PVE host (users, base, upgrade, NUT, PBS-local + storage)
	$(ANS_PLAY) -i $(INV) $(ANS_DIR)/playbooks/pve.yml

ans-upgrade: ## PVE online dist-upgrade (forced; reboots interrupt running VMs)
	@echo ""
	@echo "!! WARNING: 'make ans-upgrade' FORCES dist-upgrade on the target nodes."
	@echo "!!          Nodes with running VMs will be REBOOTED and those VMs interrupted."
	@echo "!!          Recommended: run on a fresh install BEFORE creating VMs."
	@echo "!!          For production, target one node at a time: --limit <host>"
	@echo ""
	$(ANS_PLAY) -i $(INV) $(ANS_DIR)/playbooks/pve.yml -e pve_upgrade_require_fresh_install=false

ans-templates: ## Build cloud-init VM templates (pve role templates slice)
	$(ANS_PLAY) -i $(INV) $(ANS_DIR)/playbooks/pve.yml --tags templates

ans-nixos-templates: ## Build NixOS cloud-init templates (control-node Nix builder)
	$(ANS_PLAY) -i $(INV) $(ANS_DIR)/playbooks/nixos-templates.yml

# ------------------------------------------------------------- Vault ----

ans-vault-init: ## One-time: generate vault password (idempotent)
	@mkdir -p $(dir $(VAULT_PASS))
	@if [ ! -s $(VAULT_PASS) ]; then \
		openssl rand -base64 32 > $(VAULT_PASS); \
		chmod 600 $(VAULT_PASS); \
		echo "vault password generated: $(VAULT_PASS) (BACK IT UP in a password manager)"; \
	else \
		echo "vault password exists: $(VAULT_PASS)"; \
	fi
	@test "$$(wc -c < $(VAULT_PASS))" -ge 44 || { echo "ERROR: vault password too weak"; exit 1; }

ans-vault-edit: ## Edit a vault file (vi); pass FILE=<path> (default pve vault)
	@ansible-vault edit $(VAULT_FILE)

ans-vault-view: ## View a vault file (read-only); pass FILE=<path>
	@ansible-vault view $(VAULT_FILE)

# ------------------------------------------------------------ Pipeline ----

deploy-all: pve-day0 vm-fleet ## Day0->Day2: PVE host day-0 -> Terraform VM lifecycle
	@echo "deploy-all done: PVE host + VM fleet provisioned"

clean: ## Remove caches and collections
	rm -rf $(ANS_DIR)/.cache $(ANS_DIR)/collections
	rm -rf $(TF_DIR)/.terraform