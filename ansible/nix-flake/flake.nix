# Minimal NixOS cloud-init VM template image, built with nixos-generators.
#
# This flake is the default source for the `nixos_templates` entry
# `nixos-generic` (see `nixos_templates` in host_vars/<host>/main.yml). The
# nixos_templates playbook builds the `nixosConfigurations.<attr>` output with
# `nixos-generators -f openstack` on a Nix-enabled build machine and imports the
# resulting qcow2 as a VM disk (no PVE template / clone).
#
# Outputs:
#   * `template`    - the SHARED fallback image (one image for every NixOS VM;
#                     selected on the Terraform side with image = "nixos-generic").
#   * `<vm-name>`   - one DEDICATED image per VM declared with the first-class
#                     `nixos` block in terraform/tfvars/terraform.tfvars. The list is a GENERATED
#                     bridge (Terraform -> Nix): `make nixos-sync` writes
#                     generated/vms.json (gitignored) from `terraform console`;
#                     absent => no per-VM images. `generated/vms.json` must be
#                     present at eval time, so the flake ref must be a LOCAL path
#                     (a git/URL ref cannot see the gitignored file).
#
# Conventions (same as the virt-customize pipeline):
# - NO users / passwords / sshd hardening here — the Terraform cloud-init
#   user-data injects those at VM creation.
# - The NixOS version follows the pinned nixpkgs input below
#   (nixos-unstable = latest); bump `system.stateVersion` to match the channel
#   you pin (e.g. "26.05").
#
# To customize the shared template, extend the module list of `template`; to
# customize a per-VM image, set `vms.<name>.nixos` in terraform/tfvars/terraform.tfvars.

{
  description = "NixOS cloud-init VM images (shared template + per-VM, openstack format)";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

  outputs = { self, nixpkgs }:
    let
      system = "x86_64-linux";

      # Base tools, matching the cloud-init package set the other OS families get.
      basePackages = pkgs: with pkgs; [ wget curl vim htop rsync cacert ];

      # Everything shared by the template and every per-VM image.
      baseModule = { lib, ... }: {
        system.stateVersion = "26.05";

        boot.kernelParams = lib.mkForce [
          "console=tty0"
          "console=ttyS0,115200n8"
          "panic=1"
          "boot.panic_on_fail"
          "nomodeset"
          # PVE's cloud-init network-config names the NIC `eth0` (same as the
          # Debian/RHEL images); disable systemd predictable names so the guest
          # NIC is eth0 and the injected static IP actually applies.
          "net.ifnames=0"
        ];
        systemd.services."serial-getty@ttyS0".enable = true;
        systemd.services."serial-getty@ttyS0".serviceConfig.Restart = "always";
        systemd.services."getty@tty1".enable = lib.mkForce true;
        systemd.services."getty@tty1".serviceConfig.Restart = "always";

        services.cloud-init.enable = true;
        # cloud-init's network stage is OFF by default in NixOS; enable it so the
        # PVE NoCloud network-config (static IP on eth0) is applied via
        # systemd-networkd. Without this the guest boots with no IP.
        services.cloud-init.network.enable = true;
        networking.usePredictableInterfaceNames = false;
        services.qemuGuest.enable = true;
        systemd.services.openstack-init.enable = false;

        boot.loader.grub.extraConfig = ''
          serial --unit=0 --speed=115200 --word=8 --parity=no --stop=1
          terminal_output console serial
          terminal_input console serial
        '';
      };

      # Container engine + CLI. nixpkgs' docker bundles the buildx/compose plugins
      # and wires DOCKER_CLI_PLUGIN_DIRS, so `docker compose` / `docker buildx`
      # work with no extra packages. `nixos.packages` adds extra nixpkgs
      # attribute names (top-level attributes, e.g. "git", "jq").
      vmModule = vm: { pkgs, lib, ... }: {
        virtualisation.docker.enable = vm.docker;
        # DHCP only when Terraform says the VM has no static IP+gateway (the
        # bridge's `dhcp`); a static VM must not get a second DHCP address on the
        # cloud-init-configured eth0. `or true` keeps a stale bridge working.
        networking.useDHCP = vm.dhcp or true;
        # prometheus-node-exporter, driven by the same Terraform toggle
        # (vms.<name>.node_exporter / vm_defaults.node_exporter). Baked into the
        # image: changing it needs `make nixos-images` (rebuild). `or
        # true` keeps a stale generated bridge (no node_exporter key) working.
        # The textfile collector dir mirrors the other families so the guest
        # upgrade-metrics script is scraped.
        services.prometheus.exporters.node = {
          enable = vm.node_exporter or true;
          # Bind ONE explicit address: the VM's static address from the Terraform
          # bridge (`ip`, derived from `ip_cidr`), so the exporter never answers on
          # 0.0.0.0. A VM with no static address (DHCP) has nothing to pin to and
          # keeps nixpkgs' 0.0.0.0 default — the bridge's `dhcp` key says which.
          listenAddress = if (vm.ip or "") != "" then vm.ip else "0.0.0.0";
          extraFlags = [ "--collector.textfile.directory=/var/lib/prometheus/node-exporter" ];
        };
        # Guest upgrade policy, fed from Terraform (vms.<name>.upgrade_policy /
        # upgrade_time via the generated bridge). `off`/`notify` do NOT enable
        # declarative auto-upgrade (notify is metrics-only); `upgrade` /
        # `upgrade-reboot` enable system.autoUpgrade (reboot only when asked).
        system.autoUpgrade = {
          enable = (vm.upgrade_policy or "off") == "upgrade" || (vm.upgrade_policy or "off") == "upgrade-reboot";
          allowReboot = (vm.upgrade_policy or "off") == "upgrade-reboot";
          dates = vm.upgrade_time or "03:00";
        };
        # Guest swap, fed from Terraform (vms.<name>.swap_size_gb /
        # vm_defaults.swap_size_gb via the generated bridge). Declarative: NixOS
        # creates and mounts /swapfile. 0 (or a stale bridge without the key)
        # => no swap.
        swapDevices = lib.optional ((vm.swap_size_gb or 0) > 0) {
          device = "/swapfile";
          size = (vm.swap_size_gb or 0) * 1024; # MiB (NixOS swapDevices.size unit)
        };
        # Reboot-required metric for node_exporter (NixOS has no "pending
        # updates" list; system.autoUpgrade owns applying them).
        systemd.services.proxmox-iac-upgrade-check = {
          description = "Refresh guest OS update metrics for node_exporter";
          serviceConfig.Type = "oneshot";
          script = ''
            D=/var/lib/prometheus/node-exporter
            mkdir -p "$D"
            reboot=0
            if [ "$(readlink -f /run/booted-system 2>/dev/null)" != "$(readlink -f /run/current-system 2>/dev/null)" ]; then reboot=1; fi
            printf '# TYPE node_os_reboot_required gauge\nnode_os_reboot_required %s\n' "$reboot" > "$D/proxmox-iac-upgrades.prom.tmp"
            mv "$D/proxmox-iac-upgrades.prom.tmp" "$D/proxmox-iac-upgrades.prom"
          '';
        };
        systemd.timers.proxmox-iac-upgrade-check = {
          wantedBy = [ "timers.target" ];
          timerConfig = {
            OnCalendar = "daily";
            Persistent = true;
            RandomizedDelaySec = "1h";
          };
        };
        environment.systemPackages =
          basePackages pkgs
          ++ map
            (n: pkgs.${n} or (throw "vms.${vm.name}.nixos.packages references an unknown nixpkgs attribute: ${n}"))
            vm.packages;
      };

      templateModule = { pkgs, ... }: {
        virtualisation.docker.enable = true;
        # The shared fallback image always ships node_exporter (no per-VM toggle:
        # the image is shared). Use the first-class `nixos` block for per-VM
        # control. Its address is unknown at build time (one image serves every
        # VM), so it stays on the nixpkgs default — a VM that must pin a single
        # listen address declares a `nixos` block, whose per-VM image gets the
        # address from the Terraform bridge (see `vmModule`).
        services.prometheus.exporters.node = {
          enable = true;
          listenAddress = "0.0.0.0";
        };
        environment.systemPackages = basePackages pkgs;
      };

      mkConfig = mods: nixpkgs.lib.nixosSystem {
        inherit system;
        modules = [ baseModule ] ++ mods;
      };

      # Generated bridge (gitignored). Absent => no per-VM images.
      genFile = ./generated/vms.json;
      genVms =
        if builtins.pathExists genFile
        then (builtins.fromJSON (builtins.readFile genFile)).vms or [ ]
        else [ ];

      perVm = builtins.listToAttrs (map
        (vm: {
          name = vm.name;
          value = mkConfig [ (vmModule vm) ];
        })
        genVms);
    in
    {
      # NOTE: "template" is reserved for the shared image; a VM must not use it.
      nixosConfigurations = perVm // {
        template = mkConfig [ templateModule ];
      };
    };
}
