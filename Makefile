SHELL := /bin/bash
.DEFAULT_GOAL := help

ENV      ?= homelab
TF       ?= terraform
TF_DIR   := terraform/environments/$(ENV)
TFVARS   := -var-file=terraform.tfvars

ANS_DIR  := ansible
ANS_PLAY := ansible-playbook
INV      := $(ANS_DIR)/inventory/hosts.ini

# OpenWrt ansible-vault: password file lives OUTSIDE the repo
VAULT_PASS := $(HOME)/.config/projects/homelab-iac/vault_pass
VAULT_FILE := $(ANS_DIR)/inventory/group_vars/openwrt/vault.yml

export ANSIBLE_HOST_KEY_CHECKING = False
export ANSIBLE_CONFIG := $(ANS_DIR)/ansible.cfg
export ANSIBLE_VAULT_PASSWORD_FILE := $(VAULT_PASS)

.PHONY: help tf-init tf-fmt tf-plan tf-apply tf-destroy \
        ans-deps ans-lint pve-day0 vm-fleet ans-pve ans-upgrade ans-pbs \
        ans-openwrt ans-vm ans-backup-prune ans-site \
        ans-vault-init ans-vault-create ans-vault-edit ans-vault-view \
        deploy-all clean

help: ## Show available targets
	@grep -E '^[a-zA-Z_-]+:.*?## ' $(MAKEFILE_LIST) \
		| awk 'BEGIN {FS = ":.*?## "}; {printf "  \033[36m%-14s\033[0m %s\n", $$1, $$2}'

# ------------------------------------------------------------- Terraform ----

tf-init: ## Init environment (terraform/environments/$(ENV))
	$(TF) -chdir=$(TF_DIR) init

tf-fmt: ## Format all Terraform code
	$(TF) fmt -recursive

tf-plan: tf-init ## Plan changes (does not touch anything)
	$(TF) -chdir=$(TF_DIR) plan $(TFVARS)

tf-apply: tf-init ## Apply; renders ansible/inventory/hosts.ini
	$(TF) -chdir=$(TF_DIR) apply $(TFVARS) -auto-approve

tf-destroy: tf-init ## Destroy all resources of the environment
	$(TF) -chdir=$(TF_DIR) destroy $(TFVARS)

# ------------------------------------------------------------ Automation paths ----
# Named end-to-end paths (see docs/runbooks.md -> Automation Paths):
#   A. PVE host day-0   : pve-day0
#   B. VM lifecycle     : vm-fleet (create + init + per-VM backup) + ans-backup-prune
#   C. Operational      : ans-upgrade / ans-pbs / ans-openwrt
#   D. Full converge    : deploy-all (PVE must already be day-0'd)

pve-day0: ## Path A: PVE host day-0 (baseline, upgrade, NUT, PBS-local + storage)
	@echo ""
	@echo "!! First run connects as root: ansible_user=root with EITHER"
	@echo "!!   -e ansible_password='<root-password>'   or"
	@echo "!!   -e ansible_ssh_private_key_file=~/.ssh/id_ed25519"
	@echo "!! Subsequent runs use the 'ansible' user (created here)."
	@echo ""
	$(ANS_PLAY) -i $(INV) $(ANS_DIR)/playbooks/pve.yml

vm-fleet: tf-apply ans-vm ## Path B: create VMs (Terraform) -> init each VM + per-VM backup job (Ansible)
	@echo "vm-fleet done; optionally reconcile backup jobs: make ans-backup-prune"

ans-backup-prune: ## Reconcile PVE backup jobs against the VM fleet (remove orphans)
	$(ANS_PLAY) -i $(INV) $(ANS_DIR)/playbooks/pve.yml --tags backup

# -------------------------------------------------------------- Ansible ----

ans-deps: ## Install collections from ansible/requirements.yml
	ansible-galaxy collection install -r $(ANS_DIR)/requirements.yml -p $(ANS_DIR)/collections

ans-lint: ans-deps ## Syntax check + ansible-lint
	@test -s $(INV) || printf '[pve]\n[vm_baseline]\n[openwrt]\n' > $(INV)
	@for p in $(ANS_DIR)/site.yml $(ANS_DIR)/playbooks/*.yml; do \
		$(ANS_PLAY) --syntax-check -i $(INV) "$$p" || exit 1; \
	done
	@if command -v ansible-lint >/dev/null 2>&1; then \
		ansible-lint -c $(ANS_DIR)/.ansible-lint $(ANS_DIR); \
	else \
		echo "WARN: ansible-lint not installed, skipped"; \
	fi

ans-pve: ## PVE host (users, baseline, upgrade, NUT, PBS-local + storage)
	$(ANS_PLAY) -i $(INV) $(ANS_DIR)/playbooks/pve.yml

ans-upgrade: ## PVE online dist-upgrade (forced; reboots interrupt running VMs)
	@echo ""
	@echo "!! WARNING: 'make ans-upgrade' FORCES dist-upgrade on the target nodes."
	@echo "!!          Nodes with running VMs will be REBOOTED and those VMs interrupted."
	@echo "!!          Recommended: run on a fresh install BEFORE creating VMs."
	@echo "!!          For production, target one node at a time: --limit <host>"
	@echo ""
	$(ANS_PLAY) -i $(INV) $(ANS_DIR)/playbooks/pve.yml -e pve_upgrade_require_fresh_install=false

ans-pbs: ## Proxmox Backup Server (bare metal PBS ISO machine, hosts: [pbs])
	$(ANS_PLAY) -i $(INV) $(ANS_DIR)/playbooks/pbs.yml

ans-openwrt: ## OpenWrt router (interfaces + firewall)
	$(ANS_PLAY) -i $(INV) $(ANS_DIR)/playbooks/openwrt.yml

ans-vm: ## Linux VM baseline (hosts: [vm_baseline], all VM role groups)
	$(ANS_PLAY) -i $(INV) $(ANS_DIR)/playbooks/vm.yml

ans-site: ## Converge all managed devices via site.yml
	$(ANS_PLAY) -i $(INV) $(ANS_DIR)/site.yml

# ------------------------------------------------------------- Vault ----

ans-vault-init: ## One-time: generate vault password (idempotent) + encrypted OpenWrt vault
	@mkdir -p $(dir $(VAULT_PASS))
	@if [ ! -s $(VAULT_PASS) ]; then \
		openssl rand -base64 32 > $(VAULT_PASS); \
		chmod 600 $(VAULT_PASS); \
		echo "vault password generated: $(VAULT_PASS) (BACK IT UP in a password manager)"; \
	else \
		echo "vault password exists: $(VAULT_PASS)"; \
	fi
	@test "$$(wc -c < $(VAULT_PASS))" -ge 44 || { echo "ERROR: vault password too weak"; exit 1; }
	@if [ ! -s $(VAULT_FILE) ]; then \
		printf 'vault_openwrt_pppoe_username: ""\nvault_openwrt_pppoe_password: ""\n' > .vault_plain.yml; \
		ansible-vault encrypt --output=$(VAULT_FILE) .vault_plain.yml; \
		rm -f .vault_plain.yml; \
		echo "encrypted vault created: $(VAULT_FILE) (fill via 'make ans-vault-edit')"; \
	else \
		echo "vault file exists: $(VAULT_FILE)"; \
	fi

ans-vault-create: ## Create encrypted OpenWrt vault interactively (skip if exists)
	@test -s $(VAULT_FILE) || ansible-vault create $(VAULT_FILE)

ans-vault-edit: ## Edit encrypted OpenWrt vault (vi)
	ansible-vault edit $(VAULT_FILE)

ans-vault-view: ## View decrypted OpenWrt vault (read-only)
	ansible-vault view $(VAULT_FILE)

# ------------------------------------------------------------ Pipeline ----

deploy-all: tf-apply ans-site ## Day0->Day2: Terraform create -> inventory -> Ansible converge
	@echo "deploy-all done: $(ENV) provisioned and converged"

clean: ## Remove generated inventory, caches, collections
	rm -f $(INV)
	rm -rf $(ANS_DIR)/.cache $(ANS_DIR)/collections
	rm -rf $(TF_DIR)/.terraform
