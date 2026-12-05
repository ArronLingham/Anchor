"""Check Anchor's agent instruction entry points without calling an AI service."""

import re
from pathlib import Path


def main() -> None:
    root = Path(__file__).resolve().parent.parent
    canonical = root / "AGENTS.md"
    workflow_bytes = canonical.read_bytes()
    workflow = workflow_bytes.decode("utf-8")
    if "Required reading before modifying code." not in workflow.split("# Anchor change workflow", 1)[0]:
        raise SystemExit("AGENTS.md must establish required reading before the workflow.")
    if "# Anchor change workflow\n" not in workflow or "# Anchor project guidance\n" not in workflow:
        raise SystemExit("AGENTS.md must contain the full workflow and project guidance.")
    steps = set(re.findall(r"^## ([1-8])\. ", workflow, flags=re.MULTILINE))
    if steps != set("12345678"):
        raise SystemExit("AGENTS.md must include all eight workflow steps.")
    if len(workflow_bytes) > 32 * 1024:
        raise SystemExit("AGENTS.md exceeds Codex's default 32 KiB project instruction budget.")

    for relative in ("CLAUDE.md", "GEMINI.md"):
        bridge = root / relative
        directive = bridge.read_text(encoding="utf-8").strip()
        if not directive.startswith("@") or (bridge.parent / directive[1:]).resolve() != canonical:
            raise SystemExit(f"{relative} must import the root AGENTS.md.")

    for relative in ("README.md", ".github/copilot-instructions.md"):
        entry = root / relative
        links = re.findall(r"\]\(([^()\s]+)\)", entry.read_text(encoding="utf-8"))
        if not any((entry.parent / target).resolve() == canonical for target in links):
            raise SystemExit(f"{relative} must link to the root AGENTS.md.")

    print(f"Anchor agent instructions passed ({len(workflow_bytes):,} bytes).")


if __name__ == "__main__":
    main()
