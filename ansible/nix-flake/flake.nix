# Minimal NixOS cloud-init VM template image, built with nixos-generators.
#
# This flake is the default source for the `nixos_templates` entry
# `nixos-generic` (see ansible/inventory/group_vars/pve/vars.yml). The
# nixos-templates playbook compiles `nixosConfigurations.template` with
# `nixos-generators -f openstack` on a Nix-enabled control node and imports the
# resulting qcow2 as a PVE template.
#
# Conventions (same as the virt-customize pipeline):
# - NO users / passwords / sshd hardening here — the Terraform cloud-init
#   user-data injects those at VM creation.
# - The NixOS version follows the pinned nixpkgs input below
#   (nixos-unstable = latest); bump `system.stateVersion` to match the channel
#   you pin (e.g. "26.05").
#
# To customize this template, extend the module list of
# `nixosConfigurations.template` or point the `flake_ref` entry in vars.yml at
# your own flake exposing a `nixosConfigurations.<name>` output.

{
  description = "Minimal NixOS cloud-init VM template (openstack format)";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

  outputs = { self, nixpkgs }: {
    nixosConfigurations.template = nixpkgs.lib.nixosSystem {
      system = "x86_64-linux";
      modules = [
        ({ pkgs, lib, ... }: {
          system.stateVersion = "26.05";

          boot.kernelParams = lib.mkForce [
            "console=tty0"
            "console=ttyS0,115200n8"
            "panic=1"
            "boot.panic_on_fail"
            "nomodeset"
          ];
          systemd.services."serial-getty@ttyS0".enable = true;
          systemd.services."serial-getty@ttyS0".serviceConfig.Restart = "always";
          systemd.services."getty@tty1".enable = lib.mkForce true;
          systemd.services."getty@tty1".serviceConfig.Restart = "always";

          services.cloud-init.enable = true;
          services.qemuGuest.enable = true;
          systemd.services.openstack-init.enable = false;

          boot.loader.grub.extraConfig = ''
            serial --unit=0 --speed=115200 --word=8 --parity=no --stop=1
            terminal_output console serial
            terminal_input console serial
          '';
        })
      ];
    };
  };
}