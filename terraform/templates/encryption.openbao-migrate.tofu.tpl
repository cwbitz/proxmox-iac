# OpenTofu-only client-side state/plan encryption — OpenBao MIGRATION variant.
#
# OPTIONAL / NOT WIRED BY DEFAULT. This is the one-time bridge used to adopt the
# OpenBao key provider over an existing UNENCRYPTED state/plan. It adds the
# `unencrypted` method as a `fallback`, so OpenTofu can read the current
# plaintext once; the next state/plan write is encrypted with OpenBao.
#
# Usage (make regenerates encryption.auto.tofu from the selected template):
#   make init  ENGINE=tofu ENCRYPTION=openbao-migrate
#   make apply ENGINE=tofu ENCRYPTION=openbao-migrate   # writes the state encrypted
#   make init  ENGINE=tofu ENCRYPTION=openbao           # back to enforced openbao
#
# Switching an already PBKDF2-ENCRYPTED state to OpenBao is a separate case:
# use ENCRYPTION=pbkdf2-to-openbao (keeps PBKDF2 as the fallback, and both key
# providers named `state`, so no alias bookkeeping is needed).
#
# Server-side prerequisites (OpenBao runs OUTSIDE this repo; NOT managed here):
# Transit enabled + named key + token with datakey + decrypt; env BAO_ADDR /
# BAO_TOKEN; trusted TLS cert (see docs/runbooks.md).

variable "state_encryption_openbao_key_name" {
  type        = string
  description = "OpenBao Transit key name used to wrap the state/plan data key."
  default     = "proxmox-iac-state"
}

terraform {
  encryption {
    method "unencrypted" "migrate" {}
    key_provider "openbao" "state" {
      key_name            = var.state_encryption_openbao_key_name
      transit_engine_path = "transit"
      key_length          = 32
      # token / address come from BAO_TOKEN / BAO_ADDR on purpose.
    }
    method "aes_gcm" "state" {
      keys = key_provider.openbao.state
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
