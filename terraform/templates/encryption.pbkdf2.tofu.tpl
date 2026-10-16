# OpenTofu-only client-side state/plan encryption — PBKDF2 key provider.
#
# This is a TEMPLATE. `make encryption` (run by `init`) copies it to the
# gitignored `the unit's generated encryption.auto.tofu`, which is what OpenTofu actually
# loads. The generated file uses the `.tofu` extension: OpenTofu loads `.tofu`
# files and, per its "Files and Directories" docs, prefers them over a
# same-named `.tf` file. Terraform only loads `.tf` / `.tf.json` and IGNORES
# `.tofu` — so this whole block is the cross-tool switch: OpenTofu encrypts,
# Terraform skips it. No conditional HCL, no Makefile branch inside the HCL.
#
# Select another key provider with `make encryption ENCRYPTION=<name>`; the
# template name must match `encryption.<name>.tofu.tpl`. The `openbao` (remote
# self-hosted KMS) option is available as `encryption.openbao.tofu.tpl`.
#
# The passphrase is read from a file OUTSIDE the repo (same convention as the
# Ansible vault password). Create it with `make state-key` (never overwrites an
# existing key):
#   ~/.config/projects/proxmox-iac/state_encryption_passphrase
# Override the path with TF_VAR_state_encryption_passphrase_file.
#
# Envelope encryption: an AES-GCM data key encrypts state/plan; the data key is
# wrapped by the PBKDF2-derived key. See docs/design-secrets-state.md.

variable "state_encryption_passphrase_file" {
  type        = string
  description = "Path to the OpenTofu state/plan encryption passphrase file (>= 16 chars)."
  default     = "~/.config/projects/proxmox-iac/state_encryption_passphrase"
}

terraform {
  encryption {
    key_provider "pbkdf2" "state" {
      passphrase = chomp(file(pathexpand(var.state_encryption_passphrase_file)))
    }
    method "aes_gcm" "state" {
      keys = key_provider.pbkdf2.state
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
