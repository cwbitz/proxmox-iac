terraform {
  required_version = ">= 1.8.0"

  required_providers {
    proxmox = {
      source  = "bpg/proxmox"
      version = "~> 0.111"
    }
  }

  # Optional: remote state backends (pg / S3) for shared control planes.
  # Default is the local state file (gitignored) — fine for a single operator.
}

provider "proxmox" {
  # Empty strings -> null: the provider falls back to its own env vars
  # (PROXMOX_VE_ENDPOINT / PROXMOX_VE_API_TOKEN).
  endpoint  = var.proxmox_endpoint == "" ? null : var.proxmox_endpoint
  insecure  = var.proxmox_insecure
  api_token = var.proxmox_api_token == "" ? null : var.proxmox_api_token

  ssh {
    agent    = true
    username = var.proxmox_ssh_username # 'terraform' user (key-only, NOPASSWD sudo); never root
  }
}
