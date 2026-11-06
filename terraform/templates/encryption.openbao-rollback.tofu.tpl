# OpenTofu-only client-side state/plan encryption — OpenBao ROLLBACK variant.
#
# OPTIONAL / NOT WIRED BY DEFAULT. One-time bridge to convert an
# OpenBao-encrypted state/plan BACK to plaintext (e.g. to hand the environment to
# a Terraform-only workflow, which has no client-side encryption):
#   make init  ENGINE=tofu ENCRYPTION=openbao-rollback
#   make apply ENGINE=tofu ENCRYPTION=openbao-rollback   # writes plaintext
#   make init  ENGINE=tofu ENCRYPTION=openbao            # back to enforced openbao
#
# The `unencrypted` method is primary and OpenBao is the `fallback`, so the
# existing ciphertext is decrypted once; the next write is plaintext.
# WARNING: the resulting state/plan is plaintext — prefer a backend with
# encryption at rest when running Terraform.
#
# Requires the OpenBao server to be reachable (BAO_ADDR / BAO_TOKEN) for this
# one-time read. See docs/runbooks.md.

variable "state_encryption_openbao_key_name" {
  type        = string
  description = "OpenBao Transit key name used to wrap the state/plan data key."
  default     = "proxmox-iac-state"
}

terraform {
  encryption {
    method "unencrypted" "plain" {}
    key_provider "openbao" "state" {
      key_name            = var.state_encryption_openbao_key_name
      transit_engine_path = "transit"
      key_length          = 32
    }
    method "aes_gcm" "openbao" {
      keys = key_provider.openbao.state
    }
    state {
      method = method.unencrypted.plain
      fallback {
        method = method.aes_gcm.openbao
      }
    }
    plan {
      method = method.unencrypted.plain
      fallback {
        method = method.aes_gcm.openbao
      }
    }
  }
}
