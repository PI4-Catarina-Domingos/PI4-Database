"""Exercise the actual staging runner, psql script and Django guard on disposable PG18 only."""
import gc
import os
import runpy
import secrets
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

import psycopg
from psycopg import sql

ROOT = Path(__file__).resolve().parents[1]
DJANGO = ROOT.parent / "PI4-Django"
HELPERS = runpy.run_path(str(DJANGO / "scripts/test-abd-postgres.py"))
BIN = Path(os.environ.get("POSTGRES_BIN", r"D:\PostgreSQL\18\bin" if os.name == "nt" else "/usr/local/pgsql/bin"))
ROLE = "pi4_runtime_staging"
BRANCH = "br-soft-pine-bjdi08p1"

# The runner still performs the real identity check. Only the ephemeral server
# below emulates the Neon setting. No CLI flag permits a local or alternate URI.
RUN_MIGRATOR = """
import pg from 'pg';
import { applyStagingMigrations } from './scripts/migrate-staging.mjs';
const db = new pg.Client({host: '127.0.0.1', port: Number(process.env.PGPORT),
  database: 'neondb', user: 'pi4test', ssl: false});
await db.connect();
try {
  const applied = await applyStagingMigrations(db, undefined, process.argv[1]);
  console.log(applied.length);
} catch (error) {
  console.error(error.message);
  process.exitCode = 1;
} finally {
  await db.end();
}
"""


def exercise(port, owner_password, runtime_password):
    db_args = dict(host="127.0.0.1", port=port, user=HELPERS["OWNER"], password=owner_password)
    with psycopg.connect(**db_args, dbname="postgres", autocommit=True) as db:
        assert db.info.server_version // 10000 == 18
        db.execute("CREATE DATABASE neondb")

    env = dict(os.environ, PGPASSWORD=owner_password, PGPORT=str(port), PGCLIENTENCODING="UTF8")
    def migrate(count=None, *, target=None, failure=None):
        cmd = ["node", "--input-type=module", "-e", RUN_MIGRATOR]
        result = subprocess.run(cmd + ([target] if target else []), cwd=ROOT, env=env,
                                capture_output=True, encoding="utf-8", timeout=45)
        if failure:
            assert result.returncode and failure in result.stderr, result.stderr
        else:
            assert not result.returncode and result.stdout.strip() == str(count), result.stderr

    def provision(*, first=False, failure=None):
        cmd = [str(BIN / "psql"), "-X", "-w", "-h", "127.0.0.1", "-p", str(port),
               "-U", HELPERS["OWNER"], "-d", "neondb", "-f", "scripts/staging-runtime.sql"]
        result = subprocess.run(cmd, cwd=ROOT, env=env, input=((runtime_password + "\n") * 2 if first else ""),
                                capture_output=True, encoding="utf-8", errors="replace", timeout=25,
                                # Keep psql's interactive password prompt on the synthetic input pipe.
                                creationflags=subprocess.DETACHED_PROCESS if os.name == "nt" else 0,
                                start_new_session=(os.name != "nt"))
        diagnostic = result.stderr.replace(runtime_password, "[redacted]").replace(owner_password, "[redacted]")
        if failure:
            assert result.returncode and failure in diagnostic, diagnostic
        else:
            assert not result.returncode, diagnostic

    with psycopg.connect(**db_args, dbname="neondb", autocommit=True) as db:
        def scalar(query):
            return db.execute(query).fetchone()[0]

        assert scalar("SELECT inet_server_addr()::text") == "127.0.0.1/32"
        migrate(failure="Destino recusado")
        provision(failure="Destino staging recusado")
        assert scalar("SELECT to_regnamespace('pi4') IS NULL")
        assert scalar("SELECT to_regrole('pi4_runtime_staging') IS NULL")
        db.execute(sql.SQL("ALTER DATABASE neondb SET neon.branch_id = {}").format(sql.Literal(BRANCH)))
        print("PASS wrong identity rejected by Node and psql")

        db.execute("CREATE SCHEMA pi4; CREATE TABLE pi4.schema_migrations(name text PRIMARY KEY, sha256 text)")
        for n in range(24):
            db.execute(sql.SQL("CREATE TABLE pi4.{} (id integer)").format(sql.Identifier(f"legacy_{n}")))
        migrate(failure="reconciliação manual")
        provision(failure="Ledger 001-016")
        assert scalar("SELECT count(*) FROM pi4.schema_migrations") == 0
        assert scalar("SELECT count(*) FROM pg_tables WHERE schemaname='pi4'") == 25
        db.execute("ALTER SCHEMA pi4 RENAME TO legacy_fixture")
        print("PASS 25 pre-existing tables and empty ledger untouched")

        migrate(14, target="014_patient_details_odontogram.sql")
        assert scalar("SELECT count(*) FROM pi4.tooth_definitions") == 52
        db.execute("CREATE TABLE pi4.access_events (collision boolean)")
        migrate(failure="access_events")
        assert scalar("SELECT count(*) FROM pi4.schema_migrations") == 14
        assert scalar("SELECT to_regclass('pi4.site_media') IS NULL AND to_regclass('pi4.site_revisions') IS NULL")
        db.execute("ALTER TABLE pi4.access_events SET SCHEMA legacy_fixture")
        migrate(2)
        migrate(0)
        db.execute("ALTER SCHEMA pi4 RENAME TO incremental_fixture")
        migrate(16)
        print("PASS clean install 001-016, 015-016 rollback, retry and no-op")

        digest = scalar("SELECT sha256 FROM pi4.schema_migrations WHERE name='014_patient_details_odontogram.sql'")
        db.execute("UPDATE pi4.schema_migrations SET sha256='wrong' WHERE name='014_patient_details_odontogram.sql'")
        migrate(failure="Checksum incompatível")
        provision(failure="Ledger 001-016")
        db.execute("UPDATE pi4.schema_migrations SET sha256=%s WHERE name='014_patient_details_odontogram.sql'", [digest])
        db.execute("GRANT UPDATE (operation) ON pi4.admin_audit_events TO PUBLIC")
        provision(failure="ACL")
        assert scalar("SELECT to_regrole('pi4_runtime_staging') IS NULL")
        db.execute("REVOKE UPDATE (operation) ON pi4.admin_audit_events FROM PUBLIC")
        db.execute("GRANT SELECT (name) ON pi4.schema_migrations TO PUBLIC")
        provision(failure="ACL")
        db.execute("REVOKE SELECT (name) ON pi4.schema_migrations FROM PUBLIC")
        assert scalar("SELECT to_regrole('pi4_runtime_staging') IS NULL")
        print("PASS bad digest and inherited PUBLIC write rejected, provisioning rolled back")

        provision(first=True)
        provision()
        db.execute("GRANT UPDATE (content) ON pi4.site_revisions TO pi4_runtime_staging")
        provision(failure="site_revisions")
        db.execute("REVOKE UPDATE (content) ON pi4.site_revisions FROM pi4_runtime_staging")
        db.execute("GRANT pg_read_all_data TO pi4_runtime_staging")
        provision(failure="Role preexistente")
        db.execute("REVOKE pg_read_all_data FROM pi4_runtime_staging")
        assert scalar("SELECT count(*) FROM pi4.schema_migrations") == 16
        assert scalar("SELECT count(*) FROM pi4.patient_odontogram") == 0
        assert scalar("SELECT count(*) FROM pi4.work_teeth") == 0

    with psycopg.connect(host="127.0.0.1", port=port, dbname="neondb",
                         user=ROLE, password=runtime_password) as runtime:
        assert runtime.execute("SELECT current_user, current_setting('neon.branch_id')").fetchone() == (ROLE, BRANCH)
        for query in (
            "SELECT name FROM pi4.schema_migrations", "SELECT resource FROM pi4.access_events",
            "UPDATE pi4.admin_audit_events SET operation=operation WHERE false",
            "UPDATE pi4.site_revisions SET content=content WHERE false",
            "UPDATE pi4.production_events SET operation=operation WHERE false",
            "DELETE FROM pi4.production_event_reasons WHERE false",
            "UPDATE pi4.patient_odontogram SET status=status WHERE false",
            "DELETE FROM pi4.work_teeth WHERE false", "CREATE TEMP TABLE forbidden(n integer)",
            "CREATE TABLE pi4.forbidden(n integer)",
        ):
            try:
                with runtime.transaction():
                    runtime.execute(query)
            except psycopg.errors.InsufficientPrivilege:
                continue
            raise AssertionError("Unexpected permission: " + query)
    print("PASS runtime login after replay, ledger, protected events, DDL and odontogram denials")
    return migrate


def django_cases(port, password, documents):
    # Use the real connection_created guard and production SQL with a loopback
    # fixture. No change to deployment settings or to validation of Neon URIs.
    sys.path[:0] = [str(DJANGO), str(DJANGO / "scripts")]
    os.environ.update(DJANGO_SETTINGS_MODULE="config.settings", PI4_DB_TARGET="test",
                      DJANGO_ALLOWED_HOSTS="testserver,127.0.0.1", PI4_DB_SCHEMA="pi4",
                      PI4_STORAGE="local", PI4_PRIVATE_DOCUMENT_ROOT=str(documents / "private"),
                      PI4_SITE_ROOT=str(documents / "site"), PI4_ODONTOGRAM_WRITES_ENABLED="false",
                      PI4_ADMIN_AUDIT_ENABLED="true", PI4_ACCESS_LOG_ENABLED="true")
    import django
    from django.conf import settings
    settings.DATABASES["default"] = dict(ENGINE="django.db.backends.postgresql", NAME="neondb",
                                        HOST="127.0.0.1", PORT=port, USER=ROLE, PASSWORD=password)
    settings.PI4_DB_TARGET = "staging"
    settings.PI4_NEON_BRANCH_ID = BRANCH
    settings.PI4_OPERATIONAL_WORKFLOW_ENABLED = True
    django.setup()
    from django.db import connection, connections
    from django.test import Client
    from core_http_cases import CoreCases
    from site_http_cases import SiteCases
    try:
        assert not settings.PI4_ODONTOGRAM_WRITES_ENABLED
        assert Client().get("/api/health").status_code == 200
        with connection.cursor() as cursor:
            cursor.execute("SELECT current_user, inet_server_addr()::text")
            assert cursor.fetchone() == (ROLE, "127.0.0.1/32")
        print("PASS Django staging connection guard and /api/health on disposable server")
        tests = unittest.TestSuite(unittest.defaultTestLoader.loadTestsFromTestCase(cls)
                                   for cls in (CoreCases, SiteCases))
        if not unittest.TextTestRunner(verbosity=1).run(tests).wasSuccessful():
            raise SystemExit(1)
    finally:
        connections.close_all()


if __name__ == "__main__":
    if not __debug__:
        raise SystemExit("Run without -O so assertions are active")
    for key in list(os.environ):
        if key.startswith(("PG", "NEON_", "PI4_", "DJANGO_", "RENDER", "STAGING_")) or key == "DATABASE_URL":
            del os.environ[key]
    with HELPERS["cluster"]() as (port, owner_password), tempfile.TemporaryDirectory() as documents:
        password = secrets.token_hex(32)
        migrate = exercise(port, owner_password, password)
        try:
            django_cases(port, password, Path(documents))
        finally:
            # The CMS preview FileResponse may still be in a reference cycle on Windows.
            gc.collect()
        migrate(0)
        print("PASS verified replay with synthetic business data")
