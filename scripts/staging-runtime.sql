-- psql -X -f scripts/staging-runtime.sql · requer a base de staging dedicada.
-- A primeira execução pede a senha pelo próprio psql. A repetição não a altera.
\set ON_ERROR_STOP on
BEGIN;
SET LOCAL search_path = pg_catalog, pi4, pg_temp;
SET LOCAL lock_timeout = '5s';
SET LOCAL password_encryption = 'scram-sha-256';

DO $$
BEGIN
  IF current_database() <> 'neondb'
     OR current_setting('neon.branch_id', true) IS DISTINCT FROM 'br-soft-pine-bjdi08p1' THEN
    RAISE EXCEPTION 'Destino staging recusado';
  END IF;
END $$;
SELECT pg_advisory_xact_lock(412027, 2);
LOCK TABLE pi4.schema_migrations IN SHARE MODE;
\ir staging-ledger.sql

DO $$
DECLARE
  runtime oid := to_regrole('pi4_runtime_staging');
BEGIN
  IF EXISTS (
    (SELECT name, sha256 FROM pi4.schema_migrations EXCEPT ALL SELECT * FROM pg_temp.pi4_expected_migrations)
    UNION ALL
    (SELECT * FROM pg_temp.pi4_expected_migrations EXCEPT ALL SELECT name, sha256 FROM pi4.schema_migrations)
  ) THEN
    RAISE EXCEPTION 'Ledger 001-016 incompleto ou com checksum incorreto';
  END IF;
  IF runtime IS NOT NULL AND (
    shobj_description(runtime, 'pg_authid') IS DISTINCT FROM 'PI4 staging runtime v1'
    OR EXISTS (SELECT FROM pg_roles WHERE oid = runtime AND
        (NOT rolcanlogin OR rolinherit OR rolsuper OR rolcreatedb OR rolcreaterole OR rolreplication OR rolbypassrls))
    OR EXISTS (SELECT FROM pg_auth_members WHERE member = runtime)
    OR EXISTS (SELECT FROM pg_shdepend WHERE refclassid = 'pg_authid'::regclass
               AND refobjid = runtime AND deptype = 'o')
  ) THEN
    RAISE EXCEPTION 'Role preexistente desconhecida ou privilegiada. Rever manualmente.';
  END IF;
END $$;

SELECT to_regrole('pi4_runtime_staging') IS NULL AS new_runtime \gset
\if :new_runtime
  CREATE ROLE pi4_runtime_staging NOLOGIN NOINHERIT NOSUPERUSER NOCREATEDB
    NOCREATEROLE NOREPLICATION NOBYPASSRLS;
  COMMENT ON ROLE pi4_runtime_staging IS 'PI4 staging runtime v1';
\endif

-- TEMP é concedido a PUBLIC por omissão. O efeito desta revogação abrange toda
-- a base dedicada. Não alterar CREATE nem outras ACLs públicas inesperadas.
REVOKE TEMPORARY ON DATABASE neondb FROM PUBLIC;
REVOKE EXECUTE ON ALL ROUTINES IN SCHEMA pi4 FROM PUBLIC;
GRANT CONNECT ON DATABASE neondb TO pi4_runtime_staging;
GRANT USAGE ON SCHEMA pi4 TO pi4_runtime_staging;
ALTER ROLE pi4_runtime_staging IN DATABASE neondb SET search_path = pg_catalog, pi4, pg_temp;

-- Sessões, administração e diretório.
GRANT SELECT, INSERT, UPDATE(email,display_name,password_hash,active) ON pi4.users TO pi4_runtime_staging;
GRANT SELECT, INSERT, UPDATE(role_code) ON pi4.user_roles TO pi4_runtime_staging;
GRANT SELECT, INSERT, UPDATE(revoked_at) ON pi4.auth_sessions TO pi4_runtime_staging;
GRANT SELECT, INSERT, UPDATE(clinic_id), DELETE ON pi4.clinic_memberships TO pi4_runtime_staging;
GRANT SELECT, INSERT, UPDATE(can_create_orders,can_create_works), DELETE
  ON pi4.collaborator_permissions TO pi4_runtime_staging;
GRANT SELECT, INSERT, UPDATE(name,email,phone,license_number,specialty,active)
  ON pi4.doctors TO pi4_runtime_staging;
GRANT SELECT, INSERT, UPDATE(active) ON pi4.doctor_clinics TO pi4_runtime_staging;
GRANT SELECT, INSERT(id,name,nif,email,phone,address,active), UPDATE(name,nif,email,phone,address,active)
  ON pi4.clinics TO pi4_runtime_staging;
GRANT SELECT, INSERT(id,actor_user_id,entity_type,entity_id,operation,changed_fields)
  ON pi4.admin_audit_events TO pi4_runtime_staging;

-- DB-05 e fichas. Não se pode alterar um snapshot, estado de pedido ou odontograma.
GRANT SELECT, INSERT(id,clinic_id,doctor_name,patient_name,patient_id), UPDATE(clinic_id)
  ON pi4.orders TO pi4_runtime_staging;
GRANT SELECT, INSERT(id,name,active), UPDATE(name,active) ON pi4.work_types TO pi4_runtime_staging;
GRANT SELECT, INSERT, DELETE ON pi4.work_type_stages TO pi4_runtime_staging;
GRANT SELECT, INSERT(id,order_id,work_type_id) ON pi4.works TO pi4_runtime_staging;
GRANT SELECT ON pi4.work_stages, pi4.v_admin_users, pi4.v_orders_summary, pi4.v_works_summary,
  pi4.v_dashboard_statistics, pi4.tooth_definitions, pi4.patient_odontogram, pi4.work_teeth
  TO pi4_runtime_staging;
GRANT SELECT, INSERT(id,clinic_id,name,gender,age,birth_date,phone,email,nif,notes),
  UPDATE(name,active,revision,gender,age,birth_date,phone,email,nif,notes)
  ON pi4.patients TO pi4_runtime_staging;

-- OP-01. O Django também exige a opção de workflow explícita.
GRANT SELECT, INSERT(user_id,active), UPDATE(active) ON pi4.production_eligibilities TO pi4_runtime_staging;
GRANT SELECT, UPDATE(revision) ON pi4.production_workflows TO pi4_runtime_staging;
GRANT SELECT, UPDATE(status,assigned_user_id,assigned_at,started_at,completed_at,revision)
  ON pi4.stage_executions TO pi4_runtime_staging;
GRANT SELECT, INSERT(id,execution_id,paused_by_user_id,reason), UPDATE(resumed_at,resumed_by_user_id)
  ON pi4.stage_pauses TO pi4_runtime_staging;
GRANT SELECT, INSERT(id,work_id,execution_id,actor_user_id,operation,assignee_user_id,work_revision,event_sequence)
  ON pi4.production_events TO pi4_runtime_staging;
GRANT SELECT, INSERT(event_id,reason) ON pi4.production_event_reasons TO pi4_runtime_staging;
GRANT SELECT, INSERT(id,work_id,work_stage_id,author_user_id,content)
  ON pi4.production_notes TO pi4_runtime_staging;
GRANT SELECT, INSERT(id,work_id,work_stage_id,uploaded_by_user_id,original_name,media_type,size_bytes,storage_key,sha256)
  ON pi4.production_documents TO pi4_runtime_staging;
GRANT SELECT, UPDATE(read_at) ON pi4.production_notifications TO pi4_runtime_staging;

-- 015/016. Os acessos admitem apenas INSERT das quatro colunas preenchidas pela API.
GRANT SELECT, INSERT(version,author_id,action,source_version,content)
  ON pi4.site_revisions TO pi4_runtime_staging;
GRANT SELECT, INSERT(id,author_id,media_type,size_bytes,sha256) ON pi4.site_media TO pi4_runtime_staging;
GRANT INSERT(id,actor_id,resource,resource_id) ON pi4.access_events TO pi4_runtime_staging;

GRANT EXECUTE ON FUNCTION pi4.admin_audit_changed_fields_valid(text,text,jsonb),
  pi4.core_fields_valid(text,text,jsonb), pi4.operational_fields_valid(text,text,jsonb)
  TO pi4_runtime_staging;
GRANT EXECUTE ON PROCEDURE pi4.revoke_user_sessions_audited(uuid,uuid),
  pi4.submit_order(uuid,uuid,text) TO pi4_runtime_staging;

\ir staging-checks.sql

\if :new_runtime
  -- psql calcula o verificador SCRAM no cliente, sem interpolação em DO, argv ou histórico SQL.
  \password pi4_runtime_staging
  ALTER ROLE pi4_runtime_staging LOGIN;
\endif
COMMIT;
