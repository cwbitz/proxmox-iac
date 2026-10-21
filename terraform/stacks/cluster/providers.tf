# The proxmox provider for ONE independent PVE unit (a cluster, or a single
# node). Each Terragrunt unit resolves its own `var.endpoint`; the provider is
# the unit's root provider (Terragrunt runs this stack directory as the root
# configuration), so it is NOT a child-module provider.
#
# Node SSH addresses are resolved from the PVE API by default; the optional
# `ssh { node { } }` block is only needed behind NAT / non-standard ports.

provider "proxmox" {
  endpoint  = var.endpoint != "" ? var.endpoint : null
  insecure  = var.tls_insecure
  api_token = var.api_token == "" ? null : var.api_token

  ssh {
    agent    = true
    username = "iac" # fixed (not configurable): key-only 'iac' automation account, NOPASSWD sudo; never root
  }
}
