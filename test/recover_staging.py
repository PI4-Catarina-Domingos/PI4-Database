"""Focused recovery test. Only a disposable PostgreSQL 18 instance on IPv4 loopback."""
import os
from pathlib import Path
import runpy
import secrets
import subprocess

import psycopg
from psycopg import sql

ROOT = Path(__file__).resolve().parents[1]
BRANCH = "br-soft-pine-bjdi08p1"
RUNTIME = "pi4_runtime_staging"
ADMIN = "neondb_owner"
ARCHIVE = "pi4_before_recovery_20261228"
RUN = """
import pg from 'pg';
import { recoverStaging } from './scripts/recover-staging.mjs';
import { applyStagingMigrations } from './scripts/migrate-staging.mjs';
const db = new pg.Client({host: '127.0.0.1', port: Number(process.env.PGPORT),
  database: 'neondb', user: 'neondb_owner', ssl: false});
await db.connect();
const [action, ...args] = process.argv.slice(1);
try {
  if (action === 'normal') {
    console.log(JSON.stringify(await applyStagingMigrations(db)));
  } else {
    if (action === 'fault') {
      // Trigger a real PostgreSQL error after migration 016 DDL, before its ledger insert.
      const query = db.query.bind(db);
      db.query = (text, params) => params?.[0] === '016_access_events.sql'
        ? query('SELECT 1 / 0') : query(text, params);
    }
    const result = await recoverStaging(db, args);
    console.log(result.fingerprint ?? result.installed);
  }
} catch (e) {
  console.error(e.code ?? e.message);
  process.exitCode = 1;
} finally { await db.end(); }
"""


def exercise(port, owner_password, bootstrap):
    admin_pw = secrets.token_hex(32)
    server = dict(host="127.0.0.1", port=port, connect_timeout=5, autocommit=True)
    with psycopg.connect(**server, user=bootstrap, password=owner_password, dbname="postgres") as owner:
        assert owner.info.server_version // 10000 == 18
        assert owner.execute("SELECT inet_server_addr()::text").fetchone()[0] == "127.0.0.1/32"
        owner.execute(sql.SQL("CREATE ROLE neondb_owner LOGIN PASSWORD {}").format(sql.Literal(admin_pw)))
        owner.execute("CREATE ROLE pi4_runtime_development NOLOGIN")
        owner.execute("CREATE DATABASE neondb OWNER neondb_owner")

    def node(*args, refusal=None):
        result = subprocess.run(["node", "--input-type=module", "-e", RUN, *args], cwd=ROOT,
                                env=dict(os.environ, PGPASSWORD=admin_pw, PGPORT=str(port)),
                                capture_output=True, timeout=40, encoding="utf-8")
        error = result.stderr.replace(admin_pw, "[redacted]")
        if refusal:
            assert result.returncode and refusal in error, error
        else:
            assert result.returncode == 0, error
        return result.stdout.strip()

    with psycopg.connect(**server, user=ADMIN, password=admin_pw, dbname="neondb") as db:
        def scalar(stmt):
            return db.execute(stmt).fetchone()[0]

        node("run", "--inspect", refusal="Destino recusado")
        # Only the bootstrap role of this loopback cluster emulates the provider's branch setting.
        with psycopg.connect(**server, user=bootstrap, password=owner_password, dbname="postgres") as owner:
            owner.execute(sql.SQL("ALTER DATABASE neondb SET neon.branch_id={}").format(sql.Literal(BRANCH)))
        with db.transaction():
            db.execute("CREATE SCHEMA pi4")
            db.execute("CREATE TABLE pi4.schema_migrations(name text PRIMARY KEY, sha256 text NOT NULL,"
                       " applied_at timestamptz NOT NULL DEFAULT now())")
            for path in sorted((ROOT / "migrations").glob("*.sql"))[:13]:
                db.execute(path.read_text(encoding="utf-8"))
            db.execute("GRANT USAGE ON SCHEMA pi4 TO pi4_runtime_development")
            db.execute("GRANT SELECT, UPDATE(name) ON pi4.clinics TO pi4_runtime_development")
            db.execute("GRANT EXECUTE ON ALL ROUTINES IN SCHEMA pi4 TO pi4_runtime_development, PUBLIC")
        original = scalar("SELECT 'pi4'::regnamespace::oid")
        original_table = scalar("SELECT 'pi4.patients'::regclass::oid")
        assert scalar("SELECT count(*) FROM pg_tables WHERE schemaname='pi4'") == 25
        node("normal", refusal="reconciliação manual")
        print("PASS wrong identity and normal migrator refusal for the empty schema-only clone")
        stamp = node("run", "--inspect")
        apply = ["--apply", BRANCH, stamp]
        node("run", "--apply", BRANCH, "0"*64, refusal="Inventário alterado")
        node("run", "--apply", "wrong", stamp, refusal="Exige --inspect")
        print("PASS missing branch approval and changed fingerprint rejected")

        db.execute("INSERT INTO pi4.clinics(id,name) VALUES(gen_random_uuid(),'synthetic')")
        node("run", *apply, refusal="Dados ou histórico")
        db.execute("DELETE FROM pi4.clinics")
        db.execute("CREATE SCHEMA outside_test")
        db.execute("CREATE VIEW outside_test.dependent AS SELECT id FROM pi4.clinics")
        node("run", *apply, refusal="isolamento")
        db.execute("DROP VIEW outside_test.dependent; DROP SCHEMA outside_test")
        db.execute("CREATE FUNCTION public.outside_fn() RETURNS integer LANGUAGE sql "
                   "AS 'SELECT count(*)::int FROM pi4.clinics'")
        node("run", *apply, refusal="Dependências externas")
        db.execute("DROP FUNCTION public.outside_fn()")
        print("PASS business data, external view and external function rejected")

        stamp = node("run", "--inspect")
        apply = ["--apply", BRANCH, stamp]
        node("fault", *apply, refusal="22012")
        assert scalar("SELECT 'pi4'::regnamespace::oid") == original
        assert scalar("SELECT 'pi4.patients'::regclass::oid") == original_table
        assert scalar("SELECT count(*) FROM pi4.schema_migrations") == 0
        assert scalar("SELECT count(*) FROM pg_tables WHERE schemaname='pi4'") == 25
        assert scalar(f"SELECT to_regnamespace('{ARCHIVE}') IS NULL AND to_regclass('pi4.access_events') IS NULL")
        assert scalar("SELECT has_schema_privilege('pi4_runtime_development','pi4','USAGE')")
        assert scalar("SELECT has_column_privilege('pi4_runtime_development','pi4.clinics','name','UPDATE')")
        print("PASS real failure at 016 rolled back schema, original OIDs, ACL and empty ledger")

        assert node("run", *apply) == "16"
        assert scalar(f"SELECT '{ARCHIVE}'::regnamespace::oid") == original
        assert scalar(f"SELECT '{ARCHIVE}.patients'::regclass::oid") == original_table
        assert scalar(f"SELECT count(*) FROM {ARCHIVE}.schema_migrations") == 0
        assert scalar(f"SELECT NOT has_schema_privilege('pi4_runtime_development','{ARCHIVE}','USAGE')")
        # A fresh connection picks up the emulated branch setting from ALTER DATABASE.
        with psycopg.connect(**server, user=ADMIN, password=admin_pw, dbname="neondb") as verified:
            verified.execute((ROOT / "scripts/staging-archive-checks.sql").read_text(encoding="utf-8"))
        assert scalar("SELECT count(*) FROM pg_tables WHERE schemaname='pi4'") == 31
        assert scalar("SELECT count(*) FROM pi4.schema_migrations") == 16
        assert scalar("SELECT count(*) FROM pi4.tooth_definitions") == 52
        assert scalar("SELECT count(*) FROM pi4.patient_odontogram") == 0
        assert scalar(f"SELECT to_regrole('{RUNTIME}') IS NULL")
        node("run", *apply, refusal="incompatíveis")
        assert node("normal") == "[]"
        print("PASS archive retained, 16 verified migrations, 52 FDI, empty odontogram, no role, replay safe")


if __name__ == "__main__":
    if not __debug__:
        raise SystemExit("Assertions required")
    for key in list(os.environ):
        if key.startswith(("PG", "NEON_", "PI4_", "STAGING_", "DJANGO_", "RENDER")) or key == "DATABASE_URL":
            del os.environ[key]
    helpers = runpy.run_path(str(ROOT.parent / "PI4-Django/scripts/test-abd-postgres.py"))
    with helpers["cluster"]() as (port, password):
        exercise(port, password, helpers["OWNER"])
