from pathlib import Path


def test_bootstrap_probe_includes_admin_fallback():
    text = (Path(__file__).resolve().parents[1] / "ansible" / "playbooks" / "bootstrap.yml").read_text()
    assert "ADMIN_USER" in text
    assert "ADMIN_KEY" in text
    assert "admin_sudo=\"sudo -S -p '' true\"" in text
    assert 'result="admin:key"' in text
    assert 'result="admin:password"' in text
    assert "ansible_become_password" in text
    assert "users_admin_pam_password" in text
