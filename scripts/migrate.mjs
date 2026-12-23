import { createHash } from 'node:crypto';
import { readdir, readFile } from 'node:fs/promises';
import { fileURLToPath, pathToFileURL } from 'node:url';
import path from 'node:path';
import pg from 'pg';

export const AUTHORIZED_NEON_BRANCH_ID = 'br-icy-hall-bjuudymk';
export const OP01_TARGET = '013_operational_collaboration.sql';
export const ODONTOGRAM_014_TARGET = '014_patient_details_odontogram.sql';
const OP01_BATCH = ['011_patients.sql', '012_operational_workflow.sql', OP01_TARGET];

export function checkOperationalBatch(pending) {
  if (pending.length && (pending.length !== OP01_BATCH.length ||
      pending.some((name, i) => name !== OP01_BATCH[i]))) {
    throw new Error('OP-01 exige a base 010 validada e o lote completo 011–013.');
  }
}

export function checkPatientOdontogramBatch(pending) {
  if (pending.length && (pending.length !== 1 || pending[0] !== ODONTOGRAM_014_TARGET)) {
    throw new Error('Migration 014 exige a base 001–013 validada e apenas 014_patient_details_odontogram.sql pendente.');
  }
}

export const MIGRATION_ALIASES = Object.freeze({
  '003_clinics_profile.sql': '006_clinics_profile.sql',
  '004_order_optional_works.sql': '007_order_optional_works.sql',
  '005_order_status.sql': '008_order_status.sql',
});

export function selectMigrationTarget(argv = [], env = process.env) {
  let commandLineTarget;
  for (let index = 0; index < argv.length; index += 1) {
    const value = argv[index];
    if (value === '--to') {
      if (commandLineTarget !== undefined || index + 1 >= argv.length) {
        throw new Error('Opção --to inválida.');
      }
      commandLineTarget = argv[index + 1];
      index += 1;
    } else if (value.startsWith('--to=')) {
      if (commandLineTarget !== undefined) throw new Error('Opção --to duplicada.');
      commandLineTarget = value.slice('--to='.length);
    } else {
      throw new Error('Argumento de migration desconhecido.');
    }
  }
  if (commandLineTarget && env.MIGRATION_TARGET && commandLineTarget !== env.MIGRATION_TARGET) {
    throw new Error('Targets de migration em conflito.');
  }
  return commandLineTarget ?? env.MIGRATION_TARGET;
}

export function assertNeonIdentity(databaseName, branchId) {
  if (databaseName !== 'neondb' || branchId !== AUTHORIZED_NEON_BRANCH_ID) {
    throw new Error('Destino Neon recusado: exige neondb na branch development autorizada.');
  }
}

export function validateMigrationNames(names, migrationTarget) {
  if (names.length === 0) throw new Error('Sem migrações.');
  const ordinals = new Set();
  for (const name of names) {
    const ordinal = name.slice(0, 3);
    if (ordinals.has(ordinal)) throw new Error(`Ordinal de migration duplicado: ${ordinal}`);
    ordinals.add(ordinal);
  }
  if (migrationTarget !== undefined && !names.includes(migrationTarget)) {
    throw new Error('MIGRATION_TARGET não corresponde a uma migration existente.');
  }
  const targetIndex = migrationTarget === undefined ? names.length - 1 : names.indexOf(migrationTarget);
  return names.slice(0, targetIndex + 1);
}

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

export function validateNeonTarget(value) {
  if (!value) throw new Error('NEON_DATABASE_URL em falta.');
  let url;
  try { url = new URL(value); } catch { throw new Error('NEON_DATABASE_URL inválido.'); }

  const queryKeys = [...url.searchParams.keys()];
  const forbiddenQueryKeys = new Set([
    'host', 'hostaddr', 'port', 'user', 'password', 'database', 'dbname',
    'ssl', 'sslcert', 'sslkey', 'sslrootcert', 'sslnegotiation', 'uselibpqcompat',
  ]);
  let databaseName = '';
  try { databaseName = decodeURIComponent(url.pathname.slice(1)); } catch { /* invalid path */ }

  if (!['postgres:', 'postgresql:'].includes(url.protocol) ||
      !url.hostname.endsWith('.neon.tech') ||
      url.hostname.split('.')[0].endsWith('-pooler') ||
      url.searchParams.getAll('channel_binding').length > 1 ||
      (url.searchParams.has('channel_binding') && url.searchParams.get('channel_binding') !== 'require') ||
      (url.port !== '' && url.port !== '5432') ||
      !url.username || !url.password ||
      !databaseName || /[\\/\0]/.test(databaseName) ||
      value.includes('#') ||
      url.searchParams.getAll('sslmode').length !== 1 ||
      !['require', 'verify-full'].includes(url.searchParams.get('sslmode') ?? '') ||
      queryKeys.some(key => forbiddenQueryKeys.has(key.toLowerCase()) ||
        (key.toLowerCase() === 'sslmode' && key !== 'sslmode'))) {
    throw new Error('NEON_DATABASE_URL inválido: exige PostgreSQL Neon, credenciais, base de dados e TLS seguro.');
  }
  return value;
}

export function selectDatabaseTarget(env = process.env) {
  const target = env.DB_TARGET ?? 'local';
  if (target === 'local') {
    return { target, connectionString: validateTarget(env.DATABASE_URL) };
  }
  if (target === 'neon') {
    return { target, connectionString: validateNeonTarget(env.NEON_DATABASE_URL) };
  }
  throw new Error('DB_TARGET inválido: usar local ou neon.');
}

export function clientConfigForTarget(target, connectionString) {
  if (target === 'local') {
    return { connectionString: validateTarget(connectionString) };
  }
  if (target === 'neon') {
    const url = new URL(validateNeonTarget(connectionString));
    // A URL não pode substituir o TLS verificado passado explicitamente ao pg.Client.
    url.searchParams.delete('sslmode');
    return { connectionString: url.toString(), enableChannelBinding: true, ssl: { rejectUnauthorized: true } };
  }
  throw new Error('DB_TARGET inválido: usar local ou neon.');
}

export async function migrate(connectionString, directory = fileURLToPath(new URL('../migrations/', import.meta.url)), target = 'local', migrationTarget) {
  if (target === 'neon' && !migrationTarget) {
    throw new Error('Neon exige o target explícito da última migration autorizada.');
  }
  const operational = target === 'neon' && migrationTarget === OP01_TARGET;
  const patientOdontogram = target === 'neon' && migrationTarget === ODONTOGRAM_014_TARGET;
  if (target === 'neon' && !operational && !patientOdontogram && !/^0(?:0[1-9]|10)_[a-z0-9_]+\.sql$/.test(migrationTarget)) {
    throw new Error('Target não autorizado para Neon development.');
  }
  const client = new pg.Client({ ...clientConfigForTarget(target, connectionString),
    connectionTimeoutMillis: 3000, statement_timeout: 10000 });
  await client.connect();
  try {
    if (target === 'neon') {
      const identity = await client.query(
        "SELECT current_database() AS database_name, current_setting('neon.branch_id', true) AS branch_id",
      );
      assertNeonIdentity(identity.rows[0]?.database_name, identity.rows[0]?.branch_id);
    }
    await client.query('BEGIN');
    await client.query('SELECT pg_advisory_xact_lock(412026, 1)');
    await client.query('CREATE SCHEMA IF NOT EXISTS pi4');
    await client.query(`CREATE TABLE IF NOT EXISTS pi4.schema_migrations (
      name text PRIMARY KEY, sha256 text NOT NULL, applied_at timestamptz NOT NULL DEFAULT now())`);
    const names = (await readdir(directory)).filter(n => /^\d{3}_[a-z0-9_]+\.sql$/.test(n)).sort();
    const selectedNames = validateMigrationNames(names, migrationTarget);
    const artifacts = new Map();
    for (const name of names) {
      const sql = await readFile(path.join(directory, name), 'utf8');
      artifacts.set(name, { sql, hash: createHash('sha256').update(sql).digest('hex') });
    }
    const existing = await client.query('SELECT name, sha256 FROM pi4.schema_migrations ORDER BY name');
    const appliedCanonical = new Set();
    const directCanonical = new Set();
    for (const row of existing.rows) {
      const canonical = artifacts.has(row.name) ? row.name : MIGRATION_ALIASES[row.name];
      const artifact = canonical ? artifacts.get(canonical) : undefined;
      if (!artifact || appliedCanonical.has(canonical)) {
        throw new Error('Histórico de migrações incompatível.');
      }
      if (row.sha256 !== artifact.hash) {
        throw new Error(`Migração aplicada foi alterada: ${row.name}`);
      }
      appliedCanonical.add(canonical);
      if (row.name === canonical) directCanonical.add(canonical);
    }
    for (const name of directCanonical) {
      const index = names.indexOf(name);
      if (names.slice(0, index).some(previous => !appliedCanonical.has(previous))) {
        throw new Error('Histórico de migrações incompatível.');
      }
    }
    if (operational) {
      checkOperationalBatch(selectedNames.filter(name => !appliedCanonical.has(name)));
    }
    if (patientOdontogram) {
      checkPatientOdontogramBatch(selectedNames.filter(name => !appliedCanonical.has(name)));
    }
    const applied = [];
    for (const name of selectedNames) {
      if (appliedCanonical.has(name)) continue;
      const artifact = artifacts.get(name);
      await client.query(artifact.sql);
      await client.query('INSERT INTO pi4.schema_migrations(name, sha256) VALUES ($1, $2)', [name, artifact.hash]);
      applied.push(name);
    }
    if (operational && applied.length) {
      await client.query(await readFile(new URL('./op01-runtime.sql', import.meta.url), 'utf8'));
    }
    await client.query('COMMIT');
    return applied;
  } catch (error) {
    await client.query('ROLLBACK');
    throw error;
  } finally { await client.end(); }
}

if (process.argv[1] && import.meta.url === pathToFileURL(path.resolve(process.argv[1])).href) {
  try {
    const { target, connectionString } = selectDatabaseTarget(process.env);
    const migrationTarget = selectMigrationTarget(process.argv.slice(2), process.env);
    const applied = await migrate(connectionString, undefined, target, migrationTarget);
    console.log(JSON.stringify({ target, applied }));
  } catch {
    console.error('MIGRATION_FAILED: verificar destino, ligação e integridade das migrações.');
    process.exitCode = 1;
  }
}
