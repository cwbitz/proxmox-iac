# OpenTofu-only client-side state/plan encryption — rollover PBKDF2 -> OpenBao.
#
# OPTIONAL / NOT WIRED BY DEFAULT. One-time bridge to move an existing
# PBKDF2-encrypted state/plan to the OpenBao key provider:
#   make init  ENGINE=tofu ENCRYPTION=pbkdf2-to-openbao
#   make apply ENGINE=tofu ENCRYPTION=pbkdf2-to-openbao   # re-wraps under OpenBao
#   make init  ENGINE=tofu ENCRYPTION=openbao             # enforced openbao
#
# Why both providers are declared and named `state`: OpenTofu stores each key
# provider's material under a metadata key derived from its type+name
# (`key_provider.pbkdf2.state`). Keeping the PBKDF2 provider/method names intact
# lets the `fallback` read the existing ciphertext, while the new OpenBao
# provider is also named `state` so the enforced openbao template
# (`key_provider.openbao.state`) reads the re-wrapped state afterwards.
# The AES-GCM method labels differ only to avoid a duplicate-block error.
#
# Server-side prerequisites (OpenBao runs OUTSIDE this repo; NOT managed here):
# Transit enabled + named key + token with datakey/decrypt; env BAO_ADDR /
# BAO_TOKEN; trusted TLS cert (see docs/runbooks.md).

variable "state_encryption_passphrase_file" {
  type        = string
  description = "Path to the OpenTofu state/plan encryption passphrase file (>= 16 chars)."
  default     = "~/.config/projects/proxmox-iac/state_encryption_passphrase"
}

variable "state_encryption_openbao_key_name" {
  type        = string
  description = "OpenBao Transit key name used to wrap the state/plan data key."
  default     = "proxmox-iac-state"
}

terraform {
  encryption {
    key_provider "pbkdf2" "state" {
      passphrase = chomp(file(pathexpand(var.state_encryption_passphrase_file)))
    }
    key_provider "openbao" "state" {
      key_name            = var.state_encryption_openbao_key_name
      transit_engine_path = "transit"
      key_length          = 32
    }
    method "aes_gcm" "pbkdf2" {
      keys = key_provider.pbkdf2.state
    }
    method "aes_gcm" "openbao" {
      keys = key_provider.openbao.state
    }
    state {
      method = method.aes_gcm.openbao
      fallback {
        method = method.aes_gcm.pbkdf2
      }
      enforced = true
    }
    plan {
      method = method.aes_gcm.openbao
      fallback {
        method = method.aes_gcm.pbkdf2
      }
      enforced = true
    }
  }
}
