import { createHash } from 'node:crypto';
import { readdir, readFile } from 'node:fs/promises';
import { fileURLToPath, pathToFileURL } from 'node:url';
import path from 'node:path';
import pg from 'pg';
import { validateMigrationNames } from './migrate.mjs';

const migrationsDirectory = fileURLToPath(new URL('../migrations/', import.meta.url));

export const AUTHORIZED_STAGING_BRANCH_ID = 'br-soft-pine-bjdi08p1';

export function validateStagingTarget(value) {
  if (!value) throw new Error('STAGING_DATABASE_URL em falta.');
  let url;
  try { url = new URL(value); } catch { throw new Error('STAGING_DATABASE_URL inválido.'); }

  const queryKeys = [...url.searchParams.keys()];
  if (!['postgres:', 'postgresql:'].includes(url.protocol) ||
      !/^ep-[a-z0-9-]+(?:\.[a-z0-9-]+)*\.neon\.tech$/.test(url.hostname) ||
      url.hostname.split('.')[0].endsWith('-pooler') ||
      (url.port && url.port !== '5432') || !url.username || !url.password ||
      url.pathname !== '/neondb' || value.includes('#') ||
      queryKeys.some(key => !['sslmode', 'channel_binding'].includes(key)) ||
      url.searchParams.getAll('sslmode').length !== 1 ||
      !['require', 'verify-full'].includes(url.searchParams.get('sslmode')) ||
      url.searchParams.getAll('channel_binding').length > 1 ||
      (url.searchParams.has('channel_binding') && url.searchParams.get('channel_binding') !== 'require')) {
    throw new Error('STAGING_DATABASE_URL inválido: exige Neon direto, neondb e TLS seguro.');
  }
  return value;
}

export function assertStagingIdentity(databaseName, branchId) {
  if (databaseName !== 'neondb' || branchId !== AUTHORIZED_STAGING_BRANCH_ID) {
    throw new Error('Destino recusado: exige neondb na branch staging autorizada.');
  }
}

export async function checkStagingPreflight(client) {
  const { rows: [identity] } = await client.query(
    "SELECT current_database() AS database_name, current_setting('neon.branch_id', true) AS branch_id",
  );
  assertStagingIdentity(identity?.database_name, identity?.branch_id);
  await client.query('SELECT pg_advisory_xact_lock(412027, 2)');
  const { rows: [state] } = await client.query(`
    SELECT to_regclass('pi4.schema_migrations') IS NOT NULL AS ledger,
      EXISTS (SELECT FROM pg_class WHERE relnamespace = to_regnamespace('pi4')
              AND relkind IN ('r','p','v','m','S','f') AND relname <> 'schema_migrations')
      OR EXISTS (SELECT FROM pg_proc WHERE pronamespace = to_regnamespace('pi4')) AS populated
  `);
  let existing = [];
  if (state.ledger) {
    await client.query('LOCK TABLE pi4.schema_migrations IN EXCLUSIVE MODE');
    existing = (await client.query('SELECT name, sha256 FROM pi4.schema_migrations ORDER BY name')).rows;
  }
  if (state.populated !== (existing.length > 0)) {
    throw new Error('Esquema e ledger incompatíveis. Exige reconciliação manual, sem reconstrução.');
  }
  return existing;
}

export function planStagingMigrations(expected, existing, target) {
  const names = expected.map(row => row.name);
  const selected = validateMigrationNames(names, target);
  if (existing.length > selected.length) throw new Error('Target anterior ao ledger atual.');
  for (const [i, row] of existing.entries()) {
    if (row.name !== names[i]) throw new Error('Ledger desconhecido ou com lacunas.');
    if (row.sha256 !== expected[i].sha256) throw new Error('Checksum incompatível no ledger.');
  }
  return selected.slice(existing.length);
}

// Use one transaction for the checked-out SQL and the corresponding ledger entries.
// The local integration test supplies its own isolated connection. Identity checks always run.
export async function applyStagingMigrations(client, directory = migrationsDirectory, target) {
  await client.query('BEGIN');
  try {
    const pending = await installStagingInTransaction(client, directory, target);
    await client.query('COMMIT');
    return pending;
  } catch (error) {
    await client.query('ROLLBACK');
    throw error;
  }
}

// Recovery must include the schema rename, full installation and postconditions in one commit.
// The same identity, ledger, file and checksum checks run on both paths.
export async function installStagingInTransaction(client, directory = migrationsDirectory, target) {
  if (client.getTransactionStatus() !== 'T') throw new Error('Transação de staging obrigatória.');
  await client.query('SET LOCAL search_path = pg_catalog, pi4, pg_temp');
  const existing = await checkStagingPreflight(client);
  await client.query(await readFile(new URL('./staging-ledger.sql', import.meta.url), 'utf8'));
  const expected = (await client.query('SELECT * FROM pg_temp.pi4_expected_migrations ORDER BY name')).rows;
  const files = (await readdir(directory)).filter(n => n.endsWith('.sql')).sort();
  if (files.length !== expected.length || files.some((file, i) => file !== expected[i].name)) {
    throw new Error('Ficheiros de migration diferentes do manifesto de staging.');
  }
  const pending = planStagingMigrations(expected, existing, target);
  const artifacts = new Map();
  for (const { name, sha256 } of expected) {
    const sql = await readFile(path.join(directory, name));
    if (createHash('sha256').update(sql).digest('hex') !== sha256) {
      throw new Error('Checksum local incompatível: ' + name);
    }
    artifacts.set(name, { sql: sql.toString('utf8'), sha256 });
  }

  // A verified replay must not scan business data. Never adopt an untracked schema.
  if (pending.length && existing.length) {
    const tables = await client.query(`
      SELECT quote_ident(relname) AS name FROM pg_class
      WHERE relnamespace = to_regnamespace('pi4') AND relkind IN ('r','p')
        AND relname NOT IN ('schema_migrations', 'tooth_definitions')
    `);
    for (const { name } of tables.rows) {
      if ((await client.query('SELECT 1 FROM pi4.' + name + ' LIMIT 1')).rowCount) {
        throw new Error('Staging contém dados de negócio. Atualização automática recusada.');
      }
    }
  }
  if (!existing.length) {
    await client.query('CREATE SCHEMA IF NOT EXISTS pi4');
    await client.query(`CREATE TABLE IF NOT EXISTS pi4.schema_migrations (
      name text PRIMARY KEY, sha256 text NOT NULL, applied_at timestamptz NOT NULL DEFAULT now())`);
  }
  for (const name of pending) {
    const { sql, sha256 } = artifacts.get(name);
    await client.query(sql);
    await client.query('INSERT INTO pi4.schema_migrations(name, sha256) VALUES ($1, $2)', [name, sha256]);
  }
  return pending;
}

export function stagingClient(connectionString) {
  const url = new URL(validateStagingTarget(connectionString));
  // Do not let connection-string options or inherited PGOPTIONS override TLS or identity.
  return new pg.Client({
    host: url.hostname, port: 5432, database: 'neondb',
    user: decodeURIComponent(url.username), password: decodeURIComponent(url.password),
    options: '-c search_path=pg_catalog,pi4,pg_temp',
    enableChannelBinding: true,
    ssl: { rejectUnauthorized: true },
    connectionTimeoutMillis: 3000,
    statement_timeout: 10000,
  });
}

export async function migrateStaging(connectionString, directory, migrationTarget, options = {}) {
  if (options.cleanReconstruction || options.requireCleanLedger === false) {
    throw new Error('Reconstrução ou omissão das validações não permitida.');
  }
  const client = stagingClient(connectionString);
  await client.connect();
  try {
    return await applyStagingMigrations(client, directory, migrationTarget);
  } finally {
    await client.end();
  }
}

if (process.argv[1] && import.meta.url === pathToFileURL(path.resolve(process.argv[1])).href) {
  try {
    if (process.argv.length > 3) throw new Error('Aceita apenas um alvo de migration.');
    const applied = await migrateStaging(process.env.STAGING_DATABASE_URL, undefined, process.argv[2], {
      cleanReconstruction: process.env.STAGING_CLEAN_RECONSTRUCTION === 'true',
    });
    console.log(JSON.stringify({ target: 'staging', applied }));
  } catch (err) {
    console.error('MIGRATION_STAGING_FAILED', err.code ?? 'PREFLIGHT');
    process.exitCode = 1;
  }
}
