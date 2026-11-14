import { createHash } from 'node:crypto';
import { readdir, readFile } from 'node:fs/promises';
import { fileURLToPath, pathToFileURL } from 'node:url';
import path from 'node:path';
import pg from 'pg';

export function validateTarget(value) {
  if (!value) throw new Error('DATABASE_URL em falta.');
  let url;
  try { url = new URL(value); } catch { throw new Error('DATABASE_URL inválido.'); }
  if (!['postgres:', 'postgresql:'].includes(url.protocol) ||
      !['127.0.0.1', '[::1]'].includes(url.hostname) || url.search || url.hash ||
      !/^\/pi4_[a-z0-9_]+$/.test(url.pathname)) {
    throw new Error('Migrações limitadas a PostgreSQL local e bases pi4_. DIESTGV não autorizado.');
  }
  return value;
}

export async function migrate(connectionString, directory = fileURLToPath(new URL('../migrations/', import.meta.url))) {
  const client = new pg.Client({ connectionString: validateTarget(connectionString),
    connectionTimeoutMillis: 3000, statement_timeout: 10000 });
  await client.connect();
  try {
    await client.query('BEGIN');
    await client.query('SELECT pg_advisory_xact_lock(412026, 1)');
    await client.query('CREATE SCHEMA IF NOT EXISTS pi4');
    await client.query(`CREATE TABLE IF NOT EXISTS pi4.schema_migrations (
      name text PRIMARY KEY, sha256 text NOT NULL, applied_at timestamptz NOT NULL DEFAULT now())`);
    const names = (await readdir(directory)).filter(n => /^\d{3}_[a-z0-9_]+\.sql$/.test(n)).sort();
    if (names.length === 0) throw new Error('Sem migrações.');
    const existing = await client.query('SELECT name, sha256 FROM pi4.schema_migrations ORDER BY name');
    if (existing.rows.some((r, i) => r.name !== names[i])) throw new Error('Histórico de migrações incompatível.');
    const applied = [];
    for (const name of names) {
      const sql = await readFile(path.join(directory, name), 'utf8');
      const hash = createHash('sha256').update(sql).digest('hex');
      const previous = existing.rows.find(r => r.name === name);
      if (previous) {
        if (previous.sha256 !== hash) throw new Error(`Migração aplicada foi alterada: ${name}`);
        continue;
      }
      await client.query(sql);
      await client.query('INSERT INTO pi4.schema_migrations(name, sha256) VALUES ($1, $2)', [name, hash]);
      applied.push(name);
    }
    await client.query('COMMIT');
    return applied;
  } catch (error) {
    await client.query('ROLLBACK');
    throw error;
  } finally { await client.end(); }
}

if (process.argv[1] && import.meta.url === pathToFileURL(path.resolve(process.argv[1])).href) {
  try { console.log(JSON.stringify({ applied: await migrate(process.env.DATABASE_URL) })); }
  catch { console.error('MIGRATION_FAILED: verificar destino local, ligação e integridade das migrações.'); process.exitCode = 1; }
}
