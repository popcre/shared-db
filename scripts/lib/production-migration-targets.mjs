import { execFileSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const scripts = fileURLToPath(new URL('..', import.meta.url));
let foreignProductionVersions;

export function isForeignToProduction(path) {
  const version = /^supabase\/migrations\/(\d{14})_[^/]+\.sql$/.exec(path)?.[1];
  if (!version) return false;
  // The production lane's registry is authoritative. Unregistered migrations
  // stay in scope regardless of their filenames or comments.
  foreignProductionVersions ??= new Set(JSON.parse(execFileSync('python', [
    '-c',
    'import json,sys;sys.path.insert(0,sys.argv[1]);from production_migration_guard import FOREIGN_TARGET_MIGRATIONS,foreign_target_entry;print(json.dumps([v for v in FOREIGN_TARGET_MIGRATIONS if foreign_target_entry(v,"production")]))',
    scripts,
  ], { encoding: 'utf8', timeout: 10_000 })));
  return foreignProductionVersions.has(version);
}
