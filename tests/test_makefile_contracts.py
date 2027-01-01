from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
MAKEFILE = ROOT / "Makefile"


def test_plan_prepares_ssh_agent() -> None:
    text = MAKEFILE.read_text()
    assert "plan: agent-prepare init" in text
    assert "plan: SSH_AGENT_FORCE := 1" in text
    plan_block = text.split("plan: agent-prepare init", 1)[1].split("\n\n", 1)[0]
    assert "$(SSH_AGENT_RUN)" in plan_block


def test_hostkeys_strips_crlf_before_comm() -> None:
    text = MAKEFILE.read_text()
    hostkeys_block = text.split("hostkeys: vault-init", 1)[1].split("\n\n", 1)[0]
    assert "tr -d '\\r'" in hostkeys_block
    assert "sort -u" in hostkeys_block


def test_terraform_bridge_tasks_follow_symlinks() -> None:
    for rel in [
        "ansible/roles/host/tasks/terraform_bridge_unit.yml",
        "ansible/roles/host/tasks/mapping_bridge_unit.yml",
        "ansible/roles/host/tasks/rbac.yml",
    ]:
        text = (ROOT / rel).read_text()
        assert "follow: true" in text, f"{rel} must set follow: true to preserve overlay symlinks"


def test_localhost_delegated_tasks_disable_ansible_become() -> None:
    for rel in [
        "ansible/roles/vm/tasks/honk/debian.yml",
    ]:
        lines = (ROOT / rel).read_text().splitlines()
        for idx, line in enumerate(lines):
            if "delegate_to:" in line and "localhost" in line:
                window = "\n".join(lines[max(0, idx - 6) : min(len(lines), idx + 8)])
                assert "ansible_become: false" in window, f"{rel}:{idx + 1} missing ansible_become: false"


