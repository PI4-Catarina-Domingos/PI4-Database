import assert from 'node:assert/strict';
import { randomBytes, randomUUID } from 'node:crypto';
import { access, copyFile, mkdir, readFile, unlink, writeFile } from 'node:fs/promises';
import net from 'node:net';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { spawnSync } from 'node:child_process';
import pg from 'pg';

import { migrate } from './migrate.mjs';

const root = fileURLToPath(new URL('../', import.meta.url));
const postgresBin = process.env.POSTGRES_BIN ?? 'D:\\PostgreSQL\\18\\bin';
const executable = name => path.join(postgresBin, name + (process.platform === 'win32' ? '.exe' : ''));
for (const name of ['initdb', 'pg_ctl', 'createdb']) await access(executable(name));

const runRoot = path.join(root, '.test-postgres', 'doctors-' + randomBytes(12).toString('hex'));
const dataDir = path.join(runRoot, 'data');
const migrationsDir = path.join(runRoot, 'migrations');
const passwordFile = path.join(runRoot, 'bootstrap-password.txt');
const password = randomBytes(32).toString('hex');
await mkdir(migrationsDir, { recursive: true });
await writeFile(passwordFile, password, { flag: 'wx', mode: 0o600 });

for (const name of ['001_order_capture.sql', '002_auth_sessions.sql', '003_doctors.sql']) {
  await copyFile(path.join(root, 'migrations', name), path.join(migrationsDir, name));
}
await copyFile(
  path.join(root, 'proposals', '004_doctors_status.sql'),
  path.join(migrationsDir, '004_doctors_status.sql'),
);
await copyFile(
  path.join(root, 'proposals', '005_admin_audit.sql'),
  path.join(migrationsDir, '005_admin_audit.sql'),
);

const listener = net.createServer();
await new Promise((resolve, reject) => {
  listener.once('error', reject);
  listener.listen(0, '127.0.0.1', resolve);
});
const port = listener.address().port;
await new Promise(resolve => listener.close(resolve));

function run(program, args, env = process.env) {
  const result = spawnSync(program, args, {
    cwd: root,
    env,
    stdio: 'inherit',
    windowsHide: true,
  });
  if (result.error || result.status !== 0) throw new Error('Falhou: ' + path.basename(program));
}

async function rejectsWithCode(promise, code) {
  await assert.rejects(promise, error => error.code === code);
}

let started = false;
try {
  run(executable('initdb'), [
    '-D', dataDir, '-U', 'pi4test', '--auth=scram-sha-256',
    '--pwfile=' + passwordFile, '--encoding=UTF8', '--locale=C',
  ]);
  run(executable('pg_ctl'), [
    '-D', dataDir, '-l', path.join(runRoot, 'postgres.log'),
    '-o', `-h 127.0.0.1 -p ${port}`, '-t', '20', '-w', 'start',
  ]);
  started = true;
  run(executable('createdb'), ['-h', '127.0.0.1', '-p', String(port), '-U', 'pi4test', '-w', 'pi4_test'], {
    ...process.env,
    PGPASSWORD: password,
  });

  const connection = `postgresql://pi4test:${password}@127.0.0.1:${port}/pi4_test`;
  const ownerPassword = randomBytes(32).toString('hex');
  const ownerConnection = `postgresql://pi4_release_test_owner:${ownerPassword}@127.0.0.1:${port}/pi4_test`;
  const bootstrap = new pg.Client({ connectionString: connection });
  await bootstrap.connect();
  try {
    await bootstrap.query(
      `CREATE ROLE pi4_release_test_owner LOGIN CREATEROLE NOSUPERUSER PASSWORD '${ownerPassword}'`,
    );
    await bootstrap.query('ALTER DATABASE pi4_test OWNER TO pi4_release_test_owner');
  } finally {
    await bootstrap.end();
  }
  assert.deepEqual(await migrate(ownerConnection, migrationsDir, 'local', '004_doctors_status.sql'), [
    '001_order_capture.sql',
    '002_auth_sessions.sql',
    '003_doctors.sql',
    '004_doctors_status.sql',
  ]);
  const gateClient = new pg.Client({ connectionString: connection });
  await gateClient.connect();
  try {
    const gated = await gateClient.query(
      "SELECT to_regclass('pi4.admin_audit_events') AS audit_table",
    );
    assert.deepEqual(gated.rows, [{ audit_table: null }]);
  } finally {
    await gateClient.end();
  }
  assert.deepEqual(
    await migrate(ownerConnection, migrationsDir, 'local', '005_admin_audit.sql'),
    ['005_admin_audit.sql'],
  );
  assert.deepEqual(await migrate(ownerConnection, migrationsDir), []);

  const client = new pg.Client({ connectionString: connection });
  await client.connect();
  try {
    const columns = await client.query(`
      SELECT table_name, column_name, is_nullable
      FROM information_schema.columns
      WHERE table_schema='pi4'
        AND (
          (table_name IN ('doctors','doctor_clinics') AND column_name='active')
          OR (table_name='doctors' AND column_name IN ('email','phone','license_number','specialty'))
        )
      ORDER BY table_name, column_name
    `);
    assert.deepEqual(columns.rows, [
      { table_name: 'doctor_clinics', column_name: 'active', is_nullable: 'NO' },
      { table_name: 'doctors', column_name: 'active', is_nullable: 'NO' },
      { table_name: 'doctors', column_name: 'email', is_nullable: 'NO' },
      { table_name: 'doctors', column_name: 'license_number', is_nullable: 'NO' },
      { table_name: 'doctors', column_name: 'phone', is_nullable: 'NO' },
      { table_name: 'doctors', column_name: 'specialty', is_nullable: 'NO' },
    ]);

    const clinicId = randomUUID();
    const doctorId = randomUUID();
    await client.query('INSERT INTO pi4.clinics(id,name) VALUES ($1,$2)', [clinicId, 'Clínica sintética']);
    await client.query(`
      INSERT INTO pi4.doctors(id,name,email,phone,license_number,specialty)
      VALUES ($1,$2,$3,$4,$5,$6)
    `, [doctorId, 'Médico sintético', 'doctor@example.test', '210000000', 'OMD-SYNTH', 'Geral']);
    await client.query(`
      INSERT INTO pi4.doctor_clinics(id,doctor_id,clinic_id)
      VALUES ($1,$2,$3)
    `, [randomUUID(), doctorId, clinicId]);
    await rejectsWithCode(
      client.query(`
        INSERT INTO pi4.doctors(id,name,email,phone,license_number,specialty)
        VALUES ($1,$2,$3,$4,$5,$6)
      `, [randomUUID(), 'Duplicado', 'other@example.test', '210000001', ' omd-synth ', 'Geral']),
      '23505',
    );

    const actorId = randomUUID();
    await client.query(`
      INSERT INTO pi4.users(id,email,display_name,password_hash)
      VALUES ($1,$2,$3,$4)
    `, [actorId, 'actor@example.test', 'Administrador sintético', 'x'.repeat(40)]);

    const validation = await client.query(`
      SELECT
        pi4.admin_audit_changed_fields_valid('DOCTOR', 'CREATE', '["name","email"]') AS create_doctor,
        pi4.admin_audit_changed_fields_valid('USER', 'ROLE_CHANGE', '["role_code","clinic_id"]') AS role_change,
        pi4.admin_audit_changed_fields_valid('COLLABORATOR', 'PASSWORD_RESET', '[]') AS password_reset,
        pi4.admin_audit_changed_fields_valid('DOCTOR', 'CLINIC_ASSOCIATIONS_CHANGE', '["clinic_ids"]') AS clinics
    `);
    assert.deepEqual(validation.rows[0], {
      create_doctor: true,
      role_change: true,
      password_reset: true,
      clinics: true,
    });

    const invalidEvents = [
      ['DOCTOR', 'UPDATE', { name: true }],
      ['DOCTOR', 'UPDATE', ['name', 7]],
      ['DOCTOR', 'UPDATE', ['name', 'name']],
      ['DOCTOR', 'UPDATE', ['unknown']],
      ['DOCTOR', 'UPDATE', ['active']],
      ['DOCTOR', 'PASSWORD_RESET', []],
      ['USER', 'PASSWORD_RESET', ['email']],
      ['USER', 'ROLE_CHANGE', ['clinic_id']],
      ['COLLABORATOR', 'CREATE', []],
    ];
    for (const [entityType, operation, changedFields] of invalidEvents) {
      await rejectsWithCode(client.query(`
        INSERT INTO pi4.admin_audit_events(
          id,actor_user_id,entity_type,entity_id,operation,changed_fields
        ) VALUES ($1,$2,$3,$4,$5,$6::jsonb)
      `, [randomUUID(), actorId, entityType, doctorId, operation, JSON.stringify(changedFields)]), '23514');
    }

    const auditId = randomUUID();
    await client.query(`
      INSERT INTO pi4.admin_audit_events(
        id,actor_user_id,entity_type,entity_id,operation,changed_fields
      ) VALUES ($1,$2,'DOCTOR',$3,'CREATE','["name","email","phone","license_number","specialty","active"]')
    `, [auditId, actorId, doctorId]);
    await rejectsWithCode(
      client.query('UPDATE pi4.admin_audit_events SET entity_id=$1 WHERE id=$2', [randomUUID(), auditId]),
      '23514',
    );
    await rejectsWithCode(
      client.query('DELETE FROM pi4.admin_audit_events WHERE id=$1', [auditId]),
      '23514',
    );
    await rejectsWithCode(client.query('TRUNCATE pi4.admin_audit_events'), '23514');
    await client.query('SET session_replication_role=replica');
    try {
      await rejectsWithCode(
        client.query('UPDATE pi4.admin_audit_events SET entity_id=$1 WHERE id=$2', [randomUUID(), auditId]),
        '23514',
      );
    } finally {
      await client.query('SET session_replication_role=origin');
    }
    const preserved = await client.query(`
      SELECT entity_id, outcome, occurred_at IS NOT NULL AS has_occurred_at
      FROM pi4.admin_audit_events
      WHERE id=$1
    `, [auditId]);
    assert.deepEqual(preserved.rows, [{
      entity_id: doctorId,
      outcome: 'SUCCEEDED',
      has_occurred_at: true,
    }]);

    const publicAclSql = `
      SELECT
        EXISTS (
          SELECT 1
          FROM pg_database database_record
          CROSS JOIN LATERAL aclexplode(
            COALESCE(database_record.datacl, acldefault('d', database_record.datdba))
          ) acl
          WHERE database_record.datname = 'pi4_test'
            AND acl.grantee = 0
            AND acl.privilege_type = 'TEMPORARY'
        ) AS public_temporary,
        EXISTS (
          SELECT 1
          FROM pg_namespace namespace_record
          CROSS JOIN LATERAL aclexplode(
            COALESCE(namespace_record.nspacl, acldefault('n', namespace_record.nspowner))
          ) acl
          WHERE namespace_record.nspname = 'public'
            AND acl.grantee = 0
            AND acl.privilege_type = 'CREATE'
        ) AS public_schema_create,
        COALESCE((
          SELECT jsonb_agg(p.oid::regprocedure::text ORDER BY p.oid::regprocedure::text)
          FROM pg_proc p
          JOIN pg_namespace n ON n.oid = p.pronamespace
          CROSS JOIN LATERAL aclexplode(COALESCE(p.proacl, acldefault('f', p.proowner))) acl
          WHERE n.nspname = 'pi4'
            AND acl.grantee = 0
            AND acl.privilege_type = 'EXECUTE'
        ), '[]'::jsonb) AS public_function_executes
    `;
    const publicAclBefore = await client.query(publicAclSql);

    const roleProposal = await readFile(
      path.join(root, 'proposals', '2026-12-01-neon-runtime-role.sql'),
      'utf8',
    );
    const blockStartMarker = '-- ISOLATED_TEST_BEGIN:';
    const blockEndMarker = '-- ISOLATED_TEST_END';
    const markerIndex = roleProposal.indexOf(blockStartMarker);
    const blockStart = roleProposal.indexOf('BEGIN;', markerIndex);
    const blockEnd = roleProposal.indexOf(blockEndMarker, blockStart);
    assert.ok(markerIndex >= 0 && blockStart >= 0 && blockEnd > blockStart);
    const localRoleSql = roleProposal.slice(blockStart, blockEnd).replaceAll('neondb', 'pi4_test');
    const runtimePassword = randomBytes(32).toString('hex');
    const owner = new pg.Client({ connectionString: ownerConnection });
    await owner.connect();
    try {
      await owner.query(localRoleSql);
      const membership = await owner.query(`
        SELECT member::regrole::text, admin_option, inherit_option, set_option
        FROM pg_auth_members
        WHERE roleid = 'pi4_runtime_development'::regrole
      `);
      assert.deepEqual(membership.rows, [{
        member: 'pi4_release_test_owner',
        admin_option: true,
        inherit_option: false,
        set_option: false,
      }]);
      await owner.query(
        `ALTER ROLE pi4_runtime_development LOGIN PASSWORD '${runtimePassword}'`,
      );
    } finally {
      await owner.end();
    }
    const publicAclAfter = await client.query(publicAclSql);
    assert.deepEqual(publicAclAfter.rows, publicAclBefore.rows);

    const effectiveResiduals = await client.query(`
      SELECT
        has_database_privilege('pi4_runtime_development', 'pi4_test', 'TEMPORARY') AS effective_temporary,
        has_schema_privilege('pi4_runtime_development', 'public', 'CREATE') AS effective_public_create,
        EXISTS (
          SELECT 1
          FROM pg_database database_record
          CROSS JOIN LATERAL aclexplode(
            COALESCE(database_record.datacl, acldefault('d', database_record.datdba))
          ) acl
          JOIN pg_roles role_record ON role_record.oid = acl.grantee
          WHERE database_record.datname = 'pi4_test'
            AND role_record.rolname = 'pi4_runtime_development'
            AND acl.privilege_type = 'TEMPORARY'
        ) AS direct_temporary
    `);
    assert.deepEqual(effectiveResiduals.rows, [{
      effective_temporary: publicAclBefore.rows[0].public_temporary,
      effective_public_create: false,
      direct_temporary: false,
    }]);

    const runtime = new pg.Client({
      connectionString: `postgresql://pi4_runtime_development:${runtimePassword}@127.0.0.1:${port}/pi4_test`,
    });
    await runtime.connect();
    try {
      const runtimeAuditId = randomUUID();
      await runtime.query(`
        INSERT INTO pi4.admin_audit_events(
          id,actor_user_id,entity_type,entity_id,operation,changed_fields
        ) VALUES ($1,$2,'DOCTOR',$3,'UPDATE','["name"]')
      `, [runtimeAuditId, actorId, doctorId]);
      const runtimeEvent = await runtime.query(`
        SELECT outcome, occurred_at IS NOT NULL AS has_occurred_at
        FROM pi4.admin_audit_events WHERE id=$1
      `, [runtimeAuditId]);
      assert.deepEqual(runtimeEvent.rows, [{ outcome: 'SUCCEEDED', has_occurred_at: true }]);

      await rejectsWithCode(runtime.query(`
        INSERT INTO pi4.admin_audit_events(
          id,actor_user_id,entity_type,entity_id,operation,changed_fields,occurred_at
        ) VALUES ($1,$2,'DOCTOR',$3,'UPDATE','["name"]','2000-01-01')
      `, [randomUUID(), actorId, doctorId]), '42501');
      await rejectsWithCode(runtime.query(`
        INSERT INTO pi4.admin_audit_events(
          id,actor_user_id,entity_type,entity_id,operation,changed_fields,outcome
        ) VALUES ($1,$2,'DOCTOR',$3,'UPDATE','["name"]','SUCCEEDED')
      `, [randomUUID(), actorId, doctorId]), '42501');
      await rejectsWithCode(runtime.query(`
        INSERT INTO pi4.admin_audit_events(
          id,actor_user_id,entity_type,entity_id,operation,changed_fields
        ) VALUES ($1,$2,'DOCTOR',$3,'UPDATE','["active"]')
      `, [randomUUID(), actorId, doctorId]), '23514');
      await rejectsWithCode(
        runtime.query('UPDATE pi4.admin_audit_events SET entity_id=$1 WHERE id=$2', [randomUUID(), auditId]),
        '42501',
      );
      await rejectsWithCode(runtime.query('DELETE FROM pi4.admin_audit_events WHERE id=$1', [auditId]), '42501');
      await rejectsWithCode(runtime.query('TRUNCATE pi4.admin_audit_events'), '42501');
      await rejectsWithCode(runtime.query('SELECT * FROM pi4.schema_migrations'), '42501');
      await rejectsWithCode(runtime.query('CREATE TABLE pi4.unauthorized(id integer)'), '42501');
      if (effectiveResiduals.rows[0].effective_temporary) {
        await runtime.query('CREATE TEMP TABLE inherited_public_temporary(id integer)');
        await runtime.query('DROP TABLE inherited_public_temporary');
      } else {
        await rejectsWithCode(runtime.query('CREATE TEMP TABLE unauthorized(id integer)'), '42501');
      }
      const runtimeValidation = await runtime.query(
        "SELECT pi4.admin_audit_changed_fields_valid('DOCTOR','UPDATE','[\"name\"]') AS valid",
      );
      assert.deepEqual(runtimeValidation.rows, [{ valid: true }]);
    } finally {
      await runtime.end();
    }
  } finally {
    await client.end();
  }
  console.log('PASS: propostas 004/005, auditoria append-only e role mínimo validados em PostgreSQL isolada.');
} finally {
  try {
    if (started) run(executable('pg_ctl'), ['-D', dataDir, '-m', 'fast', '-w', 'stop']);
  } finally {
    await unlink(passwordFile);
    console.log('Artefactos locais preservados (ignorados por Git): ' + runRoot);
  }
}
