# State migrations for provider resource-type renames (bpg/proxmox ADR-007).
# `proxmox_virtual_environment_*` -> the short `proxmox_*` form: the `moved` block
# keeps the existing state address, so no resource is destroyed/recreated.
# Safe to delete once every unit has run a plan/apply with this file.

moved {
  from = proxmox_virtual_environment_download_file.image_import
  to   = proxmox_download_file.image_import
}
