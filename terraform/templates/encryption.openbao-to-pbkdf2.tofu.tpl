# OpenTofu-only client-side state/plan encryption — rollover OpenBao -> PBKDF2.
#
# OPTIONAL / NOT WIRED BY DEFAULT. One-time bridge to move an existing
# OpenBao-encrypted state/plan back to the local PBKDF2 key provider (e.g. to
# drop the OpenBao runtime dependency):
#   make init  ENGINE=tofu ENCRYPTION=openbao-to-pbkdf2
#   make apply ENGINE=tofu ENCRYPTION=openbao-to-pbkdf2   # re-wraps under PBKDF2
#   make init  ENGINE=tofu ENCRYPTION=pbkdf2              # enforced pbkdf2
#
# Both providers are declared and named `state` for the same reason as the
# forward rollover: the `fallback` must find the existing OpenBao metadata
# (`key_provider.openbao.state`), and the PBKDF2 provider is named `state` so
# the enforced pbkdf2 template reads the re-wrapped state afterwards.
#
# Requires the OpenBao server to be reachable (BAO_ADDR / BAO_TOKEN) for this
# one-time read; afterwards the state no longer needs it. See docs/runbooks.md.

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
      method = method.aes_gcm.pbkdf2
      fallback {
        method = method.aes_gcm.openbao
      }
      enforced = true
    }
    plan {
      method = method.aes_gcm.pbkdf2
      fallback {
        method = method.aes_gcm.openbao
      }
      enforced = true
    }
  }
}
