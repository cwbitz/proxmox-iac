
# --- On-host image preparation ------------------------------------------------
# Precheck: the image storage must expose 'Import' (for method=import), the PVE
# host needs qemu-img + a directory storage path (for prepare != none), and any
# prebuilt image (prepare = "none") must already exist on the image storage.

resource "terraform_data" "image_precheck" {
  count = length(var.vms) > 0 ? 1 : 0

  # Re-run whenever the node/storage OR the set of used images changes, so a
  # newly referenced prebuilt image is actually checked.
  triggers_replace = [
    var.node_hostname,
    var.image_storage,
    var.snippet_storage,
    join(",", sort(local.used_images)),
  ]

  provisioner "local-exec" {
    interpreter = ["bash", "-c"]
    command     = <<-EOT
      set -euo pipefail
      ssh_opts="-o BatchMode=yes -o ConnectTimeout=8 -o StrictHostKeyChecking=accept-new"
      storage_json=$(ssh $ssh_opts ${local.ssh_user}@${var.node.host} \
        "sudo -n pvesh get /storage/${var.image_storage} --output-format json")
      %{if local.needs_import}
      printf '%s' "$storage_json" | grep -q 'import' \
        || { echo "ERROR: storage '${var.image_storage}' has no 'import' content — enable it (Datacenter > Storage)." >&2; exit 1; }
      %{endif}
      snippet_storage_json=$(ssh $ssh_opts ${local.ssh_user}@${var.node.host} \
        "sudo -n pvesh get /storage/${var.snippet_storage} --output-format json")
      printf '%s' "$snippet_storage_json" | python3 -c 'import json,sys; d=json.load(sys.stdin); sys.exit(0 if "snippets" in [x.strip() for x in d.get("content", "").split(",")] else 1)' \
        || { echo "ERROR: storage '${var.snippet_storage}' has no 'snippets' content — enable 'Snippets' content for it in Datacenter > Storage." >&2; exit 1; }
      snippet_dir=$(printf '%s' "$snippet_storage_json" | python3 -c 'import json,sys; d=json.load(sys.stdin); print(((d.get("path") or "/mnt/pve/" + d.get("storage", "${var.snippet_storage}")).rstrip("/") + "/snippets"))')
      ssh $ssh_opts ${local.ssh_user}@${var.node.host} "sudo -n test -d '$${snippet_dir}'" \
        || { echo "ERROR: snippet directory '$${snippet_dir}' on ${var.node_hostname} is missing — create it after enabling Snippets content." >&2; exit 1; }
      %{if local.needs_prepare}
      ssh $ssh_opts ${local.ssh_user}@${var.node.host} "command -v qemu-img >/dev/null" \
        || { echo "ERROR: qemu-img missing on ${var.node.host} (needed to prepare images)." >&2; exit 1; }
      printf '%s' "$storage_json" | grep -q '"path"' \
        || { echo "ERROR: storage '${var.image_storage}' is not a directory storage (iso preparation needs a path)." >&2; exit 1; }
      %{endif}
      %{if local.needs_prebuilt}
      printf '%s' "$storage_json" | grep -q '"path"' \
        || { echo "ERROR: storage '${var.image_storage}' is not a directory storage (prebuilt images need a path)." >&2; exit 1; }
      iso_root=$(printf '%s' "$storage_json" | python3 -c 'import sys,json;print(json.load(sys.stdin)["path"])')
      %{for k, img in local.prebuilt_images}
      ssh $ssh_opts ${local.ssh_user}@${var.node.host} "test -f \"$iso_root/template/iso/${img.file_name}\"" \
        || { echo "ERROR: prebuilt image for '${k}' not found: <${var.image_storage}>:iso/${img.file_name} (expected at $iso_root/template/iso/${img.file_name} on ${var.node_hostname})." >&2; \
             echo "       Place the installed disk there as '<name>.img' (content may be qcow2/raw/vhdx/vmdk; auto-detected). Only ARCHIVES need a prepare mode + url: \"xz\" (.qcow2.xz) or \"tar-qcow2\" (.tar.xz)." >&2; \
             echo "       For a per-VM NixOS image (key 'nixos-<vm>'), build it with 'make nixos-images' (generated bridge), or use image = \"nixos-generic\" for the shared fallback." >&2; exit 1; }
      %{endfor}
      %{endif}
      echo "image precheck OK on ${var.node_hostname}"
    EOT
  }
}

# --- Image downloads ----------------------------------------------------------

resource "proxmox_download_file" "image_import" {
  for_each = local.import_images

  content_type   = "import"
  datastore_id   = var.image_storage
  node_name      = var.node_hostname
  url            = local.image_url[each.key]
  file_name      = each.value.file_name
  upload_timeout = 1800
  # NOTE: the provider marks `checksum`/`checksum_algorithm` as ForceNew, so
  # setting them here would DESTROY+re-download every already-present image on
  # the first apply (and import cannot populate them). Integrity is therefore
  # verified host-side by `terraform_data.image_verify` (no replacement), while
  # the built-in `overwrite` size check still detects upstream updates.

  depends_on = [terraform_data.image_precheck]
}

# --- Image preparation --------------------------------------------------------
# Archive images (method=iso, prepare = "xz" | "tar-qcow2") are downloaded AND
# unpacked on the PVE host, then the downloaded archive is deleted so only the
# final disk remains. (The archive is NOT a Terraform resource, so it cannot
# linger or drift.) Only ARCHIVES need this: a prebuilt qcow2/raw/vhdx/vmdk disk
# is simply placed on the iso storage as `<name>.img` (prepare = "none") and PVE
# auto-detects the real format at import — no conversion.
resource "terraform_data" "image_prepare" {
  for_each = local.prepare_images

  depends_on = [terraform_data.image_precheck]

  # Re-run when the image definition changes.
  triggers_replace = [
    each.key,
    try(local.image_url[each.key], ""),
    each.value.prepare,
    each.value.file_name,
    try(each.value.archive_name, ""),
    try(each.value.checksum, ""),
  ]

  provisioner "local-exec" {
    interpreter = ["bash", "-c"]
    command     = <<-EOT
      set -euo pipefail
      ssh_opts="-o BatchMode=yes -o ConnectTimeout=8 -o StrictHostKeyChecking=accept-new"
      iso_root=$(ssh $ssh_opts ${local.ssh_user}@${var.node.host} \
        "sudo -n pvesh get /storage/${var.image_storage} --output-format json" \
        | python3 -c 'import sys,json;print(json.load(sys.stdin)["path"])')
      iso_dir="$iso_root/template/iso"
      ssh $ssh_opts ${local.ssh_user}@${var.node.host} \
        "sudo -n bash -c 'set -e; cd \"$iso_dir\"; \
         rm -f \"${each.value.file_name}\" \"${each.value.archive_name}\" disk.raw disk.qcow2; \
         curl -fL --retry 3 --retry-delay 5 --connect-timeout 15 -o \"${each.value.archive_name}\" \"${local.image_url[each.key]}\"; \
         %{if try(each.value.checksum, "") != ""}echo ${each.value.checksum}  ${each.value.archive_name} | ${each.value.checksum_algorithm == "sha512" ? "sha512sum" : "sha256sum"} -c -; %{endif}\
         %{if each.value.prepare == "xz"}xz -dc \"${each.value.archive_name}\" > disk.qcow2; qemu-img convert -f qcow2 -O raw disk.qcow2 \"${each.value.file_name}\"; rm -f disk.qcow2; \
         %{endif}%{if each.value.prepare == "tar-qcow2"}tar -xf \"${each.value.archive_name}\"; mv -f disk.raw \"${each.value.file_name}\"; \
         %{endif}rm -f \"${each.value.archive_name}\" disk.raw disk.qcow2; \
         qemu-img info \"${each.value.file_name}\" >/dev/null'"
      echo "prepared ${each.value.file_name} on ${var.node_hostname} (archive removed)"
    EOT
  }
}

# --- Image integrity verification ---------------------------------------------
# Host-side checksum check for downloaded `import` images: sha256 of the file on
# the datastore vs the catalog checksum; fails on mismatch. Used INSTEAD of the
# provider `checksum` attribute, which is ForceNew and would destroy+re-download
# every already-present image (import cannot populate it either). Runs on create
# and whenever the catalog checksum changes; it never replaces the file.
resource "terraform_data" "image_verify" {
  for_each = {
    for k, img in local.import_images : k => img
    if try(img.checksum, null) != null && img.checksum != ""
  }

  depends_on = [proxmox_download_file.image_import]

  triggers_replace = [
    each.key,
    try(local.image_url[each.key], ""),
    try(each.value.checksum, ""),
  ]

  provisioner "local-exec" {
    interpreter = ["bash", "-c"]
    command     = <<-EOT
      set -euo pipefail
      ssh_opts="-o BatchMode=yes -o ConnectTimeout=8 -o StrictHostKeyChecking=accept-new"
      dir=$(ssh $ssh_opts ${local.ssh_user}@${var.node.host} \
        "sudo -n pvesh get /storage/${var.image_storage} --output-format json" \
        | python3 -c 'import sys,json;print(json.load(sys.stdin)["path"])')
      printf '%s  %s\n' '${each.value.checksum}' "$dir/import/${each.value.file_name}" \
        | ssh $ssh_opts ${local.ssh_user}@${var.node.host} "sudo -n ${each.value.checksum_algorithm == "sha512" ? "sha512sum" : "sha256sum"} -c -"
      echo "verified ${each.value.file_name} (${each.value.checksum_algorithm}) on ${var.node_hostname}"
    EOT
  }
}
