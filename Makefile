SHELL := /bin/bash
.DEFAULT_GOAL := help

ENV      ?= homelab
TF       ?= tofu
TF_DIR   := tofu/environments/$(ENV)
TFVARS   := -var-file=terraform.tfvars

ANS_DIR  := ansible
ANS_PLAY := ansible-playbook
INV      := $(ANS_DIR)/inventory/hosts.ini

export ANSIBLE_HOST_KEY_CHECKING = False
export ANSIBLE_CONFIG := $(ANS_DIR)/ansible.cfg

.PHONY: help tf-init tf-fmt tf-plan tf-apply tf-destroy \
        ans-deps ans-lint ans-bootstrap ans-network ans-baseline ans-site \
        deploy-all clean

help: ## Show available targets
	@grep -E '^[a-zA-Z_-]+:.*?## ' $(MAKEFILE_LIST) \
		| awk 'BEGIN {FS = ":.*?## "}; {printf "  \033[36m%-14s\033[0m %s\n", $$1, $$2}'

# ---------------------------------------------------------------- Tofu ----

tf-init: ## Init environment (tofu/environments/$(ENV))
	$(TF) -chdir=$(TF_DIR) init

tf-fmt: ## Format all Tofu code
	$(TF) fmt -recursive

tf-plan: tf-init ## Plan changes (does not touch anything)
	$(TF) -chdir=$(TF_DIR) plan $(TFVARS)

tf-apply: tf-init ## Apply; renders ansible/inventory/hosts.ini
	$(TF) -chdir=$(TF_DIR) apply $(TFVARS) -auto-approve

tf-destroy: tf-init ## Destroy all resources of the environment
	$(TF) -chdir=$(TF_DIR) destroy $(TFVARS)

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

ans-bootstrap: ## 00: PVE host bootstrap (repos, nag removal, monitoring)
	$(ANS_PLAY) -i $(INV) $(ANS_DIR)/playbooks/00-pve-bootstrap.yml

ans-network: ## 01: OpenWrt UCI config (interfaces + firewall)
	$(ANS_PLAY) -i $(INV) $(ANS_DIR)/playbooks/01-network-openwrt.yml

ans-baseline: ## 02: VM baseline (qemu-guest-agent, node-exporter, ...)
	$(ANS_PLAY) -i $(INV) $(ANS_DIR)/playbooks/02-vm-baseline.yml

ans-site: ## Run all phases via site.yml
	$(ANS_PLAY) -i $(INV) $(ANS_DIR)/site.yml

# ------------------------------------------------------------ Pipeline ----

deploy-all: tf-apply ans-bootstrap ans-baseline ## Day0->Day2: Tofu create -> inventory -> Ansible converge
	@echo "deploy-all done: $(ENV) provisioned and converged"

clean: ## Remove generated inventory, caches, collections
	rm -f $(INV)
	rm -rf $(ANS_DIR)/.cache $(ANS_DIR)/collections
	rm -rf $(TF_DIR)/.terraform
