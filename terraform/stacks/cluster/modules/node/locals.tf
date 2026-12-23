locals {
  # Fixed (not operator-configurable) SSH user for on-host image preparation:
  # the shared 'iac' automation account, key-only with NOPASSWD sudo; never root.
  ssh_user = "iac"

  # Effective per-VM credentials: per-VM override > shared default. `null`
  # means "unset"; an explicit "" / [] is honored as an override (note:
  # coalesce() would skip "" and would error when every argument is empty, so
  # use explicit null checks here).
  vm_admin = {
    for name, vm in var.vms : name => {
      admin_user            = try(vm.users.admin.username, null) != null ? vm.users.admin.username : var.vm_defaults.users.admin.username
      admin_password        = sensitive(try(vm.users.admin.password, null) != null ? vm.users.admin.password : var.vm_defaults.users.admin.password)
      admin_groups          = local.vm_admin_groups[name]
      admin_uid             = try(vm.users.admin.uid, null) != null ? vm.users.admin.uid : var.vm_defaults.users.admin.uid
      admin_gid             = try(vm.users.admin.gid, null) != null ? vm.users.admin.gid : var.vm_defaults.users.admin.gid
      shell                 = local.vm_shell[name]
      admin_ssh_pubkey_file = try(vm.users.admin.ssh.public_key, null) != null ? vm.users.admin.ssh.public_key : var.vm_defaults.users.admin.ssh.public_key
    }
  }

  # Effective image selection per VM. A VM sets EITHER `image` (a `vm_images`
  # catalog key) OR the first-class `nixos` block. The `nixos` block selects a
  # DEDICATED per-VM NixOS image (`<name>.img`, iso/prepare=none) produced by
  # the generated bridge (a separate Ansible build) — no catalog entry needed.
  # `.img` (not `.qcow2`): PVE directory `iso` storage rejects `.qcow2` in a
  # `file_id`; the content format is auto-detected at import.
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

  # Per-family defaults (groups / shell / base packages). A per-VM
  # `users.admin.groups` / `users.admin.shell` override or the shared
  # `users.admin.*` default wins.
  os_family = {
    debian = {
      groups   = ["sudo"]
      shell    = "/bin/bash"
      packages = ["sudo", "qemu-guest-agent", "wget", "curl", "vim", "htop", "rsync", "ca-certificates"]
    }
    rhel = {
      groups   = ["wheel"]
      shell    = "/bin/bash"
      packages = ["epel-release", "sudo", "qemu-guest-agent", "wget", "curl", "vim-enhanced", "htop", "rsync", "ca-certificates", "podman", "podman-compose", "buildah"]
    }
    suse = {
      groups   = ["wheel"]
      shell    = "/bin/bash"
      packages = ["sudo", "qemu-guest-agent", "wget", "curl", "vim", "htop", "rsync", "ca-certificates"]
    }
    arch = {
      groups   = ["wheel"]
      shell    = "/bin/bash"
      packages = ["sudo", "qemu-guest-agent", "wget", "curl", "vim", "htop", "rsync", "ca-certificates"]
    }
    kali = {
      groups   = ["sudo"]
      shell    = "/bin/bash"
      packages = ["sudo", "qemu-guest-agent", "wget", "curl", "vim", "htop", "rsync", "ca-certificates"]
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
      # Declarative packages live in the flake (ansible/nix-flake); the image
      # bakes the base tools.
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
      try(vm.users.admin.groups, null) != null
      ? vm.users.admin.groups
      : (var.vm_defaults.users.admin.groups != null ? var.vm_defaults.users.admin.groups : local.os_family[local.vm_os[name]].groups)
    )
  }
  vm_shell = {
    for name, vm in var.vms : name => (
      try(vm.users.admin.shell, null) != null
      ? vm.users.admin.shell
      : (var.vm_defaults.users.admin.shell != null ? var.vm_defaults.users.admin.shell : local.os_family[local.vm_os[name]].shell)
    )
  }
  vm_packages = {
    for name, vm in var.vms : name => (
      vm.packages != null
      ? vm.packages
      : local.os_family[local.vm_os[name]].packages
    )
  }

  # Effective guest-wide defaults per VM: per-VM override > vm_defaults.
  vm_timezone = {
    for name, vm in var.vms : name => vm.timezone != null ? vm.timezone : var.vm_defaults.timezone
  }
  vm_ntp_servers = {
    for name, vm in var.vms : name => vm.ntp_servers != null ? vm.ntp_servers : var.vm_defaults.ntp_servers
  }
  vm_mirrors = {
    for name, vm in var.vms : name => {
      package = {
        apt     = try(vm.vm_mirrors.package.apt, null) != null ? vm.vm_mirrors.package.apt : var.vm_defaults.vm_mirrors.package.apt
        pacman  = try(vm.vm_mirrors.package.pacman, null) != null ? vm.vm_mirrors.package.pacman : var.vm_defaults.vm_mirrors.package.pacman
        suse    = try(vm.vm_mirrors.package.suse, null) != null ? vm.vm_mirrors.package.suse : var.vm_defaults.vm_mirrors.package.suse
        rhel    = try(vm.vm_mirrors.package.rhel, null) != null ? vm.vm_mirrors.package.rhel : var.vm_defaults.vm_mirrors.package.rhel
        freebsd = try(vm.vm_mirrors.package.freebsd, null) != null ? vm.vm_mirrors.package.freebsd : var.vm_defaults.vm_mirrors.package.freebsd
      }
      docker_registry = try(vm.vm_mirrors.docker_registry, null) != null ? vm.vm_mirrors.docker_registry : var.vm_defaults.vm_mirrors.docker_registry
      github          = try(vm.vm_mirrors.github, null) != null ? vm.vm_mirrors.github : var.vm_defaults.vm_mirrors.github
    }
  }

  # Resolve the public-key file to its contents (empty => no key on the VM).
  # `users.admin.ssh.public_key` is the ADMIN user's key (root has
  # `users.root.ssh.public_key`).
  vm_ssh_pubkey = {
    for name, admin in local.vm_admin : name => admin.admin_ssh_pubkey_file != "" ? trimspace(file(admin.admin_ssh_pubkey_file)) : ""
  }

  # Effective root identity per VM: per-VM `users.root`
  # > vm_defaults.users.root > "" (NO fallback to the admin key). Each identity
  # only uses the key the operator explicitly gave it; a missing key is simply
  # not installed (and warned about below).
  vm_root = {
    for name, vm in var.vms : name => {
      root_password = sensitive(try(vm.users.root.password, null) != null ? vm.users.root.password : var.vm_defaults.users.root.password)
      root_ssh_pubkey_file = (
        try(vm.users.root.ssh.public_key, null) != null
        ? vm.users.root.ssh.public_key
        : var.vm_defaults.users.root.ssh.public_key
      )
    }
  }

  vm_root_ssh_pubkey = {
    for name, root in local.vm_root : name => root.root_ssh_pubkey_file != "" ? trimspace(file(root.root_ssh_pubkey_file)) : ""
  }

  # Effective sshd policy per VM: per-VM override > vm_defaults.sshd default.
  vm_sshd = {
    for name, vm in var.vms : name => {
      PermitRootLogin              = coalesce(try(vm.sshd.PermitRootLogin, null), var.vm_defaults.sshd.PermitRootLogin, "prohibit-password")
      PasswordAuthentication       = coalesce(try(vm.sshd.PasswordAuthentication, null), var.vm_defaults.sshd.PasswordAuthentication, "no")
      KbdInteractiveAuthentication = coalesce(try(vm.sshd.KbdInteractiveAuthentication, null), var.vm_defaults.sshd.KbdInteractiveAuthentication, "no")
    }
  }
  # Effective root SSH login policy per VM (yes | prohibit-password | no).
  vm_permit_root_login = {
    for name, policy in local.vm_sshd : name => policy.PermitRootLogin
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

  # A VM gets the sshd policy only when it has at least one authorized key
  # (admin or root); otherwise it would lock everyone out.
  vm_has_key = {
    for name, admin in local.vm_admin : name => local.vm_ssh_pubkey[name] != "" || local.vm_root_key[name] != ""
  }

  # Effective node-exporter toggle per VM: per-VM override > fleet default >
  # true. false => the cloud-init templates omit the install/enable block
  # entirely (no package, no service). NixOS ignores this (declarative image).
  vm_node_exporter = {
    for name, vm in var.vms : name => coalesce(vm.node_exporter, var.vm_defaults.node_exporter, true)
  }

  # Raw PVE `ipconfig0`: static IP with prefix or "" for DHCP (`ip = "dhcp"`
  # and an omitted object are both DHCP).
  vm_ipconfig = {
    for name, vm in var.vms : name => {
      ip = (trimspace(vm.ipconfig0.ip) == "" || trimspace(vm.ipconfig0.ip) == "dhcp") ? "" : trimspace(vm.ipconfig0.ip)
      gw = trimspace(vm.ipconfig0.gw)
    }
  }

  # The VM's static address without the prefix mask ("" for DHCP): the cloud-init
  # snippets pin node_exporter's single listen address to it.
  vm_ip = {
    for name, cfg in local.vm_ipconfig : name => (cfg.ip == "" ? "" : split("/", cfg.ip)[0])
  }

  # Effective raw PVE nameserver / searchdomain per VM: per-VM override >
  # vm_defaults > built-in default. `nameserver` is a space-separated list.
  vm_dns = {
    for name, vm in var.vms : name => {
      domain = vm.searchdomain != null ? vm.searchdomain : var.vm_defaults.searchdomain
      servers = [
        for s in split(" ", trimspace(vm.nameserver != null ? vm.nameserver : var.vm_defaults.nameserver)) : s
        if s != ""
      ]
    }
  }

  # Effective boot-disk (raw PVE `scsi0`) per VM: storage falls back to this
  # node's raw PVE `storage` id (required; no default is applied).
  vm_disk = {
    for name, vm in var.vms : name => {
      storage  = vm.scsi0.storage != "" ? vm.scsi0.storage : var.node.storage
      size     = vm.scsi0.size
      discard  = vm.scsi0.discard
      iothread = vm.scsi0.iothread
      ssd      = vm.scsi0.ssd
    }
  }
  vm_storage = {
    for name, disk in local.vm_disk : name => disk.storage
  }

  # Effective raw PVE display/serial fields: per-VM override > vm_defaults >
  # family default. `vga` = std (noVNC) | qxl (SPICE). `serial0` = "socket"
  # enables xterm.js; "" disables. Unset serial0 defaults to "socket" for OS
  # families with a serial console and "" for windows.
  vm_vga = {
    for name, vm in var.vms : name => coalesce(vm.vga, var.vm_defaults.vga, "std")
  }
  vm_serial = {
    for name, vm in var.vms : name => (
      vm.serial0 != null
      ? coalesce(vm.serial0, "")
      : (var.vm_defaults.serial0 != null
        ? coalesce(var.vm_defaults.serial0, "")
      : (local.vm_os[name] != "windows" ? "socket" : ""))
    )
  }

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

  vm_ostype = {
    for name, vm in var.vms : name => (
      vm.ostype != null ? vm.ostype : local.effective_images[local.vm_image_key[name]].ostype
    )
  }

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
      } if p.kind == "usb" && contains(keys(var.usb_mappings), p.name)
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
  backup_defaults_prune = var.vm_backup_defaults["prune-backups"] != null ? var.vm_backup_defaults["prune-backups"] : {}
  vm_backup = {
    for name, vm in var.vms : name => (
      vm.backup != null ? {
        storage      = vm.backup.storage
        schedule     = vm.backup.schedule
        keep_daily   = try(vm.backup["prune-backups"]["keep-daily"], 7)
        keep_weekly  = try(vm.backup["prune-backups"]["keep-weekly"], 4)
        keep_monthly = try(vm.backup["prune-backups"]["keep-monthly"], 3)
        mode         = vm.backup.mode
        compress     = vm.backup.compress
        } : (
        vm.backup_enabled == false ? null : (
          (vm.backup_enabled == true || var.vm_backup_defaults.enabled) ? {
            storage      = var.vm_backup_defaults.storage
            schedule     = var.vm_backup_defaults.schedule
            keep_daily   = try(local.backup_defaults_prune["keep-daily"], 7)
            keep_weekly  = try(local.backup_defaults_prune["keep-weekly"], 4)
            keep_monthly = try(local.backup_defaults_prune["keep-monthly"], 3)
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
  # first-boot customization (timezone, mirror, packages, qemu-guest-agent,
  # machine-id) plus the users/keys/sshd-hardening injected by Terraform.
  # Rendered base cloud-init user-data (one per OS family; "" for os = "none").
  user_data_base = {
    for name, admin in local.vm_admin : name => (
      local.vm_os[name] == "none" ? "" : templatefile(
        "${path.module}/user_data/${local.vm_os[name]}.yaml.tftpl",
        {
          hostname                       = name
          timezone                       = local.vm_timezone[name]
          ntp_servers                    = local.vm_ntp_servers[name]
          mirror_root                    = local.vm_package_mirror[name]
          docker_registry_mirrors        = local.vm_mirrors[name].docker_registry
          github_mirror                  = trimsuffix(local.vm_mirrors[name].github, "/")
          rhel_mirror_root               = trimsuffix(local.vm_mirrors[name].package.rhel, "/")
          rhel_mirror_roots              = {}
          freebsd_pkg_mirror             = local.vm_mirrors[name].package.freebsd == "" ? "" : "${trimsuffix(local.vm_mirrors[name].package.freebsd, "/")}/freebsd-pkg"
          packages                       = local.vm_packages[name]
          admin_user                     = admin.admin_user
          admin_password                 = admin.admin_password
          admin_uid                      = admin.admin_uid
          admin_gid                      = admin.admin_gid
          admin_password_hash            = local.vm_admin_password_hash[name]
          admin_groups                   = join(", ", admin.admin_groups)
          admin_groups_json              = jsonencode(admin.admin_groups)
          shell                          = admin.shell
          root_password                  = local.vm_root[name].root_password
          root_password_hash             = local.vm_root_password_hash[name]
          admin_ssh_key                  = local.vm_ssh_pubkey[name]
          root_ssh_key                   = local.vm_root_key[name]
          root_login_allowed             = local.vm_root_login_allowed[name]
          permit_root_login              = local.vm_permit_root_login[name]
          password_authentication        = local.vm_sshd[name].PasswordAuthentication
          kbd_interactive_authentication = local.vm_sshd[name].KbdInteractiveAuthentication
          hardening                      = local.vm_has_key[name]
          node_exporter                  = local.vm_node_exporter[name]
          # The pinned node_exporter listen address ("" on a DHCP VM: nothing to
          # pin, the distro default 0.0.0.0 stays).
          ip                  = local.vm_ip[name]
          extra_runcmd_yaml   = local.vm_extra_runcmd_yaml[name]
          swap_runcmd_yaml    = local.vm_swap_runcmd_yaml[name]
          upgrade_runcmd_yaml = local.vm_upgrade_runcmd_yaml[name]
        }
      )
    )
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
  # Per-VM package mirror base URL ("" => that manager keeps its official
  # repositories; "" for families without a package manager).
  vm_package_mirror = {
    for name, vm in var.vms : name => (
      contains(["debian", "kali"], local.vm_os[name]) ? trimsuffix(local.vm_mirrors[name].package.apt, "/") :
      local.vm_os[name] == "arch" ? trimsuffix(local.vm_mirrors[name].package.pacman, "/") :
      local.vm_os[name] == "rhel" ? trimsuffix(local.vm_mirrors[name].package.rhel, "/") :
      local.vm_os[name] == "suse" ? trimsuffix(local.vm_mirrors[name].package.suse, "/") :
      local.vm_os[name] == "freebsd" ? trimsuffix(local.vm_mirrors[name].package.freebsd, "/") :
      ""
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
# admin -> root fallback). When the guest sshd policy is active (the VM has at
# least one authorized key) but a configured identity has no key, we surface a
# check warning so the operator knows that login path will be unreachable.
# Check failures do not block plan/apply.
check "explicit_ssh_keys" {
  assert {
    condition = alltrue([
      for name, vm in var.vms :
      !local.vm_has_key[name] || local.vm_os[name] == "none" || local.vm_admin[name].admin_user == "" || local.vm_ssh_pubkey[name] != ""
    ])
    error_message = "The guest sshd policy is applied because the VM has an authorized key, but its admin user has no `users.admin.ssh.public_key`. No key is installed (there is no fallback) and password logins may be disabled — that admin user will be unreachable over SSH."
  }
  assert {
    condition = alltrue([
      for name, vm in var.vms :
      !local.vm_has_key[name] || local.vm_os[name] == "none" || !local.vm_root_login_allowed[name] || local.vm_root_key[name] != "" || local.vm_root[name].root_password != ""
    ])
    error_message = "The guest sshd policy allows root SSH login, but the VM has neither `users.root.ssh.public_key` nor `users.root.password`. Root gets no authorized credential (no fallback to the admin key); root stays console/sudo only."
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
