# Shared cluster stack: this directory is run AS the root configuration of every
# Terragrunt unit (one independent PVE unit = one cluster or one node).
#
# Terraform/Terragrunt version + provider requirements. Kept in lockstep with
# every unit via Terragrunt `source` (see terraform/envs/*/terragrunt.hcl).

terraform {
  required_version = ">= 1.9.0" # cross-variable input validation

  required_providers {
    proxmox = {
      source  = "bpg/proxmox"
      version = "~> 0.111"
    }
    # Used by modules/node to hash VM passwords (SHA-512 crypt) so the cloud-init
    # snippets never contain plaintext passwords.
    external = {
      source  = "hashicorp/external"
      version = "~> 2.3"
    }
  }
}
