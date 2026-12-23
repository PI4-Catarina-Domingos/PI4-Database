import { createHash } from 'node:crypto';
import { readdir, readFile } from 'node:fs/promises';
import { fileURLToPath, pathToFileURL } from 'node:url';
import path from 'node:path';
import pg from 'pg';

export const AUTHORIZED_STAGING_BRANCH_ID = 'br-soft-pine-bjdi08p1';

export function validateStagingTarget(value) {
  if (!value) throw new Error('STAGING_DATABASE_URL em falta.');
  let url;
  try { url = new URL(value); } catch { throw new Error('STAGING_DATABASE_URL inválido.'); }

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
      databaseName !== 'neondb' || /[\\/\0]/.test(databaseName) ||
      value.includes('#') ||
      url.searchParams.getAll('sslmode').length !== 1 ||
      !['require', 'verify-full'].includes(url.searchParams.get('sslmode') ?? '') ||
      queryKeys.some(key => forbiddenQueryKeys.has(key.toLowerCase()) ||
        (key.toLowerCase() === 'sslmode' && key !== 'sslmode'))) {
    throw new Error('STAGING_DATABASE_URL inválido: exige Neon neondb, credenciais, branch staging e TLS seguro.');
  }
  return value;
}

export function assertStagingIdentity(databaseName, branchId) {
  if (databaseName !== 'neondb' || branchId !== AUTHORIZED_STAGING_BRANCH_ID) {
    throw new Error(`Destino Staging Neon recusado: exige neondb na branch staging autorizada (${AUTHORIZED_STAGING_BRANCH_ID}). Encontrado db=${databaseName}, branch=${branchId}`);
  }
}

export async function checkStagingPreflight(client, requireCleanLedger = true) {
  const identityRes = await client.query(
    "SELECT current_database() AS database_name, current_setting('neon.branch_id', true) AS branch_id",
  );
  const databaseName = identityRes.rows[0]?.database_name;
  const branchId = identityRes.rows[0]?.branch_id;

  if (!branchId) {
    throw new Error('Neon branch_id indisponível ou não suportado no ambiente de ligação atual. Abortando por falha de identidade (fail-closed).');
  }

  assertStagingIdentity(databaseName, branchId);

  // Check schema and tables
  const schemaCheck = await client.query(
    "SELECT 1 FROM information_schema.schemata WHERE schema_name = 'pi4'"
  );
  
  if (schemaCheck.rows.length > 0) {
    // Check ledger if required
    if (requireCleanLedger) {
      const ledgerExists = await client.query(
        "SELECT 1 FROM information_schema.tables WHERE table_schema = 'pi4' AND table_name = 'schema_migrations'"
      );
      if (ledgerExists.rows.length > 0) {
        const countRes = await client.query("SELECT count(*) AS cnt FROM pi4.schema_migrations");
        const count = parseInt(countRes.rows[0].cnt, 10);
        if (count > 0) {
          throw new Error(`Preflight falhou: ledger pi4.schema_migrations não está vazio (${count} migrações aplicadas). Instalação limpa exige ledger vazio.`);
        }
      }
    }

    // Check business data across all tables in pi4 schema using quoted identifiers safely
    const tablesRes = await client.query(`
      SELECT table_name 
      FROM information_schema.tables 
      WHERE table_schema = 'pi4' AND table_type = 'BASE TABLE' AND table_name <> 'schema_migrations'
    `);
    
    for (const row of tablesRes.rows) {
      const tableName = row.table_name;
      // Use quote_ident via parameterized query / safe formatting
      const countRes = await client.query('SELECT count(*) AS cnt FROM pi4.' + quoteIdent(tableName));
      const count = parseInt(countRes.rows[0].cnt, 10);
      if (count > 0) {
        throw new Error(`Preflight falhou: detetados dados de negócio na tabela pi4.${tableName} (${count} linhas). Staging exige estado vazio ou schema-only sem dados.`);
      }
    }
  }
}

function quoteIdent(identifier) {
  if (!/^[a-z_][a-z0-9_$]*$/i.test(identifier)) {
    throw new Error(`Identificador SQL inválido: ${identifier}`);
  }
  return `"${identifier}"`;
}

export async function migrateStaging(connectionString, directory = fileURLToPath(new URL('../migrations/', import.meta.url)), migrationTarget, options = {}) {
  const validUrl = validateStagingTarget(connectionString);
  const clientUrl = new URL(validUrl);
  clientUrl.searchParams.delete('sslmode');

  const client = new pg.Client({
    connectionString: clientUrl.toString(),
    enableChannelBinding: true,
    ssl: { rejectUnauthorized: true },
    connectionTimeoutMillis: 3000,
    statement_timeout: 10000,
  });

  await client.connect();
  try {
    await client.query('BEGIN');
    // Concurrency protection: advisory lock + exclusive transaction isolation / lock intent
    await client.query('SELECT pg_advisory_xact_lock(412027, 2)');

    // Preflight checks with strict ledger and data absence validation
    await checkStagingPreflight(client, options.requireCleanLedger ?? true);

    // If clean reconstruction is explicitly authorized, drop and recreate schema pi4 transactionally
    if (options.cleanReconstruction) {
      await client.query('DROP SCHEMA IF EXISTS pi4 CASCADE');
    }

    await client.query('CREATE SCHEMA IF NOT EXISTS pi4');
    await client.query(`CREATE TABLE IF NOT EXISTS pi4.schema_migrations (
      name text PRIMARY KEY, sha256 text NOT NULL, applied_at timestamptz NOT NULL DEFAULT now())`);

    // Lock schema_migrations table to prevent concurrent migration operations
    await client.query('LOCK TABLE pi4.schema_migrations IN EXCLUSIVE MODE');

    const names = (await readdir(directory)).filter(n => /^\d{3}_[a-z0-9_]+\.sql$/.test(n)).sort();
    if (names.length === 0) throw new Error('Sem migrações encontradas.');

    const targetIndex = migrationTarget === undefined ? names.length - 1 : names.indexOf(migrationTarget);
    if (migrationTarget !== undefined && targetIndex === -1) {
      throw new Error('migrationTarget não corresponde a uma migration existente.');
    }
    const selectedNames = names.slice(0, targetIndex + 1);

    const artifacts = new Map();
    for (const name of names) {
      const sql = await readFile(path.join(directory, name), 'utf8');
      artifacts.set(name, { sql, hash: createHash('sha256').update(sql).digest('hex') });
    }

    const existing = await client.query('SELECT name, sha256 FROM pi4.schema_migrations ORDER BY name');
    const appliedNames = new Set(existing.rows.map(r => r.name));
    for (const row of existing.rows) {
      const artifact = artifacts.get(row.name);
      if (!artifact) {
        throw new Error(`Histórico de migrações incompatível: migration desconhecida ${row.name}`);
      }
      if (row.sha256 !== artifact.hash) {
        throw new Error(`Migração aplicada foi alterada: ${row.name}`);
      }
    }

    const applied = [];
    for (const name of selectedNames) {
      if (appliedNames.has(name)) continue;
      const artifact = artifacts.get(name);
      await client.query(artifact.sql);
      await client.query('INSERT INTO pi4.schema_migrations(name, sha256) VALUES ($1, $2)', [name, artifact.hash]);
      applied.push(name);
    }

    await client.query('COMMIT');
    return applied;
  } catch (error) {
    await client.query('ROLLBACK');
    throw error;
  } finally {
    await client.end();
  }
}

if (process.argv[1] && import.meta.url === pathToFileURL(path.resolve(process.argv[1])).href) {
  try {
    const connectionString = process.env.STAGING_DATABASE_URL;
    const migrationTarget = process.argv[2];
    const cleanReconstruction = process.env.STAGING_CLEAN_RECONSTRUCTION === 'true';
    const applied = await migrateStaging(connectionString, undefined, migrationTarget, { cleanReconstruction });
    console.log(JSON.stringify({ target: 'staging', applied }));
  } catch (err) {
    console.error('MIGRATION_STAGING_FAILED:', err.message);
    process.exitCode = 1;
  }
}
