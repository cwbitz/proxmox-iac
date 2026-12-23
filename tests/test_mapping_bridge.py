"""Coverage for ``ansible/roles/host/files/mapping_bridge.py``."""
from __future__ import annotations

import json
import pathlib
import subprocess
import sys

SCRIPT = (
    pathlib.Path(__file__).resolve().parents[1]
    / "ansible/roles/host/files/mapping_bridge.py"
)


def test_usb_mapping_without_path_is_port_independent(tmp_path):
    dest = tmp_path / "passthrough.auto.tfvars.json"
    payload = {
        "pci": [],
        "usb": [{"id": "estkme-dot", "map": ["id=0bda:0165,node=pve-test"]}],
    }
    result = subprocess.run(
        [sys.executable, str(SCRIPT), str(dest)],
        input=json.dumps(payload),
        capture_output=True,
        text=True,
        check=False,
    )

    assert result.returncode == 0, result.stderr
    data = json.loads(dest.read_text(encoding="utf-8"))
    assert data["pci_mappings"] == {}
    assert data["usb_mappings"]["estkme-dot"] == {
        "node": "pve-test",
        "path": "",
        "device": "0bda:0165",
        "subsystem_id": "",
        "iommu_group": "",
    }


def test_usb_mapping_stdout_matches_file_output(tmp_path):
    payload = {
        "pci": [
            {
                "id": "gpu",
                "map": [
                    "id=10de:2582,node=pve-test,path=0000:01:00.0,"
                    "subsystem-id=10de:1234,iommugroup=8"
                ],
            }
        ],
        "usb": [{"id": "estkme-dot", "map": ["id=0bda:0165,node=pve-test"]}],
    }
    dest = tmp_path / "passthrough.auto.tfvars.json"
    file_result = subprocess.run(
        [sys.executable, str(SCRIPT), str(dest)],
        input=json.dumps(payload),
        capture_output=True,
        text=True,
        check=False,
    )
    stdout_result = subprocess.run(
        [sys.executable, str(SCRIPT), "-"],
        input=json.dumps(payload),
        capture_output=True,
        text=True,
        check=False,
    )

    assert file_result.returncode == 0, file_result.stderr
    assert stdout_result.returncode == 0, stdout_result.stderr
    assert stdout_result.stdout == dest.read_text(encoding="utf-8")
    assert not list(tmp_path.glob("-"))
