# UNIT: pve_cluster_1 — ONE independent PVE unit (a cluster, or a single node).
#
# A unit owns exactly one Terraform state. The shared code lives once in
# ../../stacks/cluster; this file only selects it and inherits the root config
# (backend + encryption generation). Per-unit data is written by the Ansible
# `pve` role into the generated *.auto.tfvars next to this file, and the
# operator's `tfvars/terraform.tfvars` is auto-loaded from here.

include "root" {
  path = find_in_parent_folders("root.hcl")
}

terraform {
  source = "../../stacks/cluster"
}
