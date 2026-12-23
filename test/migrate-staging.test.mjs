import assert from 'node:assert/strict';
import { test } from 'node:test';
import {
  AUTHORIZED_STAGING_BRANCH_ID,
  validateStagingTarget,
  assertStagingIdentity,
} from '../scripts/migrate-staging.mjs';

const stagingUrl = 'postgresql://pi4_staging_role:test-password@ep-staging-project.us-east-1.aws.neon.tech:5432/neondb?sslmode=require&channel_binding=require';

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
    'postgresql://role:pass@ep-staging.neon.tech/?sslmode=require',
  ]) {
    assert.throws(() => validateStagingTarget(value));
  }
});

test('identidade Staging aceita exclusivamente a branch staging autorizada br-soft-pine-bjdi08p1 e base neondb', () => {
  assert.doesNotThrow(() => assertStagingIdentity('neondb', AUTHORIZED_STAGING_BRANCH_ID));
  assert.throws(() => assertStagingIdentity('neondb', 'br-icy-hall-bjuudymk')); // dev branch
  assert.throws(() => assertStagingIdentity('neondb', 'br-production'));
  assert.throws(() => assertStagingIdentity('other_db', AUTHORIZED_STAGING_BRANCH_ID));
});

test('identidade Staging recusa branch_id em falta ou indefinido (fail-closed)', () => {
  assert.throws(() => assertStagingIdentity('neondb', undefined));
  assert.throws(() => assertStagingIdentity('neondb', ''));
});
