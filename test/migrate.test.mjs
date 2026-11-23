import assert from 'node:assert/strict';
import { test } from 'node:test';
import {
  clientConfigForTarget,
  selectDatabaseTarget,
  validateNeonTarget,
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
  assert.deepEqual(clientConfig.ssl, { rejectUnauthorized: true });
  assert.equal(clientUrl.searchParams.has('sslmode'), false);
  assert.equal(clientUrl.searchParams.get('channel_binding'), 'require');
});

test('cliente local mantém a URL e não ativa opções TLS remotas', () => {
  assert.deepEqual(clientConfigForTarget('local', localUrl), { connectionString: localUrl });
});
