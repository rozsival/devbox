#!/usr/bin/env node
/**
 * Generate Claude Code and OMP guardrails from guardrails/spec.json.
 *
 * Reads the single declarative rule spec in guardrails/spec.json and updates:
 * - permissions.deny / permissions.ask in home/.claude/settings.json
 * - bash.patterns in home/.omp/agent/config.yml
 *
 * Non-guardrail settings in both target files — including sibling keys under
 * `bash:` in OMP's config — are preserved untouched.
 * Uses Node.js built-in modules only.
 */

import fs from 'node:fs';
import path from 'node:path';
import process from 'node:process';
import { fileURLToPath } from 'node:url';
import { parseArgs } from 'node:util';

const __filename = fileURLToPath(import.meta.url);
const __dirname = path.dirname(__filename);

export const REPO_ROOT = path.resolve(__dirname, '..');
export const DEFAULT_SPEC = path.join(REPO_ROOT, 'guardrails', 'spec.json');
export const DEFAULT_CLAUDE = path.join(REPO_ROOT, 'home', '.claude', 'settings.json');
export const DEFAULT_OMP = path.join(REPO_ROOT, 'home', '.omp', 'agent', 'config.yml');

export const OMP_PATTERNS_MARKER =
  '  # Generated from guardrails/spec.json by `make build` - edit that file, not this block.\n';

const VALID_ACTIONS = new Set(['deny', 'ask']);
const OMP_APPROVAL = { deny: 'deny', ask: 'prompt' };

const TOP_ALLOWED_KEYS = new Set(['$schema', 'sections', 'cli_families_comment', 'api_delete_clauses', 'cli_families']);
const SECTION_ALLOWED_KEYS = new Set(['id', 'comment', 'rules', 'protected_env_vars', 'footer_comment']);
const RULE_ALLOWED_KEYS = new Set(['pattern', 'action', 'omp_bare']);
const FAMILY_ALLOWED_KEYS = new Set([
  'id',
  'binaries',
  'comment',
  'deny_commands',
  'deny_api_delete',
  'prompt_bare',
  'prompt_path_prefixes',
  'prompt_pinned',
  'prompt_flags',
  'prompt_words',
  'prompt_verbs',
  'prompt_api_flags'
]);
const PROMPT_WORD_ALLOWED_KEYS = new Set(['word', 'omp_bare']);

const FAMILY_RULE_KEYS = [
  'deny_commands',
  'deny_api_delete',
  'prompt_bare',
  'prompt_path_prefixes',
  'prompt_pinned',
  'prompt_flags',
  'prompt_words',
  'prompt_verbs',
  'prompt_api_flags'
];

const FAMILY_PROMPT_KEYS = [
  'prompt_bare',
  'prompt_path_prefixes',
  'prompt_pinned',
  'prompt_flags',
  'prompt_words',
  'prompt_verbs',
  'prompt_api_flags'
];

function isPlainObject(value) {
  return typeof value === 'object' && value !== null && !Array.isArray(value);
}

function typeName(value) {
  if (value === null) return 'null';
  if (Array.isArray(value)) return 'array';
  return typeof value;
}

function checkKeys(obj, allowed, required, ctx) {
  if (!isPlainObject(obj)) {
    throw new Error(`${ctx}: expected object, got ${typeName(obj)}`);
  }
  const keys = Object.keys(obj);
  const unknown = keys.filter((k) => !allowed.has(k)).sort();
  if (unknown.length > 0) {
    throw new Error(`${ctx}: unknown key(s): ${unknown.join(', ')}`);
  }
  const missing = [...required].filter((k) => !Object.hasOwn(obj, k)).sort();
  if (missing.length > 0) {
    throw new Error(`${ctx}: missing required key(s): ${missing.join(', ')}`);
  }
  return obj;
}

function checkStrList(value, ctx, { allowEmptyStr = false } = {}) {
  if (!Array.isArray(value)) {
    throw new Error(`${ctx}: expected list, got ${typeName(value)}`);
  }
  for (let i = 0; i < value.length; i += 1) {
    const item = value[i];
    if (typeof item !== 'string' || (!allowEmptyStr && item.length === 0)) {
      throw new Error(`${ctx}[${i}]: expected non-empty string, got ${JSON.stringify(item)}`);
    }
  }
  return value;
}

function checkBool(value, ctx) {
  if (typeof value !== 'boolean') {
    throw new Error(`${ctx}: expected boolean, got ${typeName(value)}`);
  }
  return value;
}

function isTruthyRule(value) {
  if (Array.isArray(value)) return value.length > 0;
  return Boolean(value);
}

/**
 * Strictly validate guardrails/spec.json so key typos fail loudly.
 */
export function validateSpec(spec) {
  const root = checkKeys(spec, TOP_ALLOWED_KEYS, new Set(['sections']), 'spec');

  if (Object.hasOwn(root, '$schema') && (typeof root.$schema !== 'string' || root.$schema.length === 0)) {
    throw new Error('spec.$schema: must be a non-empty string');
  }

  const { sections } = root;
  if (!Array.isArray(sections) || sections.length === 0) {
    throw new Error('spec.sections: must be a non-empty list');
  }

  const seenSectionIds = new Set();
  for (let idx = 0; idx < sections.length; idx += 1) {
    const ctx = `spec.sections[${idx}]`;
    const section = checkKeys(sections[idx], SECTION_ALLOWED_KEYS, new Set(['id', 'rules']), ctx);
    const secId = section.id;
    if (typeof secId !== 'string' || secId.length === 0) {
      throw new Error(`${ctx}.id: must be a non-empty string`);
    }
    if (seenSectionIds.has(secId)) {
      throw new Error(`${ctx}.id: duplicate section id ${JSON.stringify(secId)}`);
    }
    seenSectionIds.add(secId);

    if (Object.hasOwn(section, 'comment')) {
      checkStrList(section.comment, `${ctx}.comment`, { allowEmptyStr: true });
    }
    if (Object.hasOwn(section, 'footer_comment')) {
      checkStrList(section.footer_comment, `${ctx}.footer_comment`, { allowEmptyStr: true });
    }

    const { rules } = section;
    if (!Array.isArray(rules)) {
      throw new Error(`${ctx}.rules: expected list`);
    }
    for (let rIdx = 0; rIdx < rules.length; rIdx += 1) {
      const rCtx = `${ctx}.rules[${rIdx}]`;
      const rule = checkKeys(rules[rIdx], RULE_ALLOWED_KEYS, new Set(['pattern', 'action']), rCtx);
      const { pattern, action } = rule;
      if (typeof pattern !== 'string' || pattern.length === 0) {
        throw new Error(`${rCtx}.pattern: must be a non-empty string`);
      }
      if (!VALID_ACTIONS.has(action)) {
        throw new Error(`${rCtx}.action: invalid action ${JSON.stringify(action)}`);
      }
      if (Object.hasOwn(rule, 'omp_bare')) {
        const ompBare = checkBool(rule.omp_bare, `${rCtx}.omp_bare`);
        if (ompBare && !pattern.endsWith(' *')) {
          throw new Error(`${rCtx}.omp_bare: requires pattern ending with ' *': ${JSON.stringify(pattern)}`);
        }
      }
    }

    const envVars = Object.hasOwn(section, 'protected_env_vars')
      ? checkStrList(section.protected_env_vars, `${ctx}.protected_env_vars`)
      : [];
    if (rules.length === 0 && envVars.length === 0) {
      throw new Error(`${ctx}: section must define at least one rule or protected_env_vars entry`);
    }
  }

  if (Object.hasOwn(root, 'cli_families_comment')) {
    checkStrList(root.cli_families_comment, 'spec.cli_families_comment', { allowEmptyStr: true });
  }

  let apiDeleteClauses = [];
  if (Object.hasOwn(root, 'api_delete_clauses')) {
    apiDeleteClauses = checkStrList(root.api_delete_clauses, 'spec.api_delete_clauses');
  }

  if (Object.hasOwn(root, 'cli_families')) {
    const families = root.cli_families;
    if (!Array.isArray(families)) {
      throw new Error('spec.cli_families: expected list');
    }
    const seenFamilyIds = new Set();
    for (let fIdx = 0; fIdx < families.length; fIdx += 1) {
      const fCtx = `spec.cli_families[${fIdx}]`;
      const family = checkKeys(families[fIdx], FAMILY_ALLOWED_KEYS, new Set(['id', 'binaries']), fCtx);
      const famId = family.id;
      if (typeof famId !== 'string' || famId.length === 0) {
        throw new Error(`${fCtx}.id: must be a non-empty string`);
      }
      if (seenFamilyIds.has(famId)) {
        throw new Error(`${fCtx}.id: duplicate family id ${JSON.stringify(famId)}`);
      }
      seenFamilyIds.add(famId);

      const binaries = checkStrList(family.binaries, `${fCtx}.binaries`);
      if (binaries.length === 0) {
        throw new Error(`${fCtx}.binaries: must be non-empty`);
      }

      if (Object.hasOwn(family, 'comment')) {
        checkStrList(family.comment, `${fCtx}.comment`, { allowEmptyStr: true });
      }
      for (const listKey of [
        'deny_commands',
        'prompt_path_prefixes',
        'prompt_flags',
        'prompt_verbs',
        'prompt_api_flags'
      ]) {
        if (Object.hasOwn(family, listKey)) {
          checkStrList(family[listKey], `${fCtx}.${listKey}`);
        }
      }
      for (const boolKey of ['deny_api_delete', 'prompt_bare', 'prompt_pinned']) {
        if (Object.hasOwn(family, boolKey)) {
          checkBool(family[boolKey], `${fCtx}.${boolKey}`);
        }
      }
      if (family.deny_api_delete && apiDeleteClauses.length === 0) {
        throw new Error(`${fCtx}.deny_api_delete: enabled but spec.api_delete_clauses is empty`);
      }

      if (Object.hasOwn(family, 'prompt_words')) {
        const words = family.prompt_words;
        if (!Array.isArray(words)) {
          throw new Error(`${fCtx}.prompt_words: expected list`);
        }
        for (let wIdx = 0; wIdx < words.length; wIdx += 1) {
          const wCtx = `${fCtx}.prompt_words[${wIdx}]`;
          const entry = checkKeys(words[wIdx], PROMPT_WORD_ALLOWED_KEYS, new Set(['word']), wCtx);
          if (typeof entry.word !== 'string' || entry.word.length === 0) {
            throw new Error(`${wCtx}.word: must be a non-empty string`);
          }
          if (Object.hasOwn(entry, 'omp_bare')) {
            checkBool(entry.omp_bare, `${wCtx}.omp_bare`);
          }
        }
      }

      const hasAnyRules = FAMILY_RULE_KEYS.some((k) => isTruthyRule(family[k]));
      if (!hasAnyRules) {
        throw new Error(`${fCtx}: family must declare at least one deny or prompt rule`);
      }
    }
  }

  return root;
}

function yamlSingleQuote(value) {
  return `'${value.replaceAll("'", "''")}'`;
}

function addCommentLines(out, lines) {
  for (const line of lines) {
    out.push(line ? `    # ${line}\n` : '    #\n');
  }
}

/**
 * Expand validated spec.json into { claudeDeny, claudeAsk, ompPatternsLines }.
 */
export function expandSpec(rawSpec) {
  const spec = validateSpec(rawSpec);

  const claudeDeny = [];
  const claudeAsk = [];
  const ompDenyLines = [];
  const ompPromptLines = [];

  const seenClaudeDeny = new Set();
  const seenClaudeAsk = new Set();
  const seenOmp = new Set();

  function emit(pattern, action, { claude = true, omp = true } = {}) {
    if (claude) {
      const targetList = action === 'deny' ? claudeDeny : claudeAsk;
      const targetSeen = action === 'deny' ? seenClaudeDeny : seenClaudeAsk;
      if (targetSeen.has(pattern)) {
        throw new Error(`duplicate Claude ${action} pattern: ${JSON.stringify(pattern)}`);
      }
      targetSeen.add(pattern);
      targetList.push(`Bash(${pattern})`);
    }
    if (omp) {
      if (seenOmp.has(pattern)) {
        throw new Error(`duplicate OMP pattern: ${JSON.stringify(pattern)}`);
      }
      seenOmp.add(pattern);
      const targetOmp = action === 'deny' ? ompDenyLines : ompPromptLines;
      targetOmp.push(`    - match: ${yamlSingleQuote(pattern)}\n`);
      targetOmp.push(`      approval: ${OMP_APPROVAL[action]}\n`);
    }
  }

  let sectionPromptHeaderAdded = false;

  function ensureSectionPromptHeader() {
    if (!sectionPromptHeaderAdded) {
      addCommentLines(ompPromptLines, [
        "Prompt rules (emitted after every deny rule so OMP's ordered matching",
        'never lets a prompt preempt a deny on the same command).'
      ]);
      sectionPromptHeaderAdded = true;
    }
  }

  for (const section of spec.sections) {
    const denyRules = section.rules.filter((r) => r.action === 'deny');
    const askRules = section.rules.filter((r) => r.action === 'ask');
    const envVars = section.protected_env_vars ?? [];
    const hasDeny = denyRules.length > 0 || envVars.length > 0;

    if (hasDeny) {
      addCommentLines(ompDenyLines, section.comment ?? []);
      for (const rule of denyRules) {
        emit(rule.pattern, 'deny');
        if (rule.omp_bare) {
          emit(rule.pattern.slice(0, -2), 'deny', { claude: false, omp: true });
        }
      }
      for (const envVar of envVars) {
        emit(`*unset *${envVar}*`, 'deny');
      }
      for (const envVar of envVars) {
        emit(`*${envVar}=*`, 'deny');
      }
      addCommentLines(ompDenyLines, section.footer_comment ?? []);
    }

    if (askRules.length > 0) {
      ensureSectionPromptHeader();
      if (!hasDeny) {
        addCommentLines(ompPromptLines, section.comment ?? []);
      }
      for (const rule of askRules) {
        emit(rule.pattern, 'ask');
        if (rule.omp_bare) {
          emit(rule.pattern.slice(0, -2), 'ask', { claude: false, omp: true });
        }
      }
      if (!hasDeny) {
        addCommentLines(ompPromptLines, section.footer_comment ?? []);
      }
    }
  }

  const cliFamilies = spec.cli_families ?? [];
  const apiDeleteClauses = spec.api_delete_clauses ?? [];

  if (cliFamilies.length > 0) {
    const anyCliDeny = cliFamilies.some((f) => isTruthyRule(f.deny_commands) || Boolean(f.deny_api_delete));
    if (anyCliDeny) {
      addCommentLines(ompDenyLines, spec.cli_families_comment ?? []);
    }

    for (const family of cliFamilies) {
      const denyClauses = [...(family.deny_commands ?? [])];
      if (family.deny_api_delete) {
        denyClauses.push(...apiDeleteClauses);
      }
      for (const binary of family.binaries) {
        for (const clause of denyClauses) {
          emit(`*${binary} ${clause}*`, 'deny');
          emit(`*${binary} * ${clause}*`, 'deny');
          emit(`*${binary}@* ${clause}*`, 'deny');
        }
      }
    }

    for (const family of cliFamilies) {
      const hasFamilyPrompt = FAMILY_PROMPT_KEYS.some((k) => isTruthyRule(family[k]));
      if (!hasFamilyPrompt) continue;

      addCommentLines(ompPromptLines, family.comment ?? []);
      for (const binary of family.binaries) {
        if (family.prompt_bare) {
          // Claude's `Bash(*<cli>)` already matches bare `<cli>`; OMP needs both.
          emit(binary, 'ask', { claude: false, omp: true });
          emit(`*${binary}`, 'ask');
        }

        for (const prefix of family.prompt_path_prefixes ?? []) {
          emit(`*${binary} ${prefix}*`, 'ask');
        }

        if (family.prompt_pinned) {
          emit(`*${binary}@*`, 'ask');
        }

        for (const flag of family.prompt_flags ?? []) {
          emit(`*${binary} ${flag}*`, 'ask');
          emit(`*${binary} * ${flag}*`, 'ask');
        }

        for (const entry of family.prompt_words ?? []) {
          const { word } = entry;
          emit(`*${binary} ${word} *`, 'ask');
          emit(`*${binary} * ${word} *`, 'ask');
          if (entry.omp_bare) {
            // Claude's `Bash(*<cli> <word> *)` already covers the bare form.
            emit(`*${binary} ${word}`, 'ask', { claude: false, omp: true });
            emit(`*${binary} * ${word}`, 'ask', { claude: false, omp: true });
          }
        }

        for (const verb of family.prompt_verbs ?? []) {
          emit(`*${binary} ${verb}*`, 'ask');
          emit(`*${binary} * ${verb}*`, 'ask');
        }

        for (const apiFlag of family.prompt_api_flags ?? []) {
          emit(`*${binary} api *${apiFlag}`, 'ask');
          emit(`*${binary} * api *${apiFlag}`, 'ask');
        }
      }
    }
  }

  // All deny entries strictly precede all prompt entries in OMP's ordered list.
  const ompPatternsLines = ['  patterns:\n', ...ompDenyLines, ...ompPromptLines];
  return { claudeDeny, claudeAsk, ompPatternsLines };
}

export function renderClaudeSettings(existingText, deny, ask) {
  const data = JSON.parse(existingText);
  if (!isPlainObject(data)) {
    throw new Error('Claude settings must be a JSON object');
  }
  if (!isPlainObject(data.permissions)) {
    data.permissions = {};
  }
  data.permissions.deny = deny;
  data.permissions.ask = ask;
  return `${JSON.stringify(data, null, 2)}\n`;
}

function splitLinesKeepEnds(text) {
  return text.match(/[^\r\n]*(?:\r\n|\r|\n)|[^\r\n]+/g) ?? [];
}

function indentWidth(line) {
  let width = 0;
  while (width < line.length && line[width] === ' ') {
    width += 1;
  }
  return width;
}

/**
 * Replace only `bash.patterns` in OMP config.yml, preserving sibling `bash.*` keys.
 */
export function renderOmpConfig(existingText, ompPatternsLines) {
  const lines = splitLinesKeepEnds(existingText);

  let bashIdx = -1;
  for (let idx = 0; idx < lines.length; idx += 1) {
    const line = lines[idx];
    if (line === 'bash:\n' || line === 'bash:' || line.startsWith('bash: ')) {
      bashIdx = idx;
      break;
    }
  }
  if (bashIdx === -1) {
    throw new Error('OMP config has no top-level `bash:` block');
  }

  let bashEnd = bashIdx + 1;
  while (bashEnd < lines.length) {
    const line = lines[bashEnd];
    if (line.trim() === '' || line[0] === ' ' || line[0] === '\t') {
      bashEnd += 1;
    } else {
      break;
    }
  }

  let patternsIdx = -1;
  for (let idx = bashIdx + 1; idx < bashEnd; idx += 1) {
    const line = lines[idx];
    if (line.trim() === '' || line.trimStart().startsWith('#')) {
      continue;
    }
    if (
      indentWidth(line) === 2 &&
      (line === '  patterns:\n' || line === '  patterns:' || line.startsWith('  patterns: '))
    ) {
      patternsIdx = idx;
      break;
    }
  }
  if (patternsIdx === -1) {
    throw new Error('OMP config `bash:` block has no `patterns:` child');
  }

  const startIdx =
    patternsIdx > bashIdx + 1 && lines[patternsIdx - 1] === OMP_PATTERNS_MARKER ? patternsIdx - 1 : patternsIdx;

  let patternsEnd = patternsIdx + 1;
  while (patternsEnd < bashEnd) {
    const line = lines[patternsEnd];
    if (line.trim() === '' || line[0] === '\t' || indentWidth(line) > 2) {
      patternsEnd += 1;
    } else {
      break;
    }
  }

  // Keep blank separator lines before any following sibling key or top-level section.
  if (patternsEnd < lines.length) {
    while (patternsEnd > patternsIdx + 1 && lines[patternsEnd - 1].trim() === '') {
      patternsEnd -= 1;
    }
  }

  return [...lines.slice(0, startIdx), OMP_PATTERNS_MARKER, ...ompPatternsLines, ...lines.slice(patternsEnd)].join('');
}

function relativeDisplay(targetPath) {
  const rel = path.relative(REPO_ROOT, targetPath);
  if (rel && !rel.startsWith('..') && !path.isAbsolute(rel)) {
    return rel;
  }
  return targetPath;
}

const USAGE = `Usage: node guardrails/generate.mjs [options]

Generate Claude Code and OMP guardrails from guardrails/spec.json.

Options:
  --check           Fail if target files are out of date; change nothing
  --spec <path>     Path to guardrails spec JSON (default: guardrails/spec.json)
  --claude <path>   Path to Claude Code settings.json (default: home/.claude/settings.json)
  --omp <path>      Path to OMP config.yml (default: home/.omp/agent/config.yml)
  -h, --help        Show this help message
`;

export function main(argv = process.argv.slice(2)) {
  const { values } = parseArgs({
    args: argv,
    allowPositionals: false,
    options: {
      check: { type: 'boolean', default: false },
      spec: { type: 'string', default: DEFAULT_SPEC },
      claude: { type: 'string', default: DEFAULT_CLAUDE },
      omp: { type: 'string', default: DEFAULT_OMP },
      help: { type: 'boolean', short: 'h', default: false }
    }
  });

  if (values.help) {
    process.stdout.write(USAGE);
    return 0;
  }

  const specPath = path.resolve(values.spec);
  const claudePath = path.resolve(values.claude);
  const ompPath = path.resolve(values.omp);

  const spec = JSON.parse(fs.readFileSync(specPath, 'utf8'));
  const { claudeDeny, claudeAsk, ompPatternsLines } = expandSpec(spec);

  const claudeCurrent = fs.readFileSync(claudePath, 'utf8');
  const claudeExpected = renderClaudeSettings(claudeCurrent, claudeDeny, claudeAsk);

  const ompCurrent = fs.readFileSync(ompPath, 'utf8');
  const ompExpected = renderOmpConfig(ompCurrent, ompPatternsLines);

  if (values.check) {
    const stale = [];
    if (claudeCurrent !== claudeExpected) stale.push(claudePath);
    if (ompCurrent !== ompExpected) stale.push(ompPath);
    if (stale.length > 0) {
      for (const filePath of stale) {
        process.stderr.write(`${relativeDisplay(filePath)} does not match guardrails/spec.json: run make build\n`);
      }
      return 1;
    }
    return 0;
  }

  if (claudeCurrent !== claudeExpected) {
    fs.writeFileSync(claudePath, claudeExpected, 'utf8');
  }
  if (ompCurrent !== ompExpected) {
    fs.writeFileSync(ompPath, ompExpected, 'utf8');
  }
  return 0;
}

if (process.argv[1] && path.resolve(process.argv[1]) === __filename) {
  try {
    process.exitCode = main();
  } catch (err) {
    process.stderr.write(`guardrails/generate.mjs: ${err instanceof Error ? err.message : String(err)}\n`);
    process.exitCode = 1;
  }
}
