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

  # Optional: remote state backends (pg / S3) for shared control planes.
  # Default is the local state file (gitignored) — fine for a single operator.
}

# Default provider: used in CLUSTER mode, where every node shares the single
# `cluster_endpoint`. In standalone mode the pve role generates one aliased
# provider per node in terraform/nodes.auto.tf (gitignored), each bound to that
# node's `node_endpoint`. Keep this block in sync with the generated aliases
# (same insecure/token/ssh settings).
provider "proxmox" {
  endpoint  = var.cluster_endpoint != "" ? var.cluster_endpoint : null
  insecure  = var.tls_insecure
  api_token = var.api_token == "" ? null : var.api_token

  ssh {
    agent    = true
    username = var.ssh_user # 'terraform' user (key-only, NOPASSWD sudo); never root
  }
}
