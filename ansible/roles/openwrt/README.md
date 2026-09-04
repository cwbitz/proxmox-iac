# openwrt — Architecture Plan

## Goal
Bring the OpenWrt main router's UCI configuration under GitOps convergence:
interfaces, firewall, DHCP, WireGuard.

## Approach (lightweight)
OpenWrt ships no Python by default, so `community.general.uci` (which needs Python
on the target) is out. Instead we use **declarative `uci batch` templates +
raw/command modules**:

1. **Declarative**: `templates/*.batch.j2` is the single source of truth
   (fed by group_vars)
2. **Atomic**: `uci batch` is a per-file transaction; a failure leaves no
   half-applied config
3. **Idempotent**: full `set` within the batch makes repeated runs converge
   (register.changed gates the actual apply)
4. **Rollback**: `uci export` snapshot before applying, restore with `uci import`
   on failure

## Roadmap
| Phase | Content                                  | New files                         |
|-------|------------------------------------------|-----------------------------------|
| M1    | lan/wan interfaces + firewall            | implemented                       |
| M2    | DHCP static leases (aligned with IPAM)   | `templates/dhcp.batch.j2`         |
| M3    | WireGuard tunnel + routing policy        | `templates/wireguard.batch.j2` + vault |
| M4    | VLAN / bridging tied to physical switch  | `group_vars/openwrt/vlans.yml`    |

## Integration with Terraform
Declare a VM with `role = "openwrt"` in `terraform/environments/<env>/terraform.tfvars`;
the generated inventory automatically includes the `[openwrt]` group, and
`ansible/playbooks/openwrt.yml` converges it directly.

## Secrets
PPPoE credentials live in an ansible-vault-encrypted group_vars file
`inventory/group_vars/openwrt/vault.yml` (committed encrypted for backup).
Manage it with the Makefile:
- `make ans-vault-init` (one-time) / `make ans-vault-edit` / `make ans-vault-view`

The vault password stays OUTSIDE the repo at
`~/.config/projects/homelab-iac/vault_pass` (chmod 600 — back it up).