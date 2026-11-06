# Terragrunt ROOT configuration for every unit under terraform/envs/.
#
# Each unit's terragrunt.hcl includes this file (via find_in_parent_folders)
# and points `terraform { source }` at ../../stacks/cluster. Terragrunt then
# runs that shared stack as the unit's root configuration, generating the
# per-unit backend + OpenTofu encryption files here.
#
# Env knobs (exported before `terragrunt`):
#   STATE_BACKEND  local (default) | s3   -- selects the state backend
#   ENCRYPTION  pbkdf2 (default) | openbao | <transition>  -- OpenTofu key provider

locals {
  backend = get_env("STATE_BACKEND", "local")

  # Local backend: state lives in <unit>/state/ so it survives .terragrunt-cache.
  # get_terragrunt_dir() is the unit directory (where terragrunt.hcl lives).
  backend_local = <<-EOT
    terraform {
      backend "local" {
        path = "${get_terragrunt_dir()}/state/terraform.tfstate"
      }
    }
  EOT

  # Remote backend (e.g. s3): the operator-provided *.tfbackend carries the
  # bucket/key/etc. `try` keeps local runs safe when the file is absent.
  backend_remote = <<-EOT
    terraform {
      backend "${local.backend}" {
    ${indent(6, try(file(find_in_parent_folders("backends/${local.backend}.tfbackend")), ""))}
      }
    }
  EOT
}

generate "backend" {
  path      = "backend.tf"
  if_exists = "overwrite_terragrunt"
  contents  = local.backend == "local" ? local.backend_local : local.backend_remote
}

# OpenTofu client-side state/plan encryption. `.tofu` is loaded by OpenTofu and
# IGNORED by Terraform, so this is a no-op for Terraform runs.
generate "encryption" {
  path      = "encryption.auto.tofu"
  if_exists = "overwrite_terragrunt"
  contents  = file(find_in_parent_folders("templates/encryption.${get_env("ENCRYPTION", "pbkdf2")}.tofu.tpl"))
}
