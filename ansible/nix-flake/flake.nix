# Minimal NixOS cloud-init VM template image, built with nixos-generators.
#
# This flake is the default source for the `pve_nixos_templates` entry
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
# `nixosConfigurations.template` or point the `flake` entry in vars.yml at your
# own flake exposing a `nixosConfigurations.<name>` output.

{
  description = "Minimal NixOS cloud-init VM template (openstack format)";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

  outputs = { self, nixpkgs }: {
    nixosConfigurations.template = nixpkgs.lib.nixosSystem {
      system = "x86_64-linux";
      modules = [
        ({ pkgs, ... }: {
          system.stateVersion = "26.05";
        })
      ];
    };
  };
}