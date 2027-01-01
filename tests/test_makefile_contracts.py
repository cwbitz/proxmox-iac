from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
MAKEFILE = ROOT / "Makefile"


def test_plan_prepares_ssh_agent() -> None:
    text = MAKEFILE.read_text()
    assert "plan: agent-prepare init" in text
    assert "plan: SSH_AGENT_FORCE := 1" in text
    plan_block = text.split("plan: agent-prepare init", 1)[1].split("\n\n", 1)[0]
    assert "$(SSH_AGENT_RUN)" in plan_block
