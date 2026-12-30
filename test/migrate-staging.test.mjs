import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { readFile, readdir } from 'node:fs/promises';
import { test } from 'node:test';
import {
  AUTHORIZED_STAGING_BRANCH_ID,
  validateStagingTarget,
  assertStagingIdentity,
  migrateStaging,
  planStagingMigrations,
  checkStagingPreflight,
} from '../scripts/migrate-staging.mjs';

const stagingUrl = 'postgresql://pi4_staging_role:test-password@ep-staging-project.us-east-1.aws.neon.tech:5432/neondb?sslmode=require&channel_binding=require';

test('manifesto aprovado coincide com os bytes das 16 migrations, incluindo CRLF e 014', async () => {
  const manifest = await readFile(new URL('../scripts/staging-ledger.sql', import.meta.url), 'utf8');
  const entries = [...manifest.matchAll(/\('([0-9]{3}_[a-z0-9_]+\.sql)', '([a-f0-9]{64})'\)/g)];
  const directory = new URL('../migrations/', import.meta.url);
  const files = (await readdir(directory)).filter(name => name.endsWith('.sql')).sort();
  assert.equal(entries.length, 16);
  assert.deepEqual(entries.map(row => row[1]), files);
  for (const [, name, digest] of entries) {
    const bytes = await readFile(new URL(name, directory));
    assert.equal(createHash('sha256').update(bytes).digest('hex'), digest, name);
  }
});

test('validação Staging exige PostgreSQL, endpoint Neon, credenciais, base neondb e TLS seguro', () => {
  assert.equal(validateStagingTarget(stagingUrl), stagingUrl);
  const verifyFull = 'postgres://role:test-password@ep-staging.neon.tech/neondb?sslmode=verify-full';
  assert.equal(validateStagingTarget(verifyFull), verifyFull);

  for (const value of [
    undefined,
    '',
    'invalid',
    'mysql://role:pass@ep-staging.neon.tech/neondb?sslmode=require',
    'postgresql://role:pass@localhost/neondb?sslmode=require',
    'postgresql://role:pass@ep-staging.neon.tech/otherdb?sslmode=require',
    'postgresql://role:pass@ep-staging-pooler.neon.tech/neondb?sslmode=require',
    'postgresql://role:pass@ep-staging.neon.tech/neondb',
    'postgresql://role:pass@ep-staging.neon.tech/neondb?sslmode=disable',
    'postgresql://role:pass@ep-staging.neon.tech/neondb?sslmode=prefer',
    'postgresql://role:pass@ep-staging.neon.tech/neondb?sslmode=require&sslmode=verify-full',
    'postgresql://role:pass@ep-staging.neon.tech/neondb?sslmode=require&host=localhost',
    'postgresql://role:pass@ep-staging.neon.tech/neondb?sslmode=require&ssl=0',
    'postgresql://role:pass@ep-staging.neon.tech/neondb?sslmode=require#fragment',
    'postgresql://role@ep-staging.neon.tech/neondb?sslmode=require',
    'postgresql://role:pass@ep-staging.neon.tech:6432/neondb?sslmode=require',
    stagingUrl + '&options=-c%20neon.branch_id=other',
    stagingUrl + '&channel_binding=disable',
    stagingUrl + '&sslrootcert=system',
    stagingUrl.replace('ep-staging-project', 'not-an-endpoint'),
    'postgresql://role:pass@ep-staging.neon.tech/?sslmode=require',
  ]) {
    assert.throws(() => validateStagingTarget(value));
  }
});

test('identidade Staging aceita exclusivamente a branch staging autorizada br-soft-pine-bjdi08p1 e base neondb', () => {
  assert.doesNotThrow(() => assertStagingIdentity('neondb', AUTHORIZED_STAGING_BRANCH_ID));
  assert.throws(() => assertStagingIdentity('neondb', 'br-icy-hall-bjuudymk')); // dev branch
  assert.throws(() => assertStagingIdentity('neondb', 'br-production'));
  assert.throws(() => assertStagingIdentity('neondb', 'br-winter-night-bjwdqwt7'));
  assert.throws(() => assertStagingIdentity('other_db', AUTHORIZED_STAGING_BRANCH_ID));
});

test('identidade Staging recusa branch_id em falta ou indefinido (fail-closed)', () => {
  assert.throws(() => assertStagingIdentity('neondb', undefined));
  assert.throws(() => assertStagingIdentity('neondb', ''));
});

test('preflight falha antes de obter locks ou tocar no esquema errado', async () => {
  const statements = [];
  const client = { async query(statement) {
    statements.push(statement);
    return { rows: [{ database_name: 'neondb', branch_id: 'br-icy-hall-bjuudymk' }] };
  } };
  await assert.rejects(checkStagingPreflight(client), /Destino recusado/);
  assert.equal(statements.length, 1);
  assert.match(statements[0], /^SELECT current_database/);
});

test('opções legadas não permitem reconstrução nem omitir o ledger', async () => {
  for (const options of [{ cleanReconstruction: true }, { requireCleanLedger: false }]) {
    await assert.rejects(migrateStaging(undefined, undefined, undefined, options), /não permitida/);
  }
});

test('aplica só o sufixo pendente de um ledger ordenado e verificado', () => {
  const expected = ['001_a.sql','002_b.sql','003_c.sql'].map((name, i) => ({ name, sha256: String(i) }));
  const [a, b, c] = expected;
  assert.deepEqual(planStagingMigrations(expected, []), [a.name, b.name, c.name]);
  assert.deepEqual(planStagingMigrations(expected, [a], b.name), [b.name]);
  assert.deepEqual(planStagingMigrations(expected, expected), []);
  for (const existing of [[a, c], [a, a], [b], [{...a, sha256: 'wrong'}], [{name: 'other.sql'}]]) {
    assert.throws(() => planStagingMigrations(expected, existing));
  }
  assert.throws(() => planStagingMigrations(expected, expected, a.name), /anterior/);
  assert.throws(() => planStagingMigrations(expected, [], 'invalid.sql'));
  assert.throws(() => planStagingMigrations([a, a], []));
});
