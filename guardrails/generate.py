#!/usr/bin/env python3
"""Generate Claude Code and OMP guardrails from guardrails/spec.json.

Reads the single declarative rule spec in guardrails/spec.json and updates:
- permissions.deny / permissions.ask in home/.claude/settings.json
- the top-level bash: block in home/.omp/agent/config.yml

Non-guardrail settings in both target files are preserved untouched.
Uses the Python 3 standard library only.
"""

from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
DEFAULT_SPEC = REPO_ROOT / "guardrails" / "spec.json"
DEFAULT_CLAUDE = REPO_ROOT / "home" / ".claude" / "settings.json"
DEFAULT_OMP = REPO_ROOT / "home" / ".omp" / "agent" / "config.yml"

OMP_GENERATED_MARKER = (
    "# Generated from guardrails/spec.json by `make build` - edit that file, not this block.\n"
)

VALID_ACTIONS = ("deny", "ask")
OMP_APPROVAL = {"deny": "deny", "ask": "prompt"}


def yaml_single_quote(value: str) -> str:
    return "'" + value.replace("'", "''") + "'"


def add_comment_lines(out: list[str], lines: list[str]) -> None:
    for line in lines:
        out.append(f"    # {line}\n" if line else "    #\n")


def expand_spec(spec: dict) -> tuple[list[str], list[str], list[str]]:
    """Expand spec.json into (claude_deny, claude_ask, omp_bash_lines)."""
    claude_deny: list[str] = []
    claude_ask: list[str] = []
    omp_lines: list[str] = ["bash:\n", "  patterns:\n"]

    seen_claude_deny: set[str] = set()
    seen_claude_ask: set[str] = set()
    seen_omp: set[str] = set()

    def emit(pattern: str, action: str, *, claude: bool = True, omp: bool = True) -> None:
        if action not in VALID_ACTIONS:
            raise ValueError(f"invalid action {action!r} for pattern {pattern!r}")
        if claude:
            target_list = claude_deny if action == "deny" else claude_ask
            target_seen = seen_claude_deny if action == "deny" else seen_claude_ask
            if pattern in target_seen:
                raise ValueError(f"duplicate Claude {action} pattern: {pattern!r}")
            target_seen.add(pattern)
            target_list.append(f"Bash({pattern})")
        if omp:
            if pattern in seen_omp:
                raise ValueError(f"duplicate OMP pattern: {pattern!r}")
            seen_omp.add(pattern)
            omp_lines.append(f"    - match: {yaml_single_quote(pattern)}\n")
            omp_lines.append(f"      approval: {OMP_APPROVAL[action]}\n")

    for section in spec.get("sections", []):
        add_comment_lines(omp_lines, section.get("comment", []))

        for rule in section.get("rules", []):
            pattern = rule["pattern"]
            action = rule["action"]
            emit(pattern, action)
            if rule.get("omp_bare"):
                if not pattern.endswith(" *"):
                    raise ValueError(f"omp_bare requires pattern ending with ' *': {pattern!r}")
                emit(pattern[:-2], action, claude=False, omp=True)

        env_vars = section.get("protected_env_vars", [])
        for var in env_vars:
            emit(f"*unset *{var}*", "deny")
        for var in env_vars:
            emit(f"*{var}=*", "deny")

        add_comment_lines(omp_lines, section.get("footer_comment", []))

    cli_families = spec.get("cli_families", [])
    api_delete_clauses = spec.get("api_delete_clauses", [])

    if cli_families:
        add_comment_lines(omp_lines, spec.get("cli_families_comment", []))

        # Emit all CLI deny rules before prompt rules so deny always precedes
        # broader prompt patterns such as `*<cli>@*` in OMP's list.
        for family in cli_families:
            deny_clauses = list(family.get("deny_commands", []))
            if family.get("deny_api_delete"):
                deny_clauses.extend(api_delete_clauses)
            for binary in family["binaries"]:
                for clause in deny_clauses:
                    emit(f"*{binary} {clause}*", "deny")
                    emit(f"*{binary} * {clause}*", "deny")
                    emit(f"*{binary}@* {clause}*", "deny")

        for family in cli_families:
            add_comment_lines(omp_lines, family.get("comment", []))
            for binary in family["binaries"]:
                if family.get("prompt_bare"):
                    # Claude's `Bash(*<cli>)` already matches bare `<cli>`; OMP needs both.
                    emit(binary, "ask", claude=False, omp=True)
                    emit(f"*{binary}", "ask")

                for prefix in family.get("prompt_path_prefixes", []):
                    emit(f"*{binary} {prefix}*", "ask")

                if family.get("prompt_pinned"):
                    emit(f"*{binary}@*", "ask")

                for flag in family.get("prompt_flags", []):
                    emit(f"*{binary} {flag}*", "ask")
                    emit(f"*{binary} * {flag}*", "ask")

                for entry in family.get("prompt_words", []):
                    word = entry["word"]
                    emit(f"*{binary} {word} *", "ask")
                    emit(f"*{binary} * {word} *", "ask")
                    if entry.get("omp_bare"):
                        # Claude's `Bash(*<cli> <word> *)` already covers the bare form.
                        emit(f"*{binary} {word}", "ask", claude=False, omp=True)
                        emit(f"*{binary} * {word}", "ask", claude=False, omp=True)

                for verb in family.get("prompt_verbs", []):
                    emit(f"*{binary} {verb}*", "ask")
                    emit(f"*{binary} * {verb}*", "ask")

                for api_flag in family.get("prompt_api_flags", []):
                    emit(f"*{binary} api *{api_flag}", "ask")
                    emit(f"*{binary} * api *{api_flag}", "ask")

    return claude_deny, claude_ask, omp_lines


def render_claude_settings(existing_text: str, deny: list[str], ask: list[str]) -> str:
    data = json.loads(existing_text)
    if not isinstance(data, dict):
        raise ValueError("Claude settings must be a JSON object")
    permissions = data.get("permissions")
    if not isinstance(permissions, dict):
        permissions = {}
        data["permissions"] = permissions
    permissions["deny"] = deny
    permissions["ask"] = ask
    return json.dumps(data, indent=2, ensure_ascii=False) + "\n"


def render_omp_config(existing_text: str, omp_bash_lines: list[str]) -> str:
    lines = existing_text.splitlines(keepends=True)

    bash_idx: int | None = None
    for idx, line in enumerate(lines):
        if line == "bash:\n" or line == "bash:" or line.startswith("bash: "):
            bash_idx = idx
            break
    if bash_idx is None:
        raise ValueError("OMP config has no top-level `bash:` block")

    start_idx = bash_idx - 1 if bash_idx > 0 and lines[bash_idx - 1] == OMP_GENERATED_MARKER else bash_idx

    end_idx = bash_idx + 1
    while end_idx < len(lines):
        line = lines[end_idx]
        if line.strip() == "" or line[0] in (" ", "\t"):
            end_idx += 1
        else:
            break

    # If another top-level section follows `bash:`, keep blank separator lines before it.
    if end_idx < len(lines):
        while end_idx > bash_idx + 1 and lines[end_idx - 1].strip() == "":
            end_idx -= 1

    new_lines = lines[:start_idx] + [OMP_GENERATED_MARKER] + omp_bash_lines + lines[end_idx:]
    return "".join(new_lines)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true", help="Fail if target files are out of date; change nothing")
    parser.add_argument("--spec", type=Path, default=DEFAULT_SPEC, help="Path to guardrails spec JSON")
    parser.add_argument("--claude", type=Path, default=DEFAULT_CLAUDE, help="Path to Claude Code settings.json")
    parser.add_argument("--omp", type=Path, default=DEFAULT_OMP, help="Path to OMP config.yml")
    args = parser.parse_args(argv)

    spec = json.loads(args.spec.read_text(encoding="utf-8"))
    claude_deny, claude_ask, omp_bash_lines = expand_spec(spec)

    claude_current = args.claude.read_text(encoding="utf-8")
    claude_expected = render_claude_settings(claude_current, claude_deny, claude_ask)

    omp_current = args.omp.read_text(encoding="utf-8")
    omp_expected = render_omp_config(omp_current, omp_bash_lines)

    if args.check:
        stale: list[Path] = []
        if claude_current != claude_expected:
            stale.append(args.claude)
        if omp_current != omp_expected:
            stale.append(args.omp)
        if stale:
            for path in stale:
                try:
                    display = path.relative_to(REPO_ROOT)
                except ValueError:
                    display = path
                print(f"{display} does not match guardrails/spec.json: run make build", file=sys.stderr)
            return 1
        return 0

    if claude_current != claude_expected:
        args.claude.write_text(claude_expected, encoding="utf-8")
    if omp_current != omp_expected:
        args.omp.write_text(omp_expected, encoding="utf-8")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
