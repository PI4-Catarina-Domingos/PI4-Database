import assert from 'node:assert/strict';
import { test } from 'node:test';
import {
  AUTHORIZED_NEON_BRANCH_ID,
  MIGRATION_ALIASES,
  migrate,
  checkOperationalBatch,
  checkPatientOdontogramBatch,
  ODONTOGRAM_014_TARGET,
  OP01_TARGET,
  assertNeonIdentity,
  clientConfigForTarget,
  selectDatabaseTarget,
  selectMigrationTarget,
  validateNeonTarget,
  validateMigrationNames,
  validateTarget,
} from '../scripts/migrate.mjs';

const localUrl = 'postgresql://pi4_migrator:test-password@127.0.0.1:5432/pi4_dev';
const neonUrl = 'postgresql://pi4_role:test-password@ep-project.us-east-1.aws.neon.tech:5432/neondb?sslmode=require&channel_binding=require';

test('seleciona local por omissão e não valida a URL Neon não selecionada', () => {
  assert.deepEqual(selectDatabaseTarget({ DATABASE_URL: localUrl, NEON_DATABASE_URL: 'invalid' }), {
    target: 'local',
    connectionString: localUrl,
  });
});

test('destino local explícito exige DATABASE_URL e não recorre à URL Neon', () => {
  assert.equal(selectDatabaseTarget({ DB_TARGET: 'local', DATABASE_URL: localUrl }).target, 'local');
  assert.throws(() => selectDatabaseTarget({ DB_TARGET: 'local', NEON_DATABASE_URL: neonUrl }),
    /DATABASE_URL em falta/);
});

test('destino Neon seleciona apenas NEON_DATABASE_URL, sem fallback local', () => {
  assert.deepEqual(selectDatabaseTarget({ DB_TARGET: 'neon', DATABASE_URL: localUrl, NEON_DATABASE_URL: neonUrl }), {
    target: 'neon',
    connectionString: neonUrl,
  });
  assert.throws(() => selectDatabaseTarget({ DB_TARGET: 'neon', DATABASE_URL: localUrl }),
    /NEON_DATABASE_URL em falta/);
  assert.throws(() => selectDatabaseTarget({ DB_TARGET: 'remote', DATABASE_URL: localUrl, NEON_DATABASE_URL: neonUrl }),
    /DB_TARGET inválido/);
});

test('validação local aceita apenas PostgreSQL loopback e bases pi4_*', () => {
  assert.equal(validateTarget(localUrl), localUrl);
  for (const value of [
    undefined,
    '',
    'invalid',
    'mysql://user:pass@127.0.0.1:5432/pi4_dev',
    'postgresql://user:pass@database.example/pi4_dev',
    'postgresql://user:pass@127.0.0.1:5432/postgres',
    localUrl + '?sslmode=require',
    localUrl + '#fragment',
  ]) {
    assert.throws(() => validateTarget(value));
  }
});

test('validação Neon exige PostgreSQL, endpoint Neon, credenciais, base e TLS seguro', () => {
  assert.equal(validateNeonTarget(neonUrl), neonUrl);
  const verifyFull = 'postgres://role:test-password@ep-project.neon.tech/neondb?sslmode=verify-full';
  assert.equal(validateNeonTarget(verifyFull), verifyFull);

  for (const value of [
    undefined,
    '',
    'invalid',
    'mysql://role:pass@ep-project.neon.tech/neondb?sslmode=require',
    'postgresql://role:pass@localhost/neondb?sslmode=require',
    'postgresql://role:pass@database.example/neondb?sslmode=require',
    'postgresql://role:pass@ep-project-pooler.us-east-1.aws.neon.tech/neondb?sslmode=require',
    'postgresql://role:pass@ep-project.neon.tech/neondb',
    'postgresql://role:pass@ep-project.neon.tech/neondb?sslmode=disable',
    'postgresql://role:pass@ep-project.neon.tech/neondb?sslmode=prefer',
    'postgresql://role:pass@ep-project.neon.tech/neondb?sslmode=require&sslmode=verify-full',
    'postgresql://role:pass@ep-project.neon.tech/neondb?sslmode=require&host=localhost',
    'postgresql://role:pass@ep-project.neon.tech/neondb?sslmode=require&ssl=0',
    'postgresql://role:pass@ep-project.neon.tech/neondb?sslmode=require#fragment',
    'postgresql://role@ep-project.neon.tech/neondb?sslmode=require',
    'postgresql://role:pass@ep-project.neon.tech:6432/neondb?sslmode=require',
    'postgresql://role:pass@ep-project.neon.tech/?sslmode=require',
  ]) {
    assert.throws(() => validateNeonTarget(value));
  }
});

test('cliente Neon força validação TLS e remove sslmode que poderia substituir a configuração', () => {
  const clientConfig = clientConfigForTarget('neon', neonUrl);
  const clientUrl = new URL(clientConfig.connectionString);
  assert.equal(clientConfig.enableChannelBinding, true);
  assert.throws(() => validateNeonTarget(neonUrl.replace('channel_binding=require', 'channel_binding=disable')));
  assert.deepEqual(clientConfig.ssl, { rejectUnauthorized: true });
  assert.equal(clientUrl.searchParams.has('sslmode'), false);
  assert.equal(clientUrl.searchParams.get('channel_binding'), 'require');
});

test('cliente local mantém a URL e não ativa opções TLS remotas', () => {
  assert.deepEqual(clientConfigForTarget('local', localUrl), { connectionString: localUrl });
});

test('target de migration aceita CLI ou ambiente sem ambiguidades', () => {
  assert.equal(selectMigrationTarget(['--to', '004_doctors_status.sql'], {}), '004_doctors_status.sql');
  assert.equal(selectMigrationTarget(['--to=005_admin_audit.sql'], {}), '005_admin_audit.sql');
  assert.equal(selectMigrationTarget([], { MIGRATION_TARGET: '004_doctors_status.sql' }), '004_doctors_status.sql');
  assert.throws(() => selectMigrationTarget(['--to'], {}));
  assert.throws(() => selectMigrationTarget(['--unknown'], {}));
  assert.throws(() => selectMigrationTarget(['--to=004_doctors_status.sql'], { MIGRATION_TARGET: '005_admin_audit.sql' }));
});

test('plano recusa ordinais duplicados e targets inexistentes', () => {
  const names = ['001_base.sql', '002_auth.sql', '003_doctors.sql', '004_doctors_status.sql'];
  assert.deepEqual(validateMigrationNames(names, '003_doctors.sql'), names.slice(0, 3));
  assert.throws(() => validateMigrationNames(['001_base.sql', '003_a.sql', '003_b.sql']));
  assert.throws(() => validateMigrationNames(names, '005_missing.sql'));
});

test('aliases preservam ledgers com nomes anteriores após renumeração', () => {
  assert.deepEqual(MIGRATION_ALIASES, {
    '003_clinics_profile.sql': '006_clinics_profile.sql',
    '004_order_optional_works.sql': '007_order_optional_works.sql',
    '005_order_status.sql': '008_order_status.sql',
  });
});

test('identidade Neon aceita exclusivamente a branch development autorizada', () => {
  assert.doesNotThrow(() => assertNeonIdentity('neondb', AUTHORIZED_NEON_BRANCH_ID));
  assert.throws(() => assertNeonIdentity('neondb', 'br-production'));
  assert.throws(() => assertNeonIdentity('other', AUTHORIZED_NEON_BRANCH_ID));
});

test('Neon exige um limite explícito antes de ligar', async () => {
  await assert.rejects(migrate(neonUrl, undefined, 'neon'), /target explícito/);
});

test('Neon recusa lotes OP-01 incompletos e migrations futuras antes da ligação', async () => {
  for (const name of [
    '011_patients.sql',
    '012_operational_workflow.sql',
    '014_future.sql',
    '015_site_revisions.sql',
    '016_access_events.sql',
  ]) {
    await assert.rejects(migrate(neonUrl, undefined, 'neon', name), /não autorizado/);
  }
});

test('Migration 014 na Neon aceita apenas base 001–013 completa ou repetição', () => {
  checkPatientOdontogramBatch([ODONTOGRAM_014_TARGET]);
  checkPatientOdontogramBatch([]);
  for (const pending of [
    ['013_operational_collaboration.sql', ODONTOGRAM_014_TARGET],
    ['014_other.sql'],
    [ODONTOGRAM_014_TARGET, '015_site_revisions.sql'],
    ['015_site_revisions.sql'],
  ]) {
    assert.throws(() => checkPatientOdontogramBatch(pending), /Migration 014 exige/);
  }
});

test('OP-01 na Neon aceita apenas atualização completa desde 010 ou repetição', () => {
  const batch = ['011_patients.sql', '012_operational_workflow.sql', OP01_TARGET];
  checkOperationalBatch(batch);
  checkOperationalBatch([]);
  for (const pending of [['010_abd_api.sql', ...batch], batch.slice(1), [OP01_TARGET], [...batch].reverse()]) {
    assert.throws(() => checkOperationalBatch(pending), /lote completo/);
  }
});
