terraform {
  # required_version is evaluated against the RUNNING binary (terraform OR
  # tofu), so this one constraint covers both tools. OpenTofu has its own
  # `tofu {}` block, but adding one would break Terraform compatibility.
  required_version = ">= 1.8.0"

  required_providers {
    proxmox = {
      source  = "bpg/proxmox"
      version = "~> 0.111"
    }
    local = {
      source  = "hashicorp/local"
      version = "~> 2.4"
    }
  }

  # --- Remote state (recommended for team/shared control plane) ---
  # Option A: PostgreSQL (also used by PVE itself)
  # backend "pg" {
  #   conn_str = "postgres://terraform:PASSWORD@pve-db.lan:5432/terraform_state?sslmode=require"
  # }
  #
  # Option B: S3-compatible (MinIO / any NAS gateway)
  # backend "s3" {
  #   endpoints = { s3 = "https://minio.lan:9000" }
  #   bucket                      = "terraform-state"
  #   key                         = "homelab/prod.tfstate"
  #   region                      = "main"
  #   access_key                  = "TF_S3_ACCESS_KEY"
  #   secret_key                  = "TF_S3_SECRET_KEY"
  #   skip_credentials_validation = true
  #   skip_requesting_account_id  = true
  #   skip_metadata_api_check     = true
  #   skip_region_validation      = true
  #   use_path_style              = true
  # }
  # Default: local state file (gitignored) — fine for single-operator homelab.
}

provider "proxmox" {
  # Empty strings -> null: leave the attribute unset so the provider falls
  # back to its own env vars (PROXMOX_VE_ENDPOINT / PROXMOX_VE_API_TOKEN).
  endpoint  = var.proxmox_endpoint == "" ? null : var.proxmox_endpoint
  insecure  = var.proxmox_insecure
  api_token = var.proxmox_api_token == "" ? null : var.proxmox_api_token

  ssh {
    agent    = true
    username = var.proxmox_ssh_username
  }
}
