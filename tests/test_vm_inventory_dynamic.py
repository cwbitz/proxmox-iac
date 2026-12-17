"""Coverage for ``scripts/vm_inventory_dynamic.py`` (Ansible inventory script)."""
from __future__ import annotations

import json


def write_fake_tg(tmp_path, payload: dict, fail: bool = False):
    data = tmp_path / "output.json"
    data.write_text(json.dumps(payload), encoding="utf-8")
    log = tmp_path / "tg.log"
    script = tmp_path / "fake-terragrunt"
    script.write_text(
        "#!/bin/sh\n"
        f'printf "%s\\n" "$@" > "{log}"\n'
        + ('echo "boom" >&2; exit 1\n' if fail else f'cat "{data}"\n'),
        encoding="utf-8",
    )
    script.chmod(0o755)
    return script, log


def build_host_vars(tmp_path, pve_host: str, guests: list[str], vault: bool = True) -> None:
    (tmp_path / "terraform/envs/pve_cluster_1").mkdir(parents=True, exist_ok=True)
    base = tmp_path / "ansible/inventory/host_vars" / pve_host
    (base / "vms").mkdir(parents=True, exist_ok=True)
    if vault:
        (base / "vault.yml").write_text("---\n", encoding="utf-8")
    for guest in guests:
        guest_dir = base / "vms" / guest
        guest_dir.mkdir(parents=True, exist_ok=True)
        (guest_dir / "main.yml").write_text("---\nmodules: []\n", encoding="utf-8")


def run(repo, run_python, tg, *extra):
    return run_python(
        "vm_inventory_dynamic.py",
        "--repo-root", repo,
        "--tg", tg,
        "--unit-dir", repo / "terraform/envs/pve_cluster_1",
        "--host-vars-dir", repo / "ansible/inventory/host_vars",
        "--list",
        *extra,
    )


def test_lists_only_runtime_managed_vms(tmp_path, run_python):
    build_host_vars(tmp_path, "pve-1", ["vm-1"])
    tg, log = write_fake_tg(tmp_path, {
        "vm-2": {"vm_id": 102, "node": "pve-1", "ip": "192.0.2.12", "dhcp": False, "tags": ["role-db"]},
        "vm-1": {"vm_id": 101, "node": "pve-1", "ip": "192.0.2.11", "dhcp": False, "tags": ["role-web"]},
    })
    result = run(tmp_path, run_python, tg)

    assert result.returncode == 0, result.stdout + result.stderr
    data = json.loads(result.stdout)
    assert data["vms"]["hosts"] == ["vm-1"]
    assert data["_meta"]["hostvars"] == {
        "vm-1": {"ansible_host": "192.0.2.11", "pve_host": "pve-1"}
    }
    assert log.read_text(encoding="utf-8").splitlines() == [
        "run", "--", "output", "-json", "vm_inventory"
    ]


def test_host_query_returns_vars(tmp_path, run_python):
    build_host_vars(tmp_path, "pve-1", ["vm-1"])
    tg, _ = write_fake_tg(tmp_path, {
        "vm-1": {"vm_id": 101, "node": "pve-1", "ip": "192.0.2.11", "dhcp": False, "tags": []},
    })
    base = [
        "vm_inventory_dynamic.py",
        "--repo-root", tmp_path,
        "--tg", tg,
        "--unit-dir", tmp_path / "terraform/envs/pve_cluster_1",
        "--host-vars-dir", tmp_path / "ansible/inventory/host_vars",
    ]
    result = run_python(*base, "--host", "vm-1")
    assert result.returncode == 0, result.stdout + result.stderr
    assert json.loads(result.stdout) == {"ansible_host": "192.0.2.11", "pve_host": "pve-1"}
    missing = run_python(*base, "--host", "no-such-vm")
    assert missing.returncode == 0
    assert json.loads(missing.stdout) == {}


def test_node_host_map_override_is_used(tmp_path, run_python):
    build_host_vars(tmp_path, "pve-inv-1", ["vm-1"])
    tg, _ = write_fake_tg(tmp_path, {
        "vm-1": {"vm_id": 101, "node": "pve-node-1", "ip": "192.0.2.11", "dhcp": False, "tags": []},
    })
    failed = run(tmp_path, run_python, tg)
    assert failed.returncode == 1
    assert "VMS_NODE_HOST_MAP='pve-node-1=<ansible-host>'" in failed.stderr

    ok = run(tmp_path, run_python, tg, "--node-host-map", "pve-node-1=pve-inv-1")
    assert ok.returncode == 0, ok.stdout + ok.stderr
    data = json.loads(ok.stdout)
    assert data["_meta"]["hostvars"]["vm-1"]["pve_host"] == "pve-inv-1"


def test_dhcp_runtime_managed_vm_fails(tmp_path, run_python):
    build_host_vars(tmp_path, "pve-1", ["vm-1"])
    tg, _ = write_fake_tg(tmp_path, {
        "vm-1": {"vm_id": 101, "node": "pve-1", "ip": "", "dhcp": True, "tags": []},
    })
    result = run(tmp_path, run_python, tg)
    assert result.returncode == 1
    assert "no static IP" in result.stderr


def test_no_runtime_managed_vms_is_an_error(tmp_path, run_python):
    build_host_vars(tmp_path, "pve-1", [])
    tg, _ = write_fake_tg(tmp_path, {
        "vm-1": {"vm_id": 101, "node": "pve-1", "ip": "192.0.2.11", "dhcp": False, "tags": []},
    })
    result = run(tmp_path, run_python, tg)
    assert result.returncode == 1
    assert "no runtime-managed VMs found" in result.stderr


def test_unknown_output_field_is_rejected(tmp_path, run_python):
    build_host_vars(tmp_path, "pve-1", ["vm-1"])
    tg, _ = write_fake_tg(tmp_path, {
        "vm-1": {
            "vm_id": 101, "node": "pve-1", "ip": "192.0.2.11",
            "dhcp": False, "tags": [], "root_password": "leak",
        },
    })
    result = run(tmp_path, run_python, tg)
    assert result.returncode == 1
    assert "unexpected field" in result.stderr


def test_missing_vault_is_an_error(tmp_path, run_python):
    build_host_vars(tmp_path, "pve-1", ["vm-1"], vault=False)
    tg, _ = write_fake_tg(tmp_path, {
        "vm-1": {"vm_id": 101, "node": "pve-1", "ip": "192.0.2.11", "dhcp": False, "tags": []},
    })
    result = run(tmp_path, run_python, tg)
    assert result.returncode == 1
    assert "vault.yml" in result.stderr


def test_terragrunt_failure_is_actionable(tmp_path, run_python):
    (tmp_path / "terraform/envs/pve_cluster_1").mkdir(parents=True, exist_ok=True)
    tg, _ = write_fake_tg(tmp_path, {}, fail=True)
    result = run(tmp_path, run_python, tg)
    assert result.returncode == 1
    assert "output -json vm_inventory" in result.stderr


def test_multiple_units_are_merged_and_duplicates_rejected(tmp_path, run_python):
    for unit, guest in (("pve_cluster_1", "vm-1"), ("pve_cluster_2", "vm-2")):
        (tmp_path / "terraform/envs" / unit).mkdir(parents=True, exist_ok=True)
        base = tmp_path / "ansible/inventory/host_vars" / "pve-1"
        guest_dir = base / "vms" / guest
        guest_dir.mkdir(parents=True, exist_ok=True)
        (base / "vault.yml").write_text("---\n", encoding="utf-8")
        (guest_dir / "main.yml").write_text("---\n", encoding="utf-8")
    tg, _ = write_fake_tg(tmp_path, {
        "vm-1": {"vm_id": 101, "node": "pve-1", "ip": "192.0.2.11", "dhcp": False, "tags": []},
        "vm-2": {"vm_id": 102, "node": "pve-1", "ip": "192.0.2.12", "dhcp": False, "tags": []},
    })
    result = run_python(
        "vm_inventory_dynamic.py", "--list",
        "--repo-root", tmp_path,
        "--tg", tg,
        "--unit-dir", tmp_path / "terraform/envs/pve_cluster_1",
        "--unit-dir", tmp_path / "terraform/envs/pve_cluster_2",
        "--host-vars-dir", tmp_path / "ansible/inventory/host_vars",
    )
    # Both units use the same fake payload, so vm-1 appears in both -> duplicate error.
    assert result.returncode == 1
    assert "duplicate VM name" in result.stderr
