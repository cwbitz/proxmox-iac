# AGENTS.md

Guidelines for AI coding agents working in this repository.

## Commit Policy (Mandatory)

- **NEVER commit automatically.** Do not run `git add` / `git commit` / `git push`
  (or amend/rebase/force-push) unless the user explicitly asks you to.
- After finishing every code change, **stop and present the change for review**:
  - summarize what was modified and why
  - show `git diff` / `git status` so the user can review
- Wait for the user's explicit approval before committing.
- If a previous commit needs fixing, create a new commit; do not amend without asking.

## Workflow

1. Make changes.
2. Run available validation (e.g. `tofu fmt` / `tofu validate`, Ansible
   `--syntax-check` / `ansible-lint`).
3. Stop and report the diff for review — do not commit.

## Language Convention

- All source files, comments, and markdown docs must be **English**.
- Exception: only `README.md` (English) and `README-zh.md` (Chinese) are the
  bilingual README pair.