"""Report baseline DDL that can undo migrations during the CI database replay."""
from __future__ import annotations

import argparse
from collections import Counter
from dataclasses import dataclass
from pathlib import Path
import re

from atomic_migration_apply import Refusal, split_sql
from check_pass2_routine_supersession import (
    _lookup_signature,
    _split_top_level_commas,
    read_applied_migrations,
)

IDENT = r'(?:"(?:[^"]|"")*"|[a-z_][\w$]*)'
NAME = rf'{IDENT}(?:\s*\.\s*{IDENT})?'
COMMENTS = re.compile(r'\s*(?:--[^\n]*(?:\n|$)|/\*.*?\*/)', re.S)
CREATE = re.compile(r'create\s+(?:or\s+replace\s+)?(table|function|procedure)\s+(if\s+not\s+exists\s+)?', re.I)
DROP = re.compile(r'drop\s+(table|function|procedure|routine)\s+(?:if\s+exists\s+)?(.*?)(?:\s+(?:cascade|restrict))?$', re.I | re.S)
POLICY = re.compile(rf'(create|alter|drop)\s+policy\s+(?:if\s+exists\s+)?({IDENT})\s+on\s+({NAME})', re.I)
RLS = re.compile(rf'alter\s+table\s+(?:if\s+exists\s+)?(?:only\s+)?({NAME})\s+(enable|disable|force|no\s+force)\s+row\s+level\s+security\b', re.I)
ACL = re.compile(r'(grant|revoke)\s+(grant\s+option\s+for\s+)?(.+?)\s+on\s+(.+?)\s+(?:from|to)\s+(.+?)(?:\s+(?:cascade|restrict|with\s+grant\s+option))?$', re.I | re.S)
ROUTINE_TARGET = re.compile(rf'({NAME})\s*\(', re.I)

EXPECTED_FAILURES = Counter({
    (name, 'function public.is_style_guide_source_pdf(text, text) does not exist'): 1
    for name in ('public.claim_pdf_backfill_batch', 'public.compute_primary_sort_tier')
})


@dataclass(frozen=True)
class Change:
    kind: str
    name: str
    action: str
    detail: str = ''
    conditional: bool = False


def identifier(value: str) -> str:
    return value[1:-1].replace('""', '"') if value.startswith('"') else value.lower()


def qualified_name(value: str) -> str:
    parts = [identifier(part) for part in re.findall(IDENT, value, re.I)]
    return '.'.join(parts if len(parts) > 1 else ['public', *parts])


def object_name(value: str, kind: str) -> str:
    if kind == 'table':
        return qualified_name(value)
    head, separator, args = value.partition('(')
    if not separator:
        return qualified_name(head)
    # Use the existing replay planner's PostgreSQL identity-argument rules.
    signature = _lookup_signature(f'{qualified_name(head)}({args}', kind)
    return re.sub(r'\s*,\s*', ', ', signature).lower()


def routine_target(statement: str) -> str:
    match = ROUTINE_TARGET.match(statement)
    if not match:
        raise ValueError("missing routine signature")
    depth = 1
    # Defaults can contain nested expressions and quoted text.
    for token in re.finditer(r"'(?:[^']|'')*'|\"(?:[^\"]|\"\")*\"|[()]", statement[match.end():]):
        if token[0] == '(':
            depth += 1
        elif token[0] == ')':
            depth -= 1
            if depth == 0:
                return statement[:match.end() + token.end()]
    raise ValueError('unterminated routine signature')


def access_changes(match: re.Match):
    action, grant_option, privileges, targets, roles = match.groups()
    if grant_option:
        return  # The baseline grants privileges without grant options.
    kind_match = re.match(r'(table|function|procedure|routine)\s+', targets, re.I)
    kind = kind_match[1].lower() if kind_match else 'table'
    if kind == 'routine':
        kind = 'function'
    targets = targets[kind_match.end():] if kind_match else targets
    broad = re.fullmatch(r'all\s+(tables|functions|procedures|routines)\s+in\s+schema\s+(.+)', targets, re.I | re.S)
    if broad:
        kinds = ['function', 'procedure'] if broad[1].lower() == 'routines' else [broad[1].lower()[:-1]]
        objects = [(item, identifier(schema) + '.*') for item in kinds for schema in _split_top_level_commas(broad[2])]
    else:
        objects = [(kind, object_name(target, kind)) for target in _split_top_level_commas(targets)
                   if re.fullmatch(NAME + (r'(?:\s*\(.*\))?' if kind != 'table' else ''), target, re.I | re.S)]
    permissions = [' '.join(p.lower().split()).removesuffix(' privileges') for p in _split_top_level_commas(privileges)]
    for item, name in objects:
        for role in _split_top_level_commas(roles):
            for privilege in permissions:
                if re.fullmatch(IDENT, role, re.I) and re.fullmatch(r'[a-z]+', privilege):
                    yield Change(item, name, action.lower(), f'{privilege} to {identifier(role)}')


def changes(sql: str, *, baseline: bool = False):
    for statement in split_sql(sql):
        while comment := COMMENTS.match(statement):
            statement = statement[comment.end():]
        if baseline:
            # The baseline protects its CREATE POLICY statements with duplicate_object.
            statement = re.sub(r'^do\s+\$bootstrap\$\s+begin\s+', '', statement, flags=re.I)
        if match := CREATE.match(statement):
            kind = match[1].lower()
            rest = statement[match.end():]
            target = re.match(NAME, rest, re.I)[0] if kind == 'table' else routine_target(rest)
            yield Change(kind, object_name(target, kind), 'create', conditional=bool(match[2]))
        elif match := DROP.match(statement):
            kind = 'function' if match[1].lower() == 'routine' else match[1].lower()
            for target in _split_top_level_commas(match[2]):
                yield Change(kind, object_name(target, kind), 'drop')
        elif match := POLICY.match(statement):
            yield Change('table', qualified_name(match[3]), match[1].lower(), f'policy {identifier(match[2])}', baseline)
        elif match := RLS.match(statement):
            action = ' '.join(match[2].lower().split())
            yield Change('table', qualified_name(match[1]), action, 'force RLS' if 'force' in action else 'RLS')
        elif match := ACL.match(statement):
            yield from access_changes(match)


def affects(event, base):
    if event.kind != base.kind:
        return False
    if event.name.endswith('.*'):
        if not base.name.startswith(event.name[:-1]):
            return False
    elif event.name != base.name and event.name != base.name.partition('(')[0]:
        return False
    if event.action == 'drop' and not event.detail:
        return True
    if event.detail == base.detail:
        return True
    return event.action in {'grant', 'revoke'} and (
        event.detail == f"all to {base.detail.partition(' to ')[2]}"
    )


def can_override(event, base):
    if base.action == 'grant':
        return event.action in {'revoke', 'drop'}
    if base.conditional:
        return event.action == 'drop'
    return event.action != base.action or base.action == 'create'


def overlaps(baseline, pass1, pass2, cleanup=()):
    # Last relevant statement wins within a pass. A CREATE OR REPLACE does
    # not reset grants, so it cannot mask a REVOKE on the same routine.
    result = {}
    for base in baseline:
        candidates = [(source, event) for source, event in pass1 if affects(event, base)]
        if not candidates:
            continue
        source, event = candidates[-1]
        if not can_override(event, base):
            continue
        if any(affects(repair, base) and not repair.conditional and (
            # The existing order repair restores a later pass-1 routine
            # definition over an older pass-2 definition.
            base.kind == 'table' or repair_source > source or repair_source == ''
        ) for repair_source, repair in pass2 + [('', repair) for repair in cleanup]):
            continue
        detail = f': {base.detail}' if event.detail and base.detail else ''
        result.setdefault((base.kind, base.name), set()).add(f'{source} ({event.action}{detail})')
    return result


def baseline_failures(sql, log):
    # psql reports a statement's closing line. Map the failures to the actual
    # routine declarations, so moving lines or receiving two unrelated errors
    # cannot accidentally satisfy the expectation.
    locations = {}
    for match in re.finditer(r'^CREATE OR REPLACE FUNCTION (' + NAME + r')\(.*?^\$function\$;', sql, re.M | re.S | re.I):
        locations[sql.count('\n', 0, match.end()) + 1] = qualified_name(match[1])
    errors = Counter()
    for match in re.finditer(r'^psql:.*?:(?:(\d+):\s*)?\s*(?:ERROR|FATAL):\s*(.+)$', log, re.M):
        line = int(match[1]) if match[1] else 0
        errors[locations.get(line, f'line {line}' if line else 'psql'), match[2].strip()] += 1
    return errors


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--baseline', type=Path, required=True)
    parser.add_argument('--applied', type=Path, required=True)
    parser.add_argument('--failed-pass1', type=Path, required=True)
    parser.add_argument('--migrations', type=Path, default=Path('supabase/migrations'))
    parser.add_argument('--cleanup', type=Path)
    parser.add_argument('--log', type=Path)
    parser.add_argument('--summary', type=Path)
    args = parser.parse_args()

    sql = args.baseline.read_text(encoding='utf-8')
    failed = read_applied_migrations(args.failed_pass1)
    passes = ([], [])
    unreadable = []
    for name in sorted(read_applied_migrations(args.applied)):
        try:
            events = list(changes((args.migrations / name).read_text(encoding='utf-8-sig')))
        except (Refusal, ValueError):
            unreadable.append(name)
        else:
            passes[name in failed].extend((name, event) for event in events)
    cleanup = list(changes(args.cleanup.read_text(encoding='utf-8'))) if args.cleanup else []
    found = overlaps(list(changes(sql, baseline=True)), *passes, cleanup)

    lines = ['## CI baseline checks (advisory)', '', f'Baseline overrides: **{len(found)}**.']
    for (kind, name), evidence in sorted(found.items()):
        lines.append(f'- {kind} `{name}` — ' + ', '.join(sorted(evidence)))
    if found:
        print(f'::warning title=CI baseline overrides::{len(found)} object(s). See the job summary.')
    if unreadable:
        print('::warning title=Incomplete CI baseline scan::Some applied migrations could not be parsed. See the job summary.')
        lines.extend(['', 'Could not parse: ' + ', '.join(unreadable)])
    if args.log:
        errors = baseline_failures(sql, args.log.read_text(encoding='utf-8', errors='replace'))
        extra, missing = errors - EXPECTED_FAILURES, EXPECTED_FAILURES - errors
        lines.extend(['', f'Baseline statement errors: **{errors.total()}**.'])
        if extra or missing:
            print('::warning title=CI baseline errors differ from expected::See the job summary.')
        for label, entries in [('Unexpected', extra), ('Expected but absent', missing)]:
            for (routine, message), count in sorted(entries.items()):
                lines.append(f'- {label} ({count}) — `{routine}`: {message}')
    output = '\n'.join(lines) + '\n'
    print(output)
    if args.summary:
        with args.summary.open('a', encoding='utf-8') as stream:
            stream.write(output)


if __name__ == '__main__':
    main()
