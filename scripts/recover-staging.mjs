// One-off reconciliation for the empty parent-schema clone. Never drop or adopt the old schema.
import { createHash } from 'node:crypto';
import { readFile } from 'node:fs/promises';
import { resolve } from 'node:path';
import { pathToFileURL } from 'node:url';
import {
  AUTHORIZED_STAGING_BRANCH_ID, assertStagingIdentity, installStagingInTransaction, stagingClient,
} from './migrate-staging.mjs';

const inventorySQL = await readFile(new URL('./staging-inventory.sql', import.meta.url), 'utf8');
const archiveChecks = await readFile(new URL('./staging-archive-checks.sql', import.meta.url), 'utf8');
const archive = 'pi4_before_recovery_20261228';
const expectedTables = [
  'admin_audit_events', 'auth_sessions', 'clinic_memberships', 'clinics', 'collaborator_permissions',
  'doctor_clinics', 'doctors', 'orders', 'patients', 'production_documents', 'production_eligibilities',
  'production_event_reasons', 'production_events', 'production_notes', 'production_notifications',
  'production_workflows', 'schema_migrations', 'stage_executions', 'stage_pauses', 'user_roles',
  'users', 'work_stages', 'work_type_stages', 'work_types', 'works',
];
const newTables = ['tooth_definitions', 'patient_odontogram', 'work_teeth', 'site_revisions', 'site_media', 'access_events'];

class Refusal extends Error {}
function requireState(ok, message) {
  if (!ok) throw new Refusal(message);
}

async function identity(client) {
  const { rows: [s] } = await client.query(
    "SELECT current_database() db, current_setting('neon.branch_id',true) branch, " +
    "current_user = 'neondb_owner' AND session_user = current_user AS owner, " +
    "has_database_privilege(current_database(),'CREATE') AS can_create, " +
    "to_regnamespace($1) IS NULL AND to_regrole('pi4_runtime_staging') IS NULL AS initial, " +
    "current_setting('server_version_num')::int / 10000 AS major", [archive]);
  assertStagingIdentity(s.db, s.branch);
  requireState(s.owner && s.can_create && s.initial && s.major === 18,
    'Conta, versão de PostgreSQL, arquivo ou role incompatíveis.');
  return s;
}

async function inventory(client) {
  const { rows: [s] } = await client.query(inventorySQL);
  requireState(s && s.dedicated && s.owned_and_plain && s.inherited_usage === 1 && s.schema_grants === 1,
    'Proprietário, ACL ou isolamento do schema divergente.');
  requireState(!s.boundary_edges && !s.unexpected_objects && !s.external_code,
    'Dependências externas ou objetos desconhecidos.');
  const o = s.objects;
  requireState(JSON.stringify(s.tables) === JSON.stringify(expectedTables) &&
    o.table === 25 && o.view === 4 && o.function === 20 && o.procedure === 2 &&
    o.trigger === 175 && o['table constraint'] === 257 && o.index === 85,
    'Inventário diferente do clone de staging aprovado.');
  return s;
}

// Identifiers are exclusively constants above. Never return table contents.
async function requireEmpty(client, schema, tables) {
  const checks = tables.map(t => 'EXISTS (SELECT 1 FROM ONLY ' + schema + '.' + t + ')');
  const { rows: [row] } = await client.query('SELECT ' + checks.join(' OR ') + ' AS occupied');
  requireState(!row.occupied, 'Dados ou histórico presentes. Reconstrução recusada.');
}

async function verifyInstallation(client, schemaId, applied) {
  const { rows: [s] } = await client.query(
    "SELECT to_regnamespace($1)::oid::text = $2 AS retained, " +
    "NOT has_schema_privilege('pi4_runtime_development',$1,'USAGE') AND " +
    "NOT has_schema_privilege('pi4_runtime_development','pi4','USAGE') AS isolated, " +
    "(SELECT count(*) FROM pi4.tooth_definitions) = 52 AS catalog, " +
    "(SELECT count(*) FROM pi4.schema_migrations) = 16 AND NOT EXISTS (" +
    "(SELECT name,sha256 FROM pi4.schema_migrations EXCEPT ALL SELECT * FROM pg_temp.pi4_expected_migrations) UNION ALL " +
    "(SELECT * FROM pg_temp.pi4_expected_migrations EXCEPT ALL SELECT name,sha256 FROM pi4.schema_migrations)) AS exact",
    [archive, schemaId]);
  requireState(applied.length === 16 && s.retained && s.isolated && s.catalog && s.exact,
    'Falha ao validar arquivo, isolamento, catálogo ou ledger.');
  await requireEmpty(client, archive, expectedTables);
  await requireEmpty(client, 'pi4', [...expectedTables, ...newTables].filter(
    t => !['schema_migrations','tooth_definitions'].includes(t)));
}

export async function recoverStaging(client, args) {
  const inspect = args.length === 1 && args[0] === '--inspect';
  requireState(inspect || (args.length === 3 && args[0] === '--apply' &&
    args[1] === AUTHORIZED_STAGING_BRANCH_ID && /^[a-f0-9]{64}$/.test(args[2])),
    'Exige --inspect ou --apply com branch e impressão do inventário.');
  requireState(client.getTransactionStatus() === 'I', 'A ligação deve estar livre de transações.');
  await client.query(inspect ? 'BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY' : 'BEGIN');
  try {
    await client.query("SET LOCAL search_path=pg_catalog,pg_temp; SET LOCAL row_security=off; SET LOCAL lock_timeout='5s'");
    const target = await identity(client);
    if (!inspect) {
      await client.query('SELECT pg_advisory_xact_lock(412027, 2)');
      await inventory(client);
      // Lock before the final READ COMMITTED snapshot, including the ledger and all business tables.
      await client.query('LOCK TABLE ' + expectedTables.map(t => 'ONLY pi4.' + t).join(', ') +
        ' IN ACCESS EXCLUSIVE MODE');
      await identity(client);
    }
    const state = await inventory(client);
    await requireEmpty(client, 'pi4', expectedTables);
    const fingerprint = createHash('sha256').update(JSON.stringify([target, state])).digest('hex');
    if (inspect) {
      await client.query('ROLLBACK');
      return { branch: target.branch, database: target.db, emptyTables: state.tables.length,
        objects: state.objects, externalEdges: state.boundary_edges, externalCode: state.external_code,
        unexpectedObjects: state.unexpected_objects, fingerprint };
    }
    requireState(fingerprint === args[2], 'Inventário alterado desde a leitura.');
    await client.query('ALTER SCHEMA pi4 RENAME TO ' + archive);
    // Schema USAGE alone does not remove copied object or column grants.
    // Only the archived objects in this transaction are affected. No ALTER ROLE or DROP.
    await client.query('REVOKE USAGE ON SCHEMA ' + archive + ' FROM pi4_runtime_development');
    await client.query('REVOKE ALL ON ALL TABLES IN SCHEMA ' + archive + ' FROM pi4_runtime_development, PUBLIC');
    await client.query('REVOKE EXECUTE ON ALL ROUTINES IN SCHEMA ' + archive + ' FROM pi4_runtime_development, PUBLIC');
    await client.query(archiveChecks);
    const applied = await installStagingInTransaction(client, undefined, '016_access_events.sql');
    await verifyInstallation(client, state.schema_id, applied);
    await client.query('COMMIT');
    return { branch: target.branch, archive, installed: applied.length };
  } catch (error) {
    await client.query('ROLLBACK');
    throw error;
  }
}

if (process.argv[1] && import.meta.url === pathToFileURL(resolve(process.argv[1])).href) {
  let client;
  try {
    const uri = process.env.STAGING_DATABASE_URL;
    client = stagingClient(uri);
    requireState(new URL(uri).username === 'neondb_owner' && !process.env.STAGING_CLEAN_RECONSTRUCTION,
      'Exige a conta de gestão e nenhuma opção de reconstrução legada.');
    await client.connect();
    console.log(JSON.stringify(await recoverStaging(client, process.argv.slice(2))));
  } catch (error) {
    console.error('STAGING_RECOVERY_REFUSED', error instanceof Refusal ? error.message : error.code ?? 'PREFLIGHT');
    process.exitCode = 1;
  } finally {
    if (client) await client.end();
  }
}
