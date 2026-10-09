# TFLint configuration (Terraform language ruleset, bundled with tflint — no
# plugin download needed, so linting stays offline like ansible-lint).
# There is no bpg/proxmox-specific ruleset; this covers language-level checks
# (deprecated syntax, unused declarations, naming, best practices).

plugin "terraform" {
  enabled = true
  preset  = "recommended"
}

# Reusable child modules declare provider SOURCES only; the version constraints
# are owned by the root stack (terraform/stacks/cluster/versions.tf) to keep a
# single source of truth. This is the documented reason to skip the rule.
rule "terraform_required_providers" {
  enabled = false
}
