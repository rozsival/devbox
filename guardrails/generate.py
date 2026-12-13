#!/usr/bin/env python3
"""Generate Claude Code and OMP guardrails from guardrails/spec.json.

Reads the single declarative rule spec in guardrails/spec.json and updates:
- permissions.deny / permissions.ask in home/.claude/settings.json
- bash.patterns in home/.omp/agent/config.yml

Non-guardrail settings in both target files — including sibling keys under
`bash:` in OMP's config — are preserved untouched.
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

OMP_PATTERNS_MARKER = (
    "  # Generated from guardrails/spec.json by `make build` - edit that file, not this block.\n"
)

VALID_ACTIONS = ("deny", "ask")
OMP_APPROVAL = {"deny": "deny", "ask": "prompt"}

TOP_ALLOWED_KEYS = {"sections", "cli_families_comment", "api_delete_clauses", "cli_families"}
SECTION_ALLOWED_KEYS = {"id", "comment", "rules", "protected_env_vars", "footer_comment"}
RULE_ALLOWED_KEYS = {"pattern", "action", "omp_bare"}
FAMILY_ALLOWED_KEYS = {
    "id",
    "binaries",
    "comment",
    "deny_commands",
    "deny_api_delete",
    "prompt_bare",
    "prompt_path_prefixes",
    "prompt_pinned",
    "prompt_flags",
    "prompt_words",
    "prompt_verbs",
    "prompt_api_flags",
}
PROMPT_WORD_ALLOWED_KEYS = {"word", "omp_bare"}


def _check_keys(obj: object, allowed: set[str], required: set[str], ctx: str) -> dict:
    if not isinstance(obj, dict):
        raise ValueError(f"{ctx}: expected object, got {type(obj).__name__}")
    unknown = sorted(set(obj) - allowed)
    if unknown:
        raise ValueError(f"{ctx}: unknown key(s): {', '.join(unknown)}")
    missing = sorted(required - set(obj))
    if missing:
        raise ValueError(f"{ctx}: missing required key(s): {', '.join(missing)}")
    return obj


def _check_str_list(value: object, ctx: str, *, allow_empty_str: bool = False) -> list[str]:
    if not isinstance(value, list):
        raise ValueError(f"{ctx}: expected list, got {type(value).__name__}")
    for i, item in enumerate(value):
        if not isinstance(item, str) or (not allow_empty_str and not item):
            raise ValueError(f"{ctx}[{i}]: expected non-empty string, got {item!r}")
    return value


def _check_bool(value: object, ctx: str) -> bool:
    if not isinstance(value, bool):
        raise ValueError(f"{ctx}: expected boolean, got {type(value).__name__}")
    return value


def validate_spec(spec: object) -> dict:
    """Strictly validate guardrails/spec.json so key typos fail loudly."""
    root = _check_keys(spec, TOP_ALLOWED_KEYS, {"sections"}, "spec")

    sections = root["sections"]
    if not isinstance(sections, list) or not sections:
        raise ValueError("spec.sections: must be a non-empty list")

    seen_section_ids: set[str] = set()
    for idx, raw_section in enumerate(sections):
        ctx = f"spec.sections[{idx}]"
        section = _check_keys(raw_section, SECTION_ALLOWED_KEYS, {"id", "rules"}, ctx)
        sec_id = section["id"]
        if not isinstance(sec_id, str) or not sec_id:
            raise ValueError(f"{ctx}.id: must be a non-empty string")
        if sec_id in seen_section_ids:
            raise ValueError(f"{ctx}.id: duplicate section id {sec_id!r}")
        seen_section_ids.add(sec_id)

        if "comment" in section:
            _check_str_list(section["comment"], f"{ctx}.comment", allow_empty_str=True)
        if "footer_comment" in section:
            _check_str_list(section["footer_comment"], f"{ctx}.footer_comment", allow_empty_str=True)

        rules = section["rules"]
        if not isinstance(rules, list):
            raise ValueError(f"{ctx}.rules: expected list")
        for r_idx, raw_rule in enumerate(rules):
            r_ctx = f"{ctx}.rules[{r_idx}]"
            rule = _check_keys(raw_rule, RULE_ALLOWED_KEYS, {"pattern", "action"}, r_ctx)
            pattern = rule["pattern"]
            if not isinstance(pattern, str) or not pattern:
                raise ValueError(f"{r_ctx}.pattern: must be a non-empty string")
            if rule["action"] not in VALID_ACTIONS:
                raise ValueError(f"{r_ctx}.action: invalid action {rule['action']!r}")
            if "omp_bare" in rule:
                omp_bare = _check_bool(rule["omp_bare"], f"{r_ctx}.omp_bare")
                if omp_bare and not pattern.endswith(" *"):
                    raise ValueError(f"{r_ctx}.omp_bare: requires pattern ending with ' *': {pattern!r}")

        env_vars = _check_str_list(section["protected_env_vars"], f"{ctx}.protected_env_vars") if "protected_env_vars" in section else []
        if not rules and not env_vars:
            raise ValueError(f"{ctx}: section must define at least one rule or protected_env_vars entry")

    if "cli_families_comment" in root:
        _check_str_list(root["cli_families_comment"], "spec.cli_families_comment", allow_empty_str=True)

    api_delete_clauses: list[str] = []
    if "api_delete_clauses" in root:
        api_delete_clauses = _check_str_list(root["api_delete_clauses"], "spec.api_delete_clauses")

    if "cli_families" in root:
        families = root["cli_families"]
        if not isinstance(families, list):
            raise ValueError("spec.cli_families: expected list")
        seen_family_ids: set[str] = set()
        for f_idx, raw_family in enumerate(families):
            f_ctx = f"spec.cli_families[{f_idx}]"
            family = _check_keys(raw_family, FAMILY_ALLOWED_KEYS, {"id", "binaries"}, f_ctx)
            fam_id = family["id"]
            if not isinstance(fam_id, str) or not fam_id:
                raise ValueError(f"{f_ctx}.id: must be a non-empty string")
            if fam_id in seen_family_ids:
                raise ValueError(f"{f_ctx}.id: duplicate family id {fam_id!r}")
            seen_family_ids.add(fam_id)

            binaries = _check_str_list(family["binaries"], f"{f_ctx}.binaries")
            if not binaries:
                raise ValueError(f"{f_ctx}.binaries: must be non-empty")

            if "comment" in family:
                _check_str_list(family["comment"], f"{f_ctx}.comment", allow_empty_str=True)
            for list_key in ("deny_commands", "prompt_path_prefixes", "prompt_flags", "prompt_verbs", "prompt_api_flags"):
                if list_key in family:
                    _check_str_list(family[list_key], f"{f_ctx}.{list_key}")
            for bool_key in ("deny_api_delete", "prompt_bare", "prompt_pinned"):
                if bool_key in family:
                    _check_bool(family[bool_key], f"{f_ctx}.{bool_key}")
            if family.get("deny_api_delete") and not api_delete_clauses:
                raise ValueError(f"{f_ctx}.deny_api_delete: enabled but spec.api_delete_clauses is empty")

            if "prompt_words" in family:
                words = family["prompt_words"]
                if not isinstance(words, list):
                    raise ValueError(f"{f_ctx}.prompt_words: expected list")
                for w_idx, raw_word in enumerate(words):
                    w_ctx = f"{f_ctx}.prompt_words[{w_idx}]"
                    entry = _check_keys(raw_word, PROMPT_WORD_ALLOWED_KEYS, {"word"}, w_ctx)
                    if not isinstance(entry["word"], str) or not entry["word"]:
                        raise ValueError(f"{w_ctx}.word: must be a non-empty string")
                    if "omp_bare" in entry:
                        _check_bool(entry["omp_bare"], f"{w_ctx}.omp_bare")

            has_any_rules = any(
                family.get(k)
                for k in (
                    "deny_commands",
                    "deny_api_delete",
                    "prompt_bare",
                    "prompt_path_prefixes",
                    "prompt_pinned",
                    "prompt_flags",
                    "prompt_words",
                    "prompt_verbs",
                    "prompt_api_flags",
                )
            )
            if not has_any_rules:
                raise ValueError(f"{f_ctx}: family must declare at least one deny or prompt rule")

    return root


def yaml_single_quote(value: str) -> str:
    return "'" + value.replace("'", "''") + "'"


def add_comment_lines(out: list[str], lines: list[str]) -> None:
    for line in lines:
        out.append(f"    # {line}\n" if line else "    #\n")


def expand_spec(spec: dict) -> tuple[list[str], list[str], list[str]]:
    """Expand validated spec.json into (claude_deny, claude_ask, omp_patterns_lines)."""
    spec = validate_spec(spec)

    claude_deny: list[str] = []
    claude_ask: list[str] = []
    omp_deny_lines: list[str] = []
    omp_prompt_lines: list[str] = []

    seen_claude_deny: set[str] = set()
    seen_claude_ask: set[str] = set()
    seen_omp: set[str] = set()

    def emit(pattern: str, action: str, *, claude: bool = True, omp: bool = True) -> None:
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
            target_omp = omp_deny_lines if action == "deny" else omp_prompt_lines
            target_omp.append(f"    - match: {yaml_single_quote(pattern)}\n")
            target_omp.append(f"      approval: {OMP_APPROVAL[action]}\n")

    section_prompt_header_added = False

    def ensure_section_prompt_header() -> None:
        nonlocal section_prompt_header_added
        if not section_prompt_header_added:
            add_comment_lines(
                omp_prompt_lines,
                [
                    "Prompt rules (emitted after every deny rule so OMP's ordered matching",
                    "never lets a prompt preempt a deny on the same command).",
                ],
            )
            section_prompt_header_added = True

    for section in spec["sections"]:
        deny_rules = [r for r in section["rules"] if r["action"] == "deny"]
        ask_rules = [r for r in section["rules"] if r["action"] == "ask"]
        env_vars = section.get("protected_env_vars", [])
        has_deny = bool(deny_rules or env_vars)

        if has_deny:
            add_comment_lines(omp_deny_lines, section.get("comment", []))
            for rule in deny_rules:
                pattern = rule["pattern"]
                emit(pattern, "deny")
                if rule.get("omp_bare"):
                    emit(pattern[:-2], "deny", claude=False, omp=True)
            for var in env_vars:
                emit(f"*unset *{var}*", "deny")
            for var in env_vars:
                emit(f"*{var}=*", "deny")
            add_comment_lines(omp_deny_lines, section.get("footer_comment", []))

        if ask_rules:
            ensure_section_prompt_header()
            if not has_deny:
                add_comment_lines(omp_prompt_lines, section.get("comment", []))
            for rule in ask_rules:
                pattern = rule["pattern"]
                emit(pattern, "ask")
                if rule.get("omp_bare"):
                    emit(pattern[:-2], "ask", claude=False, omp=True)
            if not has_deny:
                add_comment_lines(omp_prompt_lines, section.get("footer_comment", []))

    cli_families = spec.get("cli_families", [])
    api_delete_clauses = spec.get("api_delete_clauses", [])

    if cli_families:
        any_cli_deny = any(f.get("deny_commands") or f.get("deny_api_delete") for f in cli_families)
        if any_cli_deny:
            add_comment_lines(omp_deny_lines, spec.get("cli_families_comment", []))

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
            has_family_prompt = any(
                family.get(k)
                for k in (
                    "prompt_bare",
                    "prompt_path_prefixes",
                    "prompt_pinned",
                    "prompt_flags",
                    "prompt_words",
                    "prompt_verbs",
                    "prompt_api_flags",
                )
            )
            if not has_family_prompt:
                continue
            add_comment_lines(omp_prompt_lines, family.get("comment", []))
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

    # All deny entries strictly precede all prompt entries in OMP's ordered list.
    omp_patterns_lines = ["  patterns:\n"] + omp_deny_lines + omp_prompt_lines
    return claude_deny, claude_ask, omp_patterns_lines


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


def _indent_width(line: str) -> int:
    return len(line) - len(line.lstrip(" "))


def render_omp_config(existing_text: str, omp_patterns_lines: list[str]) -> str:
    """Replace only `bash.patterns` in OMP config.yml, preserving sibling `bash.*` keys."""
    lines = existing_text.splitlines(keepends=True)

    bash_idx: int | None = None
    for idx, line in enumerate(lines):
        if line == "bash:\n" or line == "bash:" or line.startswith("bash: "):
            bash_idx = idx
            break
    if bash_idx is None:
        raise ValueError("OMP config has no top-level `bash:` block")

    bash_end = bash_idx + 1
    while bash_end < len(lines):
        line = lines[bash_end]
        if line.strip() == "" or line[0] in (" ", "\t"):
            bash_end += 1
        else:
            break

    patterns_idx: int | None = None
    for idx in range(bash_idx + 1, bash_end):
        line = lines[idx]
        if line.strip() == "" or line.lstrip(" ").startswith("#"):
            continue
        if _indent_width(line) == 2 and (
            line == "  patterns:\n" or line == "  patterns:" or line.startswith("  patterns: ")
        ):
            patterns_idx = idx
            break
    if patterns_idx is None:
        raise ValueError("OMP config `bash:` block has no `patterns:` child")

    start_idx = (
        patterns_idx - 1
        if patterns_idx > bash_idx + 1 and lines[patterns_idx - 1] == OMP_PATTERNS_MARKER
        else patterns_idx
    )

    patterns_end = patterns_idx + 1
    while patterns_end < bash_end:
        line = lines[patterns_end]
        if line.strip() == "" or line[0] == "\t" or _indent_width(line) > 2:
            patterns_end += 1
        else:
            break

    # Keep blank separator lines before any following sibling key or top-level section.
    if patterns_end < len(lines):
        while patterns_end > patterns_idx + 1 and lines[patterns_end - 1].strip() == "":
            patterns_end -= 1

    new_lines = lines[:start_idx] + [OMP_PATTERNS_MARKER] + omp_patterns_lines + lines[patterns_end:]
    return "".join(new_lines)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true", help="Fail if target files are out of date; change nothing")
    parser.add_argument("--spec", type=Path, default=DEFAULT_SPEC, help="Path to guardrails spec JSON")
    parser.add_argument("--claude", type=Path, default=DEFAULT_CLAUDE, help="Path to Claude Code settings.json")
    parser.add_argument("--omp", type=Path, default=DEFAULT_OMP, help="Path to OMP config.yml")
    args = parser.parse_args(argv)

    spec = json.loads(args.spec.read_text(encoding="utf-8"))
    claude_deny, claude_ask, omp_patterns_lines = expand_spec(spec)

    claude_current = args.claude.read_text(encoding="utf-8")
    claude_expected = render_claude_settings(claude_current, claude_deny, claude_ask)

    omp_current = args.omp.read_text(encoding="utf-8")
    omp_expected = render_omp_config(omp_current, omp_patterns_lines)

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
