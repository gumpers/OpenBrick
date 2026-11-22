// A stand-in for a D1 binding, backed by Node's built-in SQLite, with just the
// calls the worker makes. Tests only.

import { readFileSync } from 'node:fs';
import { DatabaseSync } from 'node:sqlite';

export function database() {
  const db = new DatabaseSync(':memory:');
  db.exec(readFileSync(new URL('../schema.sql', import.meta.url), 'utf8'));

  const statement = (sql, values = []) => ({
    bind: (...next) => statement(sql, next),
    first: async () => db.prepare(sql).get(...values) ?? null,
    all: async () => ({ results: db.prepare(sql).all(...values) }),
    run: async () => ({ meta: { changes: Number(db.prepare(sql).run(...values).changes) } }),
  });

  return { prepare: (sql) => statement(sql), raw: db };
}
