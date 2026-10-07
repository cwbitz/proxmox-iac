# Resources for one PVE node. The provider is injected by the root module
# (aliased per node in standalone mode; the default provider in cluster mode).
#
# VMs are created straight from the base image catalog (`var.images`): a
# download/import for uncompressed qcow2 images, or an iso-storage `file_id`
# import for archives that are prepared on the host (or prebuilt, e.g. NixOS).
# There is NO PVE template and NO clone. All first-boot customization lives in
# the cloud-init user-data rendered per OS family.

locals {
  # Effective per-VM credentials: per-VM override > shared default. `null`
  # means "unset"; an explicit "" / [] is honored as an override (note:
  # coalesce() would skip "" and would error when every argument is empty, so
  # use explicit null checks here).
  vm_admin = {
    for name, vm in var.vms : name => {
      admin_user            = vm.admin_user != null ? vm.admin_user : var.admin_user
      admin_password        = vm.admin_password != null ? vm.admin_password : var.admin_password
      admin_groups          = local.vm_admin_groups[name]
      admin_uid             = vm.admin_uid != null ? vm.admin_uid : var.admin_uid
      admin_gid             = vm.admin_gid != null ? vm.admin_gid : var.admin_gid
      shell                 = local.vm_shell[name]
      admin_ssh_pubkey_file = vm.admin_ssh_pubkey_file != null ? vm.admin_ssh_pubkey_file : (var.vm_defaults.admin_ssh_pubkey_file != null ? var.vm_defaults.admin_ssh_pubkey_file : "")
    }
  }

  # Effective image selection per VM. A VM sets EITHER `image` (a `vm_images`
  # catalog key) OR the first-class `nixos` block. The `nixos` block selects a
  # DEDICATED per-VM NixOS image (`<name>.img`, iso/prepare=none) produced by
  # the generated bridge (a separate Ansible build) — no catalog entry needed.
  # `.img` (not `.qcow2`): PVE directory `iso` storage rejects `.qcow2` in a
  # `file_id`; the content format is auto-detected at import.
  vm_nixos     = { for name, vm in var.vms : name => try(vm.nixos, null) }
  vm_image_key = { for name, vm in var.vms : name => (vm.image != null ? vm.image : "nixos-${name}") }

  # Synthesized catalog entries for the per-VM NixOS images, merged over the
  # static catalog so every downstream image path (os / ostype / method /
  # precheck) works uniformly. The full attribute shape keeps the map type
  # identical to `var.images`.
  synth_nixos_images = {
    for name, vm in var.vms : "nixos-${name}" => {
      os                 = "nixos"
      method             = "iso"
      prepare            = "none"
      url                = null
      mirror_path        = null
      file_name          = "${name}.img"
      archive_name       = null
      ostype             = "l26"
      checksum           = null
      checksum_algorithm = "sha256"
    }
    if vm.nixos != null
  }
  effective_images = merge(var.images, local.synth_nixos_images)

  # Image entry + OS family per VM.
  vm_image = { for name, vm in var.vms : name => local.effective_images[local.vm_image_key[name]] }
  vm_os    = { for name, vm in var.vms : name => local.effective_images[local.vm_image_key[name]].os }

  # Effective image download URL: an explicit catalog `url` wins; otherwise the
  # global `vm_image_mirror_root` + the entry's `mirror_path`; "" for prebuilt
  # images that are not downloaded (method="iso", prepare="none").
  image_url = {
    for k, img in local.effective_images : k => (
      try(img.url, null) != null && try(img.url, "") != ""
      ? img.url
      : (try(img.mirror_path, null) != null && try(img.mirror_path, "") != ""
        ? "${trimsuffix(var.vm_image_mirror_root, "/")}${img.mirror_path}"
      : "")
    )
  }

  # Per-family defaults (groups / shell / base packages). A per-VM `packages`
  # override or a fleet-wide `vm_defaults.admin_groups` / `shell` win.
  os_family = {
    debian = {
      groups   = ["sudo"]
      shell    = "/bin/bash"
      packages = ["sudo", "qemu-guest-agent", "wget", "curl", "vim", "htop", "rsync", "ca-certificates", "docker.io", "docker-compose", "docker-buildx"]
    }
    rhel = {
      groups   = ["wheel"]
      shell    = "/bin/bash"
      packages = ["epel-release", "sudo", "qemu-guest-agent", "wget", "curl", "vim-enhanced", "htop", "rsync", "ca-certificates", "podman-docker", "podman-compose", "buildah"]
    }
    suse = {
      groups   = ["wheel"]
      shell    = "/bin/bash"
      packages = ["sudo", "qemu-guest-agent", "wget", "curl", "vim", "htop", "rsync", "ca-certificates", "docker", "docker-compose", "docker-buildx"]
    }
    arch = {
      groups   = ["wheel"]
      shell    = "/bin/bash"
      packages = ["sudo", "qemu-guest-agent", "wget", "curl", "vim", "htop", "rsync", "ca-certificates", "docker", "docker-compose", "docker-buildx"]
    }
    kali = {
      groups   = ["sudo"]
      shell    = "/bin/bash"
      packages = ["sudo", "qemu-guest-agent", "wget", "curl", "vim", "htop", "rsync", "ca-certificates", "docker.io", "docker-compose", "docker-buildx"]
    }
    freebsd = {
      groups = ["wheel"]
      shell  = "/bin/sh"
      # FreeBSD has no `docker` package; podman is the available engine.
      # `podman-compose` ships as a Python-flavored port (py3XX-podman-compose),
      # so install it by origin to keep the name release-independent; podman has
      # no buildx, `buildah` is the image builder.
      packages = ["sudo", "qemu-guest-agent", "wget", "curl", "vim", "htop", "rsync", "ca_root_nss", "podman", "buildah", "sysutils/podman-compose"]
    }
    nixos = {
      groups = ["wheel"]
      # NixOS has no /bin/bash (only /bin/sh and /run/current-system/sw/bin/bash);
      # sshd refuses a user whose shell path does not exist.
      shell = "/run/current-system/sw/bin/bash"
      # Declarative packages live in the flake (ansible/nix-flake): the image
      # bakes virtualisation.docker (with buildx/compose) + the base tools.
      packages = []
    }
    windows = {
      # cloudbase-init does not consume these, but the local needs a value.
      groups   = ["Administrators"]
      shell    = "cmd.exe"
      packages = []
    }
    none = {
      # No cloud-init at all (TrueNAS, OpenWrt, ...). The image is imported
      # verbatim; no cloud-init drive and no user-data are injected.
      groups   = []
      shell    = ""
      packages = []
    }
  }

  vm_admin_groups = {
    for name, vm in var.vms : name => (
      vm.admin_groups != null
      ? vm.admin_groups
      : (var.vm_defaults.admin_groups != null ? var.vm_defaults.admin_groups : local.os_family[local.vm_os[name]].groups)
    )
  }
  vm_shell = {
    for name, vm in var.vms : name => (
      vm.shell != null
      ? vm.shell
      : (var.vm_defaults.shell != null ? var.vm_defaults.shell : local.os_family[local.vm_os[name]].shell)
    )
  }
  vm_packages = {
    for name, vm in var.vms : name => (
      vm.packages != null
      ? vm.packages
      : local.os_family[local.vm_os[name]].packages
    )
  }

  # Resolve the public-key file to its contents (empty => no key on the VM).
  # `admin_ssh_pubkey_file` is the ADMIN user's key (root has root_ssh_pubkey_file).
  vm_ssh_pubkey = {
    for name, admin in local.vm_admin : name => admin.admin_ssh_pubkey_file != "" ? trimspace(file(admin.admin_ssh_pubkey_file)) : ""
  }

  # Effective root identity per VM: per-VM `root_password` / `root_ssh_pubkey_file`
  # > shared `root_password` / `vm_defaults.root_ssh_pubkey_file` > "" (NO fallback
  # to the admin key). Each identity only uses the key the operator explicitly
  # gave it; a missing key is simply not installed (and warned about below).
  vm_root = {
    for name, vm in var.vms : name => {
      root_password = vm.root_password != null ? vm.root_password : var.root_password
      root_ssh_pubkey_file = (
        vm.root_ssh_pubkey_file != null
        ? vm.root_ssh_pubkey_file
        : (var.vm_defaults.root_ssh_pubkey_file != null
          ? var.vm_defaults.root_ssh_pubkey_file
        : "")
      )
    }
  }

  vm_root_ssh_pubkey = {
    for name, root in local.vm_root : name => root.root_ssh_pubkey_file != "" ? trimspace(file(root.root_ssh_pubkey_file)) : ""
  }

  # Effective root SSH login policy per VM (prohibit-password | no).
  vm_permit_root_login = {
    for name, vm in var.vms : name => coalesce(vm.permit_root_login, var.vm_defaults.permit_root_login, "prohibit-password")
  }
  vm_root_login_allowed = {
    for name, policy in local.vm_permit_root_login : name => policy != "no"
  }

  # Root key actually installed: only when root login is allowed AND a key is
  # configured. With `no` the configured root key is deliberately ignored (no
  # dormant credential for a disabled login path).
  vm_root_key = {
    for name, root in local.vm_root : name => (local.vm_root_login_allowed[name] && local.vm_root_ssh_pubkey[name] != "") ? local.vm_root_ssh_pubkey[name] : ""
  }

  # A VM gets sshd hardening only when it has at least one authorized key
  # (admin or root); otherwise hardening would lock everyone out.
  vm_has_key = {
    for name, admin in local.vm_admin : name => local.vm_ssh_pubkey[name] != "" || local.vm_root_key[name] != ""
  }

  # Effective sshd hardening per VM: per-VM override > shared default > false.
  vm_harden = {
    for name, vm in var.vms : name => coalesce(vm.sshd_hardening_enabled, var.vm_defaults.sshd_hardening_enabled, false)
  }

  # Effective node-exporter toggle per VM: per-VM override > fleet default >
  # true. false => the cloud-init templates omit the install/enable block
  # entirely (no package, no service). NixOS ignores this (declarative image).
  vm_node_exporter = {
    for name, vm in var.vms : name => coalesce(vm.node_exporter, var.vm_defaults.node_exporter, true)
  }

  # Effective DNS per VM: per-VM override > vm_defaults.dns > built-in default.
  vm_dns = {
    for name, vm in var.vms : name => {
      domain = coalesce(
        try(vm.dns.domain, null),
        try(var.vm_defaults.dns.domain, null),
        "internal",
      )
      servers = coalesce(
        try(vm.dns.servers, null),
        try(var.vm_defaults.dns.servers, null),
        [],
      )
    }
  }

  # Effective disk storage per VM: per-VM override > this node's storage_id
  # (required; no default is applied).
  vm_storage = {
    for name, vm in var.vms : name => vm.disk_storage_id != "" ? vm.disk_storage_id : var.node.storage_id
  }

  # Effective console per VM: per-VM override > vm_defaults.console > family
  # default. `spice` selects the display device (qxl => SPICE, else `vga` =>
  # VNC/noVNC). `xtermjs` is the independent serial device and coexists with
  # either; it defaults to true for OS families that expose a serial console
  # (getty/serial-getty) and to FALSE for `windows`, whose client OS has no
  # usable interactive serial console, so an xterm.js tab would be dead weight.
  vm_console = {
    for name, vm in var.vms : name => {
      xtermjs = (
        try(vm.console.xtermjs, null) != null
        ? vm.console.xtermjs
        : (var.vm_defaults.console.xtermjs != null
          ? var.vm_defaults.console.xtermjs
        : local.vm_os[name] != "windows")
      )
      spice = try(vm.console.spice, null) != null ? vm.console.spice : var.vm_defaults.console.spice
    }
  }
  # Display: qxl => SPICE; otherwise VGA, whose VNC clipboard is always on.
  vm_vga = { for name, c in local.vm_console : name => c.spice ? "qxl" : "std" }

  # Images referenced by this node's VMs (effective keys: catalog keys plus the
  # synthesized `nixos-<vm>` per-VM NixOS images).
  used_images = distinct([for name, vm in var.vms : local.vm_image_key[name]])
  import_images = {
    for k, img in local.effective_images : k => img
    if contains(local.used_images, k) && img.method == "import"
  }
  prepare_images = {
    for k, img in local.effective_images : k => img
    if contains(local.used_images, k) && img.method == "iso" && img.prepare != "none"
  }
  # Prebuilt images: method=iso + prepare=none. They are NOT downloaded by
  # Terraform, so they must already exist on the image storage; image_precheck
  # verifies this and fails with an actionable message.
  prebuilt_images = {
    for k, img in local.effective_images : k => img
    if contains(local.used_images, k) && img.method == "iso" && img.prepare == "none"
  }
  needs_import   = length(local.import_images) > 0
  needs_prepare  = length(local.prepare_images) > 0
  needs_prebuilt = length(local.prebuilt_images) > 0

  vm_ostype = { for name, vm in var.vms : name => local.effective_images[local.vm_image_key[name]].ostype }

  # Secure Boot (OVMF pre-enrolled keys) is OFF unless a VM opts in explicitly.
  # It is never required to boot a PVE guest (Windows 11 installs/boots without
  # it too); most UEFI guests ship unsigned bootloaders (TrueNAS/openwrt/...) and
  # are REJECTED when it is on. Enable it only for guests that explicitly need
  # verified boot (e.g. a hardened Windows 11 build / BitLocker attestation).
  vm_secure_boot = {
    for name, vm in var.vms : name => coalesce(vm.secure_boot, false)
  }

  # Resolve per-VM `passthrough` (PVE mapping NAMES) into concrete hostpci/usb
  # entries. kind="pci" entries get sequential hostpci slots after any raw
  # `hostpci` entries; kind="usb" entries become `usb` mappings (PVE slots
  # usb0, usb1, ... automatically). Names are validated at plan time by the
  # preconditions on the VM resource below.
  vm_hostpci = {
    for name, vm in var.vms : name => concat(
      [for h in vm.hostpci : {
        device  = h.device
        id      = h.id != "" ? h.id : null
        mapping = h.mapping != "" ? h.mapping : null
        pcie    = h.pcie
        xvga    = h.xvga
        rombar  = h.rombar
      }],
      [for i, p in [for p in vm.passthrough : p if p.kind == "pci"] : {
        device  = "hostpci${i + length(vm.hostpci)}"
        id      = null
        mapping = p.name
        pcie    = p.pcie
        xvga    = p.xvga
        rombar  = p.rombar
      }]
    )
  }
  vm_usb = {
    for name, vm in var.vms : name => [
      for p in vm.passthrough : {
        mapping = p.name
        usb3    = p.usb3
      } if p.kind == "usb"
    ]
  }

  # Cross-VM exclusivity: a physical PCI/USB device (or IOMMU group) can be owned
  # by only ONE running VM at a time (VFIO is single-owner). Surface any mapping
  # claimed by more than one VM on this node at plan time (see the `check` block
  # below) instead of letting the second VM fail to start with a cryptic error.
  passthrough_claims = flatten([
    for name, vm in var.vms : [
      for p in vm.passthrough : { vm = name, id = "${p.kind}:${p.name}" }
    ]
  ])
  passthrough_claim_dupes = distinct([
    for c in local.passthrough_claims : c.id
    if length([for x in local.passthrough_claims : x if x.id == c.id]) > 1
  ])

  # Effective PBS backup config per VM (null => no backup job). Precedence:
  # explicit `backup` block > `backup_enabled` (false opts out, true opts in)
  # > the fleet-wide `vm_backup_defaults.enabled`.
  vm_backup = {
    for name, vm in var.vms : name => (
      vm.backup != null ? {
        storage      = vm.backup.storage
        schedule     = vm.backup.schedule
        keep_daily   = vm.backup.keep_daily
        keep_weekly  = vm.backup.keep_weekly
        keep_monthly = vm.backup.keep_monthly
        mode         = vm.backup.mode
        compress     = vm.backup.compress
        } : (
        vm.backup_enabled == false ? null : (
          (vm.backup_enabled == true || var.vm_backup_defaults.enabled) ? {
            storage      = var.vm_backup_defaults.storage
            schedule     = var.vm_backup_defaults.schedule
            keep_daily   = var.vm_backup_defaults.keep_daily
            keep_weekly  = var.vm_backup_defaults.keep_weekly
            keep_monthly = var.vm_backup_defaults.keep_monthly
            mode         = var.vm_backup_defaults.mode
            compress     = var.vm_backup_defaults.compress
          } : null
        )
      )
    )
  }

  # Passwords are hashed (SHA-512 crypt) via a deterministic per-VM salt so the
  # cloud-init snippet carries ONLY the hash, never the plaintext. Empty
  # password => empty hash. See `data.external.*_password` below.
  vm_admin_password_hash = {
    for name, vm in var.vms : name => try(data.external.admin_password[name].result.hash, "")
  }
  vm_root_password_hash = {
    for name, vm in var.vms : name => try(data.external.root_password[name].result.hash, "")
  }

  # cloud-init user-data is rendered per OS family. It carries the full
  # first-boot customization that used to be baked into the PVE template
  # (timezone, mirror, packages, qemu-guest-agent, machine-id) plus the
  # users/keys/sshd-hardening that Terraform always injected.
  # Rendered base cloud-init user-data (one per OS family; "" for os = "none").
  user_data_base = {
    for name, admin in local.vm_admin : name => (
      local.vm_os[name] == "none" ? "" : templatefile(
        "${path.module}/user_data/${local.vm_os[name]}.yaml.tftpl",
        {
          hostname                = name
          timezone                = var.timezone
          ntp_servers             = var.ntp_servers
          mirror_root             = local.vm_package_mirror[name]
          docker_registry_mirrors = var.vm_mirrors.docker_registry
          github_mirror           = trimsuffix(var.vm_mirrors.github, "/")
          rhel_mirror_root        = local.package_mirror["rhel"]
          rhel_mirror_roots       = {}
          freebsd_pkg_mirror      = local.package_mirror["freebsd"] == "" ? "" : "${local.package_mirror["freebsd"]}/freebsd-pkg"
          packages                = local.vm_packages[name]
          admin_user              = admin.admin_user
          admin_password          = admin.admin_password
          admin_uid               = admin.admin_uid
          admin_gid               = admin.admin_gid
          admin_password_hash     = local.vm_admin_password_hash[name]
          admin_groups            = join(", ", admin.admin_groups)
          admin_groups_json       = jsonencode(admin.admin_groups)
          shell                   = admin.shell
          root_password           = local.vm_root[name].root_password
          root_password_hash      = local.vm_root_password_hash[name]
          admin_ssh_key           = local.vm_ssh_pubkey[name]
          root_ssh_key            = local.vm_root_key[name]
          root_login_allowed      = local.vm_root_login_allowed[name]
          permit_root_login       = local.vm_permit_root_login[name]
          hardening               = local.vm_has_key[name] && local.vm_harden[name]
          node_exporter           = local.vm_node_exporter[name]
          extra_runcmd_yaml       = local.vm_extra_runcmd_yaml[name]
          swap_runcmd_yaml        = local.vm_swap_runcmd_yaml[name]
          upgrade_runcmd_yaml     = local.vm_upgrade_runcmd_yaml[name]
        }
      )
    )
  }

  # Resolve `vm_mirrors.package` (mirror_sites KEYS) into base URLs. One entry
  # per package manager; "" => that manager keeps its official repositories.
  # An unknown site key fails here at plan time (index error lists the valid keys).
  package_mirror = {
    for k, v in var.vm_mirrors.package : k => v == "" ? "" : trimsuffix(var.mirror_sites[v], "/")
  }
  # OS family -> package manager.
  family_package_manager = {
    debian  = "apt"
    kali    = "apt"
    rhel    = "rhel"
    suse    = "suse"
    arch    = "pacman"
    freebsd = "freebsd"
  }
  # Per-VM package mirror root ("" for families without a package manager).
  vm_package_mirror = {
    for name, vm in var.vms : name => (
      lookup(local.family_package_manager, local.vm_os[name], "") == ""
      ? ""
      : local.package_mirror[lookup(local.family_package_manager, local.vm_os[name], "")]
    )
  }

  # Per-VM extra first-boot commands (`vms.<name>.extra_runcmd`, user-maintained —
  # e.g. GPU driver setup). Appended to the BASE template's runcmd inside the SAME
  # cloud-config document — NOT as separate MIME parts (cloud-init's cross-document
  # merge treats `runcmd` as last-wins and would drop the base's).
  vm_extra_runcmd = {
    for name, vm in var.vms : name => try(vm.extra_runcmd, [])
  }

  # Render those commands as YAML block-scalar list items, indented to sit under
  # the base template's `runcmd:` (2 spaces for `-`, 4 for the body).
  #
  # cloud-init concatenates ALL runcmd items into ONE script, so a bare `set -e`
  # (or `exit`) inside a user command would abort every later item. Each entry is
  # therefore wrapped in a SUBSHELL so its `set -e`/`exit` are scoped, and a
  # failure is recorded (marker + stderr) instead of aborting the rest. The base
  # templates append a final sentinel that fails the runcmd if the marker exists.
  vm_extra_runcmd_wrapped = {
    for name, cmds in local.vm_extra_runcmd : name => [
      for c in cmds : "(\n${c}\n) || { echo \"[extra_runcmd:${name}] a step failed; continuing\" >&2; touch /run/proxmox-iac-runcmd.failed; }"
    ]
  }
  vm_extra_runcmd_yaml = {
    for name, cmds in local.vm_extra_runcmd_wrapped : name => join("\n", [
      for c in cmds : "  - |\n${join("\n", [for line in split("\n", chomp(c)) : "    ${line}"])}"
    ])
  }

  # --- Guest OS upgrade policy -------------------------------------------------
  # `off` installs nothing; `notify` writes node-exporter metrics only;
  # `upgrade`/`upgrade-reboot` also auto-apply SECURITY updates (blacklist
  # excluded, never reboot) and `upgrade-reboot` reboots when required. Rendered
  # as a single failure-isolated runcmd item (same pattern as extra_runcmd). The
  # script is selected per OS family; nixos is declarative (baked into the image).
  vm_upgrade_policy = {
    for name, vm in var.vms : name => (
      vm.upgrade_policy != null ? vm.upgrade_policy : var.vm_defaults.upgrade_policy
    )
  }
  vm_upgrade_blacklist = {
    for name, vm in var.vms : name => (
      vm.upgrade_blacklist != null ? vm.upgrade_blacklist : var.vm_defaults.upgrade_blacklist
    )
  }
  vm_upgrade_blacklist_regex = {
    for name, l in local.vm_upgrade_blacklist : name => join("|", l)
  }
  vm_upgrade_time = {
    for name, vm in var.vms : name => (
      vm.upgrade_time != null ? vm.upgrade_time : var.vm_defaults.upgrade_time
    )
  }
  # OS family -> cloud-init upgrade script basename ("" => no cloud-init script;
  # nixos is declarative and none/windows are rejected by validation).
  upgrade_script_os = {
    debian  = "apt"
    kali    = "apt"
    rhel    = "rpm"
    suse    = "zypper"
    arch    = "pacman"
    freebsd = "freebsd"
  }
  vm_upgrade_script_os = {
    for name, vm in var.vms : name => try(local.upgrade_script_os[local.vm_os[name]], "")
  }
  vm_upgrade_script = {
    for name, admin in local.vm_admin : name => (
      local.vm_upgrade_policy[name] == "off" || local.vm_upgrade_script_os[name] == ""
      ? ""
      : templatefile("${path.module}/user_data/update/${local.vm_upgrade_script_os[name]}.sh.tftpl", {
        policy          = local.vm_upgrade_policy[name]
        apply           = contains(["upgrade", "upgrade-reboot"], local.vm_upgrade_policy[name])
        reboot          = local.vm_upgrade_policy[name] == "upgrade-reboot"
        time            = local.vm_upgrade_time[name]
        hour            = split(":", local.vm_upgrade_time[name])[0]
        minute          = split(":", local.vm_upgrade_time[name])[1]
        blacklist       = local.vm_upgrade_blacklist[name]
        blacklist_regex = local.vm_upgrade_blacklist_regex[name]
      })
    )
  }
  vm_upgrade_runcmd_yaml = {
    for name, script in local.vm_upgrade_script : name => (
      script == "" ? "" : "  - |\n${join("\n", [
        for line in split("\n", chomp("(\n${script}\n) || { echo \"[upgrade:${name}] setup failed; continuing\" >&2; touch /run/proxmox-iac-runcmd.failed; }")) : "    ${line}"
      ])}"
    )
  }

  # --- Guest swap (swap_size_gb) ------------------------------------------------
  # A /swapfile created at first boot by a per-family shell script (cloud-init
  # runcmd / FreeBSD nuageinit); NixOS is declarative via the generated bridge
  # (see ansible/nix-flake). 0 => disabled. none/windows are rejected by
  # validation. Rendered as a single failure-isolated runcmd item, like
  # extra_runcmd / the upgrade script.
  vm_swap_gb = {
    for name, vm in var.vms : name => (
      vm.swap_size_gb != null ? vm.swap_size_gb : var.vm_defaults.swap_size_gb
    )
  }
  swap_script_flavour = {
    debian  = "posix"
    kali    = "posix"
    rhel    = "posix"
    suse    = "posix"
    arch    = "posix"
    freebsd = "freebsd"
  }
  vm_swap_script = {
    for name in keys(var.vms) : name => (
      local.vm_swap_gb[name] > 0 && try(local.swap_script_flavour[local.vm_os[name]], "") != ""
      ? templatefile(
        "${path.module}/user_data/swap/${local.swap_script_flavour[local.vm_os[name]]}.sh.tftpl",
        {
          size_gb = local.vm_swap_gb[name]
          size_mb = local.vm_swap_gb[name] * 1024
        }
      )
      : ""
    )
  }
  vm_swap_runcmd_yaml = {
    for name, script in local.vm_swap_script : name => (
      script == "" ? "" : "  - |\n${join("\n", [
        for line in split("\n", chomp("(\n${script}\n) || { echo \"[swap:${name}] swapfile setup failed; continuing\" >&2; touch /run/proxmox-iac-runcmd.failed; }")) : "    ${line}"
      ])}"
    )
  }

  # Final user-data = the single base document (with the extra runcmd appended).
  user_data = {
    for name, admin in local.vm_admin : name => local.user_data_base[name]
  }
}

# --- Key/credential warnings (non-fatal) --------------------------------------
# Each identity uses ONLY the key the operator explicitly configured for it (no
# admin -> root fallback). When sshd hardening (key-only login) is enabled but a
# configured identity has no key, the key is ignored AND we surface a check
# warning so the operator knows that login path will be unreachable. Check
# failures do not block plan/apply.
check "explicit_ssh_keys" {
  assert {
    condition = alltrue([
      for name, vm in var.vms :
      !local.vm_harden[name] || local.vm_os[name] == "none" || local.vm_admin[name].admin_user == "" || local.vm_ssh_pubkey[name] != ""
    ])
    error_message = "sshd hardening (key-only login) is enabled, but a VM configures an admin user without `admin_ssh_pubkey_file`. No key is installed (there is no fallback) and password logins are disabled — that admin user will be unreachable over SSH."
  }
  assert {
    condition = alltrue([
      for name, vm in var.vms :
      !local.vm_harden[name] || local.vm_os[name] == "none" || !local.vm_root_login_allowed[name] || local.vm_root_key[name] != ""
    ])
    error_message = "sshd hardening (key-only login) is enabled with root SSH allowed, but a VM has no `root_ssh_pubkey_file`. Root gets no authorized key (no fallback to the admin key); root stays console/sudo only."
  }
}

# --- Passthrough exclusivity (non-fatal) -------------------------------------
# A PCI/USB device (or its whole IOMMU group) can belong to only one running VM
# at a time — VFIO is single-owner. A duplicate claim does not block plan (it is
# a `check`, not a precondition) because assigning the same device to two VMs is
# sometimes used as a "time-share" (only one runs at a time). But if both VMs
# run, the second FAILS to start. Consider not doing this (see docs/runbooks.md):
#   * GPU: SR-IOV Virtual Functions / vGPU, or run the workload in one VM.
#   * NIC: SR-IOV VFs.
#   * storage: export over the network (NFS/iSCSI) instead of sharing the HBA.
check "passthrough_single_owner" {
  assert {
    condition     = length(local.passthrough_claim_dupes) == 0
    error_message = "These passthrough mappings are claimed by more than one VM on this node: ${join(", ", local.passthrough_claim_dupes)}. A physical PCI/USB device can only be owned by ONE running VM (VFIO single-owner); the second VM will fail to start. If this is an intentional time-share (only one runs at a time) it is acceptable. Otherwise use SR-IOV/vGPU or redesign."
  }
}

# --- Password hashing (snippet stores only the SHA-512 crypt hash) ------------
# Runs on the control node (needs python3 + openssl). The per-VM salt is derived
# from the VM name, so the hash is stable across plans.
data "external" "admin_password" {
  # for_each keys must not derive from sensitive values, so key on the VM map
  for_each = var.vms

  program = ["python3", "${path.module}/scripts/hash_password.py"]
  query = {
    password = local.vm_admin[each.key].admin_password
    salt     = substr(sha256(each.key), 0, 16)
  }
}

data "external" "root_password" {
  for_each = var.vms

  program = ["python3", "${path.module}/scripts/hash_password.py"]
  query = {
    password = local.vm_root[each.key].root_password
    salt     = substr(sha256(each.key), 0, 16)
  }
}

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
    var.image_storage_id,
    join(",", sort(local.used_images)),
  ]

  provisioner "local-exec" {
    interpreter = ["bash", "-c"]
    command     = <<-EOT
      set -euo pipefail
      ssh_opts="-o BatchMode=yes -o ConnectTimeout=8 -o StrictHostKeyChecking=accept-new"
      storage_json=$(ssh $ssh_opts ${var.ssh_user}@${var.node.host} \
        "sudo -n pvesh get /storage/${var.image_storage_id} --output-format json")
      %{if local.needs_import}
      printf '%s' "$storage_json" | grep -q 'import' \
        || { echo "ERROR: storage '${var.image_storage_id}' has no 'import' content — enable it (Datacenter > Storage)." >&2; exit 1; }
      %{endif}
      %{if local.needs_prepare}
      ssh $ssh_opts ${var.ssh_user}@${var.node.host} "command -v qemu-img >/dev/null" \
        || { echo "ERROR: qemu-img missing on ${var.node.host} (needed to prepare images)." >&2; exit 1; }
      printf '%s' "$storage_json" | grep -q '"path"' \
        || { echo "ERROR: storage '${var.image_storage_id}' is not a directory storage (iso preparation needs a path)." >&2; exit 1; }
      %{endif}
      %{if local.needs_prebuilt}
      printf '%s' "$storage_json" | grep -q '"path"' \
        || { echo "ERROR: storage '${var.image_storage_id}' is not a directory storage (prebuilt images need a path)." >&2; exit 1; }
      iso_root=$(printf '%s' "$storage_json" | python3 -c 'import sys,json;print(json.load(sys.stdin)["path"])')
      %{for k, img in local.prebuilt_images}
      ssh $ssh_opts ${var.ssh_user}@${var.node.host} "test -f \"$iso_root/template/iso/${img.file_name}\"" \
        || { echo "ERROR: prebuilt image for '${k}' not found: <${var.image_storage_id}>:iso/${img.file_name} (expected at $iso_root/template/iso/${img.file_name} on ${var.node_hostname})." >&2; \
             echo "       Place the installed disk there as '<name>.img' (content may be qcow2/raw/vhdx/vmdk; auto-detected). Only ARCHIVES need a prepare mode + url: \"xz\" (.qcow2.xz) or \"tar-qcow2\" (.tar.xz)." >&2; \
             echo "       For a per-VM NixOS image (key 'nixos-<vm>'), build it with 'make nixos-images' (generated bridge), or use image = \"nixos-generic\" for the shared fallback." >&2; exit 1; }
      %{endfor}
      %{endif}
      echo "image precheck OK on ${var.node_hostname}"
    EOT
  }
}

# --- Image downloads ----------------------------------------------------------

resource "proxmox_virtual_environment_download_file" "image_import" {
  for_each = local.import_images

  content_type   = "import"
  datastore_id   = var.image_storage_id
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
      iso_root=$(ssh $ssh_opts ${var.ssh_user}@${var.node.host} \
        "sudo -n pvesh get /storage/${var.image_storage_id} --output-format json" \
        | python3 -c 'import sys,json;print(json.load(sys.stdin)["path"])')
      iso_dir="$iso_root/template/iso"
      ssh $ssh_opts ${var.ssh_user}@${var.node.host} \
        "sudo -n bash -c 'set -e; cd \"$iso_dir\"; \
         rm -f \"${each.value.file_name}\" \"${each.value.archive_name}\" disk.raw disk.qcow2; \
         curl -fL --retry 3 --retry-delay 5 --connect-timeout 15 -o \"${each.value.archive_name}\" \"${local.image_url[each.key]}\"; \
         %{if try(each.value.checksum, "") != ""}echo ${each.value.checksum}  ${each.value.archive_name} | sha256sum -c -; %{endif}\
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

  depends_on = [proxmox_virtual_environment_download_file.image_import]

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
      dir=$(ssh $ssh_opts ${var.ssh_user}@${var.node.host} \
        "sudo -n pvesh get /storage/${var.image_storage_id} --output-format json" \
        | python3 -c 'import sys,json;print(json.load(sys.stdin)["path"])')
      printf '%s  %s\n' '${each.value.checksum}' "$dir/import/${each.value.file_name}" \
        | ssh $ssh_opts ${var.ssh_user}@${var.node.host} "sudo -n sha256sum -c -"
      echo "verified ${each.value.file_name} (sha256) on ${var.node_hostname}"
    EOT
  }
}

# --- Cloud-init snippets ------------------------------------------------------

resource "proxmox_virtual_environment_file" "user_data" {
  for_each = { for name, vm in var.vms : name => vm if local.vm_os[name] != "none" }

  content_type = "snippets"
  datastore_id = var.snippet_storage_id
  node_name    = var.node_hostname

  source_raw {
    file_name = "${each.key}-user-data.yaml"
    data      = local.user_data[each.key]
  }
}

# FreeBSD 15.1 uses nuageinit, which only understands cloud-init network-config
# v2 (`ethernets`); PVE emits v1, which makes nuageinit crash and skip
# timezone/write_files/runcmd. Supply a v2 config per FreeBSD VM.
resource "proxmox_virtual_environment_file" "freebsd_network" {
  for_each = { for name, vm in var.vms : name => vm if local.vm_os[name] == "freebsd" }

  content_type = "snippets"
  datastore_id = var.snippet_storage_id
  node_name    = var.node_hostname

  source_raw {
    file_name = "${each.key}-network-config.yaml"
    data = yamlencode({
      version = 2
      ethernets = {
        vtnet0 = {
          dhcp4     = each.value.ip_cidr == ""
          addresses = each.value.ip_cidr != "" ? [each.value.ip_cidr] : []
          gateway4  = each.value.gateway
          nameservers = {
            addresses = local.vm_dns[each.key].servers
            search    = [local.vm_dns[each.key].domain]
          }
        }
      }
    })
  }
}

# --- Per-VM VM resource -------------------------------------------------------

resource "proxmox_virtual_environment_vm" "this" {
  for_each = var.vms

  depends_on = [
    terraform_data.image_precheck,
    terraform_data.image_prepare,
    proxmox_virtual_environment_file.user_data,
    proxmox_virtual_environment_file.freebsd_network,
  ]

  name            = each.key
  node_name       = var.node_hostname
  vm_id           = each.value.vm_id
  tags            = concat(["vm_base"], each.value.tags)
  on_boot         = each.value.on_boot
  started         = each.value.started
  bios            = each.value.bios
  machine         = each.value.machine_type
  scsi_hardware   = each.value.scsihw
  stop_on_destroy = !each.value.agent_enabled

  # `ignore_changes` must be a STATIC list (Terraform rejects conditionals here),
  # so it is applied to every VM — but it only has an effect for WINDOWS guests:
  # PVE pins their machine type to a versioned string (pc-q35-<ver>+pveN) and
  # PERSISTS it in the VM config, so the read-back value differs from our
  # requested "q35" (perpetual in-place diff otherwise). Linux/other guests keep
  # "q35" (their runtime "+pveN" resolution is NOT stored), so this is a no-op
  # for them and does not mask real machine drift.
  # See docs/runbooks.md -> "Terraform state & drift".
  lifecycle {
    ignore_changes = [machine]

    # `passthrough` entries must reference a mapping that exists in the table
    # Ansible generated (terraform/passthrough.auto.tfvars.json) ...
    precondition {
      condition = alltrue([
        for p in each.value.passthrough :
        p.kind == "usb"
        ? contains(keys(var.usb_mappings), p.name)
        : contains(keys(var.pci_mappings), p.name)
      ])
      error_message = "vms.<name>.passthrough references a mapping name that does not exist in the generated PVE resource-mapping tables. Run `make pve --tags passthrough` (or `--tags terraform_bridge`) to refresh terraform/passthrough.auto.tfvars.json, or fix the name."
    }

    # ... and that mapping must belong to THIS VM's node.
    precondition {
      condition = alltrue([
        for p in each.value.passthrough :
        (p.kind == "usb"
          ? try(var.usb_mappings[p.name].node, "")
        : try(var.pci_mappings[p.name].node, "")) == var.node_hostname
      ])
      error_message = "vms.<name>.passthrough references a PVE resource mapping that belongs to a DIFFERENT node than the VM. Place the VM on that node or choose a mapping registered on this node."
    }
  }

  operating_system {
    type = local.vm_ostype[each.key]
  }

  cpu {
    cores   = each.value.cores
    sockets = 1
    type    = each.value.cpu_type
  }

  memory {
    dedicated = each.value.memory_mb
  }

  disk {
    datastore_id = local.vm_storage[each.key]
    # method "import": uncompressed image downloaded as import content.
    import_from = local.vm_image[each.key].method == "import" ? proxmox_virtual_environment_download_file.image_import[local.vm_image_key[each.key]].id : null
    # method "iso": prepared/prebuilt disk on an iso-content storage.
    file_id   = local.vm_image[each.key].method == "iso" ? "${var.image_storage_id}:iso/${local.vm_image[each.key].file_name}" : null
    interface = "scsi0"
    size      = each.value.disk_size_gb
    discard   = each.value.disk_discard ? "on" : "off"
    iothread  = each.value.disk_iothread
    ssd       = each.value.disk_ssd
  }

  # UEFI firmware ("ovmf") needs an EFI vars disk; created automatically.
  # `pre_enrolled_keys` enables Secure Boot, driven by the opt-in per-VM
  # `secure_boot` knob (OFF unless explicitly set), so unsigned UEFI bootloaders
  # (TrueNAS, openwrt, ...) are not rejected by the firmware.
  dynamic "efi_disk" {
    for_each = each.value.bios == "ovmf" ? [1] : []
    content {
      datastore_id      = local.vm_storage[each.key]
      file_format       = "raw"
      type              = "4m"
      pre_enrolled_keys = local.vm_secure_boot[each.key]
    }
  }

  # Optional TPM 2.0 state device (Windows 11). Version can only be set at
  # creation time, so changing `tpm` forces a replacement (documented).
  dynamic "tpm_state" {
    for_each = each.value.tpm ? [1] : []
    content {
      datastore_id = local.vm_storage[each.key]
      version      = "v2.0"
    }
  }

  # PCI(e) passthrough: raw `hostpci` entries + name-resolved `passthrough`
  # entries (kind="pci"), both collapsed into hostpci0..N. The host must already
  # bind each device to vfio-pci (pve role passthrough slice).
  dynamic "hostpci" {
    for_each = local.vm_hostpci[each.key]
    content {
      device  = hostpci.value.device
      id      = hostpci.value.id
      mapping = hostpci.value.mapping
      pcie    = hostpci.value.pcie
      xvga    = hostpci.value.xvga
      rombar  = hostpci.value.rombar
    }
  }

  # USB passthrough by mapping name (kind="usb").
  dynamic "usb" {
    for_each = local.vm_usb[each.key]
    content {
      mapping = usb.value.mapping
      usb3    = usb.value.usb3
    }
  }

  network_device {
    bridge  = each.value.bridge
    vlan_id = each.value.vlan_id
    model   = each.value.nic_model
  }

  # No cloud-init at all for os="none" (TrueNAS/OpenWrt): no drive, no user-data.
  dynamic "initialization" {
    for_each = local.vm_os[each.key] == "none" ? [] : [1]
    content {
      # FreeBSD gets a v2 network-config; everyone else uses inline ip/dns.
      dynamic "ip_config" {
        for_each = local.vm_os[each.key] == "freebsd" ? [] : [1]
        content {
          ipv4 {
            # Empty ip_cidr => DHCP (no static gateway).
            address = each.value.ip_cidr != "" ? each.value.ip_cidr : "dhcp"
            gateway = each.value.ip_cidr != "" ? each.value.gateway : null
          }
        }
      }
      dynamic "dns" {
        for_each = local.vm_os[each.key] == "freebsd" ? [] : [1]
        content {
          domain  = local.vm_dns[each.key].domain
          servers = local.vm_dns[each.key].servers
        }
      }
      user_data_file_id    = "${var.snippet_storage_id}:snippets/${each.key}-user-data.yaml"
      network_data_file_id = local.vm_os[each.key] == "freebsd" ? "${var.snippet_storage_id}:snippets/${each.key}-network-config.yaml" : null
    }
  }

  vga {
    type = local.vm_vga[each.key]
  }

  dynamic "serial_device" {
    for_each = local.vm_console[each.key].xtermjs ? [1] : []
    content {
      device = "socket"
    }
  }

  dynamic "audio_device" {
    for_each = local.vm_console[each.key].spice ? [1] : []
    content {
      device  = "ich9-intel-hda"
      driver  = "spice"
      enabled = true
    }
  }

  agent {
    enabled = each.value.agent_enabled
  }

  startup {
    order = each.value.startup_order
  }
}

# --- Per-VM backup jobs (one proxmox_backup_job per VM that declares backup) --

resource "proxmox_backup_job" "this" {
  # Effective config (explicit `backup` block > backup_enabled > fleet default).
  for_each = { for name, cfg in local.vm_backup : name => cfg if cfg != null }

  id       = "${each.key}-backup"
  schedule = each.value.schedule
  storage  = each.value.storage
  vmid     = [proxmox_virtual_environment_vm.this[each.key].vm_id]

  mode     = each.value.mode
  compress = each.value.compress
  prune_backups = {
    keep-daily   = tostring(each.value.keep_daily)
    keep-weekly  = tostring(each.value.keep_weekly)
    keep-monthly = tostring(each.value.keep_monthly)
  }
}

# PVE RBAC is owned entirely by Ansible (day-0 `rbac` slice): the terraform@pve
# bootstrap token AND the operator <host_ssh_identities.admin.user>@pam identity. Terraform only
# consumes the token (api_token) to manage VMs/snippets/backups — it does NOT
# create users/ACLs/tokens, so there is no import/self-reference problem.
