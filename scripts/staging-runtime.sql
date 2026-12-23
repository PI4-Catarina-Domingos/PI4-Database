-- Provisionamento da role pi4_runtime_staging para o ambiente de Staging (branch br-soft-pine-bjdi08p1)
-- Requer autenticação LOGIN para o Django backend (substituir 'SUA_PASSWORD_SEGURA_AQUI' ou fornecer via psql -v staging_password=...).
\set ON_ERROR_STOP on

DO $$
BEGIN
  IF current_database() <> 'neondb'
     OR current_setting('neon.branch_id', true) IS DISTINCT FROM 'br-soft-pine-bjdi08p1' THEN
    RAISE EXCEPTION 'Destino Staging recusado: exige neondb na branch staging br-soft-pine-bjdi08p1';
  END IF;
END
$$;

BEGIN;

DO $$
DECLARE
  runtime_pass text := :'staging_password';
BEGIN
  IF runtime_pass = '' OR runtime_pass = ':' || 'staging_password' THEN
    runtime_pass := 'CHANGE_THIS_STAGING_RUNTIME_PASSWORD_123!';
  END IF;

  IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'pi4_runtime_staging') THEN
    RAISE EXCEPTION 'Role pi4_runtime_staging já existe; rever antes de continuar';
  END IF;

  EXECUTE format(
    'CREATE ROLE pi4_runtime_staging LOGIN PASSWORD %L NOINHERIT NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS',
    runtime_pass
  );
END
$$;

GRANT CONNECT ON DATABASE neondb TO pi4_runtime_staging;
GRANT USAGE ON SCHEMA pi4 TO pi4_runtime_staging;

-- Tabelas core, auth, utilizadores, clínicas, médicos
GRANT SELECT, INSERT, UPDATE ON
  pi4.users,
  pi4.user_roles,
  pi4.auth_sessions,
  pi4.doctors,
  pi4.doctor_clinics
TO pi4_runtime_staging;

GRANT SELECT, INSERT, UPDATE, DELETE ON
  pi4.clinic_memberships,
  pi4.collaborator_permissions
TO pi4_runtime_staging;

GRANT SELECT ON pi4.clinics TO pi4_runtime_staging;

-- Auditoria administrativa (INSERT restrito a campos auditados, sem UPDATE/DELETE)
GRANT SELECT ON pi4.admin_audit_events TO pi4_runtime_staging;
GRANT INSERT (
  id,
  actor_user_id,
  entity_type,
  entity_id,
  operation,
  changed_fields
) ON pi4.admin_audit_events TO pi4_runtime_staging;
REVOKE UPDATE, DELETE, TRUNCATE ON pi4.admin_audit_events FROM pi4_runtime_staging;

-- Pacientes, encomendas e operações de workflow / colaboração
GRANT SELECT, INSERT, UPDATE ON
  pi4.patients,
  pi4.orders,
  pi4.works,
  pi4.work_stages,
  pi4.production_workflows,
  pi4.stage_executions,
  pi4.stage_pauses,
  pi4.production_events,
  pi4.production_event_reasons,
  pi4.production_notes,
  pi4.production_documents,
  pi4.production_notifications
TO pi4_runtime_staging;

-- Site / Revisions e Access events
GRANT SELECT, INSERT, UPDATE ON
  pi4.site_media,
  pi4.site_revisions
TO pi4_runtime_staging;

GRANT SELECT, INSERT ON
  pi4.access_events
TO pi4_runtime_staging;

-- Odontograma: escrita mantida estritamente desativada (apenas leitura)
GRANT SELECT ON
  pi4.tooth_definitions,
  pi4.patient_odontogram,
  pi4.work_teeth
TO pi4_runtime_staging;

-- Revogações de segurança rigorosas
REVOKE TEMPORARY ON DATABASE neondb FROM pi4_runtime_staging;
REVOKE CREATE ON SCHEMA public FROM pi4_runtime_staging;
REVOKE CREATE ON DATABASE neondb FROM pi4_runtime_staging;
REVOKE CREATE ON SCHEMA pi4 FROM pi4_runtime_staging;
REVOKE EXECUTE ON ALL FUNCTIONS IN SCHEMA pi4 FROM pi4_runtime_staging;

-- Funções utilitárias necessárias para validação/triggers
GRANT EXECUTE ON FUNCTION pi4.admin_audit_changed_fields_valid(text, text, jsonb) TO pi4_runtime_staging;
GRANT EXECUTE ON FUNCTION pi4.operational_fields_valid(text, text, jsonb) TO pi4_runtime_staging;

ALTER ROLE pi4_runtime_staging SET search_path = pg_catalog, pi4;

-- Validações atómicas de privilégios, atributos e restrições do role
DO $$
DECLARE
  runtime_oid oid;
BEGIN
  SELECT oid INTO runtime_oid FROM pg_roles WHERE rolname = 'pi4_runtime_staging';
  IF runtime_oid IS NULL THEN
    RAISE EXCEPTION 'Role pi4_runtime_staging não encontrado';
  END IF;

  IF EXISTS (
    SELECT 1 FROM pg_roles
    WHERE oid = runtime_oid
      AND (NOT rolcanlogin OR rolinherit OR rolsuper OR rolcreatedb OR rolcreaterole
           OR rolreplication OR rolbypassrls)
  ) THEN
    RAISE EXCEPTION 'Atributos inseguros ou falta de login no role pi4_runtime_staging';
  END IF;

  IF has_table_privilege('pi4_runtime_staging', 'pi4.schema_migrations', 'SELECT,INSERT,UPDATE,DELETE,TRUNCATE') THEN
    RAISE EXCEPTION 'O role pi4_runtime_staging não pode ter acesso ao ledger de migrations';
  END IF;

  IF has_table_privilege('pi4_runtime_staging', 'pi4.patient_odontogram', 'INSERT')
     OR has_table_privilege('pi4_runtime_staging', 'pi4.patient_odontogram', 'UPDATE')
     OR has_table_privilege('pi4_runtime_staging', 'pi4.patient_odontogram', 'DELETE')
     OR has_table_privilege('pi4_runtime_staging', 'pi4.work_teeth', 'INSERT')
     OR has_table_privilege('pi4_runtime_staging', 'pi4.work_teeth', 'UPDATE')
     OR has_table_privilege('pi4_runtime_staging', 'pi4.work_teeth', 'DELETE') THEN
    RAISE EXCEPTION 'A escrita no odontograma deve permanecer estritamente desativada para pi4_runtime_staging';
  END IF;
END
$$;

COMMIT;
