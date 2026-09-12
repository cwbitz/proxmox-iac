# OpenTofu-only client-side state/plan encryption — PBKDF2 MIGRATION variant.
#
# This is a TEMPLATE used ONLY to convert an existing UNENCRYPTED state/plan to
# the PBKDF2 + AES-GCM encryption below. It adds the `unencrypted` method as a
# `fallback`, so OpenTofu can read the existing plaintext once; on the next
# state/plan write it re-encrypts with the primary method.
#
# Usage (`make` regenerates encryption.auto.tofu from the selected template, so
# a hand-edit would be clobbered — use this variant instead):
#   make tf-init TF=tofu ENCRYPTION=pbkdf2-migrate
#   make tf-plan TF=tofu ENCRYPTION=pbkdf2-migrate   # or tf-apply
#   make tf-init TF=tofu                              # back to enforced pbkdf2
#
# `enforced` is intentionally omitted here (per the OpenTofu "Pre-existing
# project" guide); the enforced `encryption.pbkdf2.tofu.tpl` is used afterwards.
#
# The passphrase is read from a file OUTSIDE the repo (same convention as the
# Ansible vault password), created once by `make state-key`:
#   ~/.config/projects/proxmox-iac/state_encryption_passphrase

variable "state_encryption_passphrase_file" {
  type        = string
  description = "Path to the OpenTofu state/plan encryption passphrase file (>= 16 chars)."
  default     = "~/.config/projects/proxmox-iac/state_encryption_passphrase"
}

terraform {
  encryption {
    method "unencrypted" "migrate" {}
    key_provider "pbkdf2" "state" {
      passphrase = chomp(file(pathexpand(var.state_encryption_passphrase_file)))
    }
    method "aes_gcm" "state" {
      keys = key_provider.pbkdf2.state
    }
    state {
      method = method.aes_gcm.state
      fallback {
        method = method.unencrypted.migrate
      }
    }
    plan {
      method = method.aes_gcm.state
      fallback {
        method = method.unencrypted.migrate
      }
    }
  }
}
