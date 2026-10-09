# Design: Secrets & State (encryption, key management, remote backend)

> **STATUS: PARTIALLY IMPLEMENTED (Phase 1 + Phase 2; `openbao` opt-in).**
> Phase 1 (OpenTofu generated `terraform/encryption.auto.tofu` + `make
> state-key`) and Phase 2 (optional S3-compatible backend via `TF_BACKEND` + generated
> `backend.auto.tf` + per-tool lock files) are in place. The `openbao` key
> provider is implemented as an **opt-in, non-default** template (the OpenBao
> server itself is outside this repo). Phase 3 (other backends, secret-manager
> providers) is deferred. The short version lives in `AGENTS.md` → Roadmap.

## 1. Goals / Non-Goals

**Goals**

- Protect the **Terraform-managed secrets** in this repo: the VM admin
  credentials (`admin_user` / `admin_password`), which are rendered into the
  cloud-init user-data snippet and therefore land in the state
  (`proxmox_virtual_environment_file.source_raw.data`) and in local
  `terraform/state/terraform.tfstate` as plaintext.
- Keep supporting **both Terraform and OpenTofu** from the same configuration
  tree, without conditional logic and without breaking either tool.
- Offer **optional cloud state storage** (S3-compatible first: MinIO / AWS S3)
  while leaving local state as a valid choice.
- Document the tradeoffs precisely so an operator can choose a threat model.

**Non-Goals**

- Managing the VM admin user outside Terraform (the `ignore_changes` pattern
  used by the audited `Mafyuh/iac` repo). Cloud-init user/keys/hardening is a
  core feature of this project and stays Terraform-owned.
- Forcing a remote backend. Local state remains supported (explicitly opt-in to
  remote).
- Client-side state encryption for **Terraform** itself (it does not exist;
  Terraform relies on backend-side encryption).

## 2. Problem statement

Today:

- `terraform/envs/<unit>/terraform.tfvars` is **gitignored** but holds `admin_user` /
  `admin_password` in plaintext.
- `admin_password` is consumed by the cloud-init user-data object in
  `terraform/stacks/cluster/modules/node/main.tf` (rendered from the per-OS `user_data/*.tftpl`),
  uploaded as a snippet (`proxmox_virtual_environment_file.source_raw.data`) and
  persisted to **state**.
- State is local `terraform/state/terraform.tfstate` (plaintext JSON, gitignored).
- `sensitive = true` is **display redaction only**; it does not encrypt the
  tfvars or the state.

`ephemeral` + `write-only` would avoid the state entirely, but **bpg/proxmox
0.112 has no write-only attribute** for the cloud-init snippet / VM admin
fields, so an ephemeral secret cannot be consumed. Deferred until the provider
supports it.

## 3. Background

### 3.1 Terraform vs OpenTofu state encryption

- **OpenTofu** (MPL fork, Linux Foundation) has native **state and plan
  encryption** (`terraform { encryption { ... } }`, or the `TF_ENCRYPTION`
  environment variable). It is **client-side**: data is encrypted before being
  written to any backend.
- **Terraform** (HashiCorp, BUSL) does **not** offer client-side state
  encryption as of v1.16. Its official guidance is: `sensitive` +
  `ephemeral`/write-only + a **remote backend with encryption at rest**
  (HCP Terraform, S3 `encrypt = true`, GCS CMEK, ...).

### 3.2 Envelope encryption (OpenTofu)

- A per-state/plan **data key** is generated; the state/plan is encrypted with
  **AES-GCM**.
- The data key is **wrapped** by the key provider's key (KEK); the wrapped key +
  metadata is stored next to the encrypted data.
- Decryption unwraps the data key via the same key provider.
- Config is resolved during `tofu init` (variables/locals allowed, but must not
  depend on state).

### 3.3 Key providers (OpenTofu-only)

| `key_provider` | Key source | Self-hosted | Extra app on control node | Notes |
|---|---|---|---|---|
| `pbkdf2` | Passphrase (PBKDF2-HMAC-SHA512) | yes | none | Default candidate; passphrase ≥16 chars |
| `openbao` | OpenBao / Vault ≤1.14 (MPL) Transit | yes | none (HTTP) | Proper self-hosted KMS; BUSL Vault >1.14 unsupported |
| `aws_kms` | AWS KMS | no | none (cloud creds) | key wrap; auto-rotation |
| `gcp_kms` | Google Cloud KMS | no | none (cloud creds) | key wrap |
| `azure_vault` | Azure Key Vault | no | none (cloud creds) | RSA-OAEP / AES-GCM (HSM) |
| `external` | External program (JSON protocol) | yes | **custom program required** | **Experimental** |

Methods: `aes_gcm` (only stable method), `unencrypted` (migration only),
`external` (experimental). `enforced = true` prevents writing unencrypted data
when the config is absent.

### 3.4 Providers are a different layer (important)

`bitwarden/bitwarden-secrets`, `hashicorp/vault`, `hashicorp/external` are
ordinary **Terraform providers** (secret fetchers). They are usable by **both**
Terraform and OpenTofu, and they **cannot** be used as OpenTofu key providers.

Two orthogonal layers:

1. **State encryption** — OpenTofu only; key providers as in §3.3.
2. **Fetching app secrets** — cross-tool providers (`bitwarden-secrets`,
   `vault`, `external`, ...). Values still land in state unless the provider
   exposes ephemeral resources.

Consequence: "compatible with both tools" does **not** mean "choose a key
provider per tool" — Terraform simply has none. For OpenTofu we pick one key
provider; for Terraform we fall back to backend-side encryption.

### 3.5 `.tofu` extension = cross-tool switch

Per OpenTofu's Files and Directories docs: OpenTofu loads `.tf` **and** `.tofu`
(and `.tf.json` / `.tofu.json`); when the same base name exists, the `.tofu`
file wins and the `.tf` file is ignored. **Terraform only loads `.tf` /
`.tf.json` and ignores `.tofu`.**

Therefore an `encryption.tofu` file containing
`terraform { encryption { ... } }` is:

- **ignored by Terraform** (no unknown-block parse error), and
- **applied by OpenTofu**.

No conditional HCL, no generated files, no Makefile branching to *select* the
encryption block.

## 4. Decided design

### 4.1 Encryption: OpenTofu-only, via generated `encryption.auto.tofu`

Commit `terraform/templates/encryption.pbkdf2.tofu.tpl` (a template) and let
`make encryption` (run by `init`, `ENCRYPTION=pbkdf2` default) render the
gitignored `terraform/encryption.auto.tofu`:

```hcl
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
```

- **Why generated, not hand-written**: HCL cannot select a `key_provider` with a
  variable, and two `terraform { encryption { state {} } }` blocks would
  conflict. A template + Terragrunt `generate` (root.hcl) mirrors the repo's
  generated-bridge pattern (`terraform/envs/<unit>/backend.tf`,
  `encryption.auto.tofu`): `ENCRYPTION=<name>` selects
  `encryption.<name>.tofu.tpl`. The generated file is gitignored; Terraform
  ignores `.tofu` entirely.
- **Passphrase file**: `~/.config/projects/proxmox-iac/state_encryption_passphrase`
  (mode `0600`, outside the repo, same location convention as the Ansible vault
  password). Read via `pathexpand` + `file()` at `tofu init`; can be overridden
  with `TF_VAR_state_encryption_passphrase_file` (CI/secret manager).
- A `make state-key` helper will generate the file if missing (openssl) and
  never overwrite; mirrors `ansible/roles/pve/tasks/ensure_secrets.yml`.
- **Key provider is swappable**: `openbao` (recommended self-hosted KMS) and
  the cloud KMS options are documented; the default stays `pbkdf2` (zero new
  services). To add a provider, drop `encryption.<name>.tofu.tpl` and run
  `make encryption ENCRYPTION=<name>`; switching an already-encrypted state
  requires a `fallback {}` block (see §6).
- **Terraform users**: the file is ignored; state stays unencrypted. Document
  the guidance to use a remote backend with encryption at rest instead.

### 4.2 Lock files: per tool

`.terraform.lock.hcl` is shared by both tools at the same path, and provider
registry addresses can differ (`registry.terraform.io` vs
`registry.opentofu.org`). Decision: **maintain one lock file per tool**, and let
the Makefile back up/restore or copy the right one before `init`
(e.g. `.terraform.lock.hcl.terraform` / `.terraform.lock.hcl.opentofu`). Keep
the active `.terraform.lock.hcl` gitignored.

### 4.3 State backend: optional, user-chosen (default local)

Do **not** force a remote backend.

- Default remains `local`.
- Operator selects a backend explicitly (e.g. `TF_BACKEND=s3`), and the Makefile
  generates a gitignored `terraform/envs/<unit>/backend.tf (generated by root.hcl)` for the chosen type
  (mirrors the repo's existing generated-bridge pattern). This is required
  because a single `backend` block has a fixed type and cannot be switched by a
  variable.
- **Phase 1 scope: S3-compatible only** — AWS S3 and MinIO first (same backend
  type; differences via `endpoint` / `use_path_style` / `skip_*`). This also
  covers Ceph RGW, Cloudflare R2, Backblaze B2, Wasabi, Spaces, Scaleway, ...
  `gcs` / `azurerm` are deferred to a later phase.
- Keys via env (`AWS_ACCESS_KEY_ID` / `AWS_SECRET_ACCESS_KEY`) or a gitignored
  `.tfbackend`.
- Enable versioning and a lock (`use_lockfile`, or DynamoDB `dynamodb_table`
  for older configs).
- OpenTofu client-side encryption is backend-agnostic: whatever is stored in
  MinIO/S3 is ciphertext.

### 4.4 App secrets (VM admin) — unchanged for now

Keep the current model: gitignored `terraform/envs/<unit>/terraform.tfvars` + `sensitive`. An
external secret-manager provider (`bitwarden-secrets` / `vault`) to feed
`admin_user`/`admin_password` is a **later** option; note that those values still
land in state (data sources are persisted), so it only removes them from
`tfvars`, not from state. The meaningful protection for the state is §4.1
(OpenTofu) or backend encryption (Terraform).

## 5. Implementation plan (phased)

**Phase 0 — docs/convention — DONE**
- This design doc + `AGENTS.md` roadmap entry.

**Phase 1 — OpenTofu encryption (additive, no backend change) — DONE**
- `terraform/templates/encryption.pbkdf2.tofu.tpl` (PBKDF2 + AES-GCM, `enforced`) rendered
  by `make encryption` (run by `init`, `ENCRYPTION=pbkdf2` default) into the
  gitignored `terraform/encryption.auto.tofu`; `make state-key`; passphrase at
  `~/.config/projects/proxmox-iac/state_encryption_passphrase`.
- Existing plaintext state: operator runs the one-time `unencrypted` fallback
  migration (documented in runbooks); the generated file ships already enforced.
- `.gitignore`: per-tool lock split + generated `*.auto.tofu`; passphrase lives
  outside the repo.

**Phase 2 — optional S3-compatible backend — DONE**
- Makefile: `TF_BACKEND` (`local` | `s3`), `make backend` generates
  `terraform/envs/<unit>/backend.tf (generated by root.hcl)`; `backends/s3.tfbackend.example` (S3 + MinIO).
- Per-tool lock files (`make lock-restore` / `make lock-save`).
- Documented `init -migrate-state` and MinIO/S3 setup in `docs/runbooks.md`.

**Phase 3a — `openbao` key provider (opt-in, NOT wired) — DONE**
- `terraform/templates/encryption.openbao.tofu.tpl` (Transit `key_name` + `BAO_ADDR` /
  `BAO_TOKEN`) plus transition templates selected with `ENCRYPTION=<name>`; the
  default stays `pbkdf2`. Requires an OpenBao instance (Transit engine enabled +
  named key) **outside this repo**. Full transition matrix in §6; all paths
  verified end-to-end against a local OpenBao Transit server.

**Phase 3b (deferred) — other backends / secret manager**
- `gcs` / `azurerm` backend templates; optional bitwarden/vault provider for app
  secrets.

## 6. Migration and rollback

Transition templates are one-time bridges (old provider kept as `fallback`), then
the target is enforced. Verified matrix (needs a state backup first):

| From → To | one-time transition | then enforce |
|---|---|---|
| plaintext → PBKDF2 | `pbkdf2-migrate` | `pbkdf2` |
| PBKDF2 → plaintext | `pbkdf2-rollback` | — |
| plaintext → OpenBao | `openbao-migrate` | `openbao` |
| OpenBao → plaintext | `openbao-rollback` | — |
| PBKDF2 → OpenBao | `pbkdf2-to-openbao` | `openbao` |
| OpenBao → PBKDF2 | `openbao-to-pbkdf2` | `pbkdf2` |

- **Enabling encryption on existing plaintext state**: OpenTofu refuses to read
  unencrypted data once a method is set; the `*-migrate` templates add the
  `unencrypted` fallback and re-encrypt on the next write.
- **Key-provider rollover (PBKDF2 ↔ OpenBao)**: both providers are declared and
  named `state` so the `fallback` finds the existing metadata
  (`key_provider.<type>.state`); the old names must not change.
- **Rolling back encryption**: the `*-rollback` templates make `unencrypted`
  primary with the previous provider as fallback; the next write is plaintext
  (e.g. to run Terraform), or restore from an unencrypted backup.
- **Backend migration**: `tofu init -migrate-state` (and back to `local` the
  same way).
- **Key loss = state loss**: the passphrase/key must be backed up. Exporting the
  passphrase to a password manager is required.

## 7. Risks

- Passphrase/key loss makes state unrecoverable; no "recover" path.
- **AES-GCM key saturation**: with a static PBKDF2 key, many writes degrade
  safety; prefer a KMS with rotation (`openbao`/cloud KMS) for large fleets.
- Terraform users get **no** client-side encryption; only backend encryption.
  This asymmetry must be documented prominently.
- Shared `.terraform.lock.hcl`: switching tools can force re-init; per-tool lock
  files mitigate.
- `.tofu` precedence: never create `encryption.tf` with the same base name, or
  OpenTofu would ignore one of them.
- Generated `backend.auto.tf` and `encryption.auto.tofu` must exist before
  `init`; the Makefile (`make init`) owns both.

## 8. Decisions and remaining questions

**Decided (implemented in Phases 1-2)**

1. Default key provider is `pbkdf2` (zero new services); `openbao` / cloud KMS
   remain documented alternatives for later.
2. The passphrase lives in the `~/.config/projects/proxmox-iac/` file only
   (same convention as the Ansible vault password); it is not duplicated in the
   Ansible vault.
3. Cloud backend scope is **MinIO / S3 first**; `gcs` / `azurerm` are deferred.
4. Terraform/OpenTofu lock files are per tool (Makefile restore/save).
5. Remote backend is **opt-in** (`TF_BACKEND=local|s3`), never forced.

**Remaining questions**

1. Whether to add a `bitwarden-secrets` / `vault` provider for app secrets,
   given it does **not** keep values out of state (only out of `tfvars`).
2. Whether to **switch** to the `openbao` key provider once an OpenBao instance
   exists (better rotation than a static PBKDF2 key). The provider templates are
   now available; only the operational decision remains.
3. Additional backends (`gcs`, `azurerm`) and their config templates.
