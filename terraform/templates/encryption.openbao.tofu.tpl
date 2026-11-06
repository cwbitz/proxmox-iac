# OpenTofu-only client-side state/plan encryption — OpenBao (Transit) key provider.
#
# OPTIONAL / NOT WIRED BY DEFAULT. The default key provider is `pbkdf2`
# (encryption.pbkdf2.tofu.tpl); this template only takes effect when explicitly
# selected:
#   make encryption ENCRYPTION=openbao
#   make init   ENGINE=tofu ENCRYPTION=openbao
#
# `make encryption` copies this template to the gitignored
# `the unit's generated encryption.auto.tofu`, which is what OpenTofu loads. Terraform
# ignores `.tofu` entirely (no conditional HCL).
#
# Envelope encryption: an AES-GCM data key encrypts state/plan; that data key is
# wrapped by the OpenBao Transit named key. Unlike PBKDF2, OpenBao supports key
# versioning/rotation (no AES-GCM key saturation) at the cost of a runtime
# dependency: if OpenBao is unreachable the state/plan cannot be decrypted.
#
# Server-side prerequisites (OpenBao runs OUTSIDE this repo — separate project /
# container stack; NOT managed here; see docs/runbooks.md):
#   - Transit secrets engine enabled and a named key created
#   - a token with datakey + decrypt on that key
# Connection details are read from the environment (kept out of HCL/state):
#   BAO_ADDR   e.g. https://bao.example.lan:8200   (default https://127.0.0.1:8200)
#   BAO_TOKEN  token for the named key above
# The server's TLS certificate must be trusted by the control node.

variable "state_encryption_openbao_key_name" {
  type        = string
  description = "OpenBao Transit key name used to wrap the state/plan data key."
  default     = "proxmox-iac-state"
}

terraform {
  encryption {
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
      method   = method.aes_gcm.state
      enforced = true
    }
    plan {
      method   = method.aes_gcm.state
      enforced = true
    }
  }
}
