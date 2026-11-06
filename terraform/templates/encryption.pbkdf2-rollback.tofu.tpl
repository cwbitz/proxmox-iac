# OpenTofu-only client-side state/plan encryption — PBKDF2 ROLLBACK variant.
#
# This is a TEMPLATE used ONLY to convert a PBKDF2 + AES-GCM encrypted state/plan
# BACK to plaintext (e.g. to hand the environment to a Terraform-only workflow,
# which has no client-side encryption). It makes the `unencrypted` method primary
# and keeps PBKDF2 as a `fallback`, so OpenTofu can decrypt the existing
# ciphertext once; the next state/plan write is plaintext.
#
# Usage:
#   make init ENGINE=tofu ENCRYPTION=pbkdf2-rollback
#   make plan ENGINE=tofu ENCRYPTION=pbkdf2-rollback   # or apply
#   make init ENGINE=tofu                              # back to enforced pbkdf2
#
# WARNING: the resulting state/plan is plaintext. Prefer a backend with
# encryption at rest when running Terraform (see docs/design-secrets-state.md).

variable "state_encryption_passphrase_file" {
  type        = string
  description = "Path to the OpenTofu state/plan encryption passphrase file (>= 16 chars)."
  default     = "~/.config/projects/proxmox-iac/state_encryption_passphrase"
}

terraform {
  encryption {
    method "unencrypted" "plain" {}
    key_provider "pbkdf2" "state" {
      passphrase = chomp(file(pathexpand(var.state_encryption_passphrase_file)))
    }
    method "aes_gcm" "state" {
      keys = key_provider.pbkdf2.state
    }
    state {
      method = method.unencrypted.plain
      fallback {
        method = method.aes_gcm.state
      }
    }
    plan {
      method = method.unencrypted.plain
      fallback {
        method = method.aes_gcm.state
      }
    }
  }
}
