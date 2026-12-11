-- Provisionamento aprovado e aplicado em Neon development; manter este runbook para referência.
-- O comando \password pede o segredo de forma protegida; não o guardar neste ficheiro.
-- Não altera ACLs de PUBLIC nem privilégios pertencentes aos restantes utilizadores.
\set ON_ERROR_STOP on

DO $$
BEGIN
  IF current_database() <> 'neondb'
     OR current_setting('neon.branch_id', true) IS DISTINCT FROM 'br-icy-hall-bjuudymk' THEN
    RAISE EXCEPTION 'Destino recusado: exige neondb na branch development br-icy-hall-bjuudymk';
  END IF;
END
$$;

-- ISOLATED_TEST_BEGIN: o teste local extrai exatamente este bloco e substitui só o nome da base.
BEGIN;

SET LOCAL createrole_self_grant = '';

DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'pi4_runtime_development') THEN
    RAISE EXCEPTION 'Role pi4_runtime_development já existe; rever antes de continuar';
  END IF;
  EXECUTE 'CREATE ROLE pi4_runtime_development NOLOGIN NOINHERIT NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS';
END
$$;

GRANT CONNECT ON DATABASE neondb TO pi4_runtime_development;
GRANT USAGE ON SCHEMA pi4 TO pi4_runtime_development;

GRANT SELECT, INSERT, UPDATE ON
  pi4.users,
  pi4.user_roles
TO pi4_runtime_development;

-- A aplicação sincroniza estas relações removendo linhas obsoletas.
GRANT SELECT, INSERT, UPDATE, DELETE ON
  pi4.clinic_memberships,
  pi4.collaborator_permissions
TO pi4_runtime_development;

GRANT SELECT, INSERT, UPDATE ON pi4.auth_sessions TO pi4_runtime_development;
GRANT SELECT ON pi4.clinics TO pi4_runtime_development;

GRANT SELECT, INSERT, UPDATE ON
  pi4.doctors,
  pi4.doctor_clinics
TO pi4_runtime_development;

GRANT SELECT ON pi4.admin_audit_events TO pi4_runtime_development;
GRANT INSERT (
  id,
  actor_user_id,
  entity_type,
  entity_id,
  operation,
  changed_fields
) ON pi4.admin_audit_events TO pi4_runtime_development;
REVOKE UPDATE, DELETE, TRUNCATE ON pi4.admin_audit_events FROM pi4_runtime_development;

-- Estes REVOKE removem apenas GRANTs diretos. PostgreSQL não tem DENY: privilégios
-- concedidos a PUBLIC continuam efetivos e são verificados/documentados abaixo.
REVOKE TEMPORARY ON DATABASE neondb FROM pi4_runtime_development;
REVOKE CREATE ON SCHEMA public FROM pi4_runtime_development;
REVOKE EXECUTE ON ALL FUNCTIONS IN SCHEMA pi4 FROM pi4_runtime_development;
-- O CHECK de changed_fields invoca esta função durante INSERT. É o único
-- EXECUTE direto, IMMUTABLE e STRICT, sem SECURITY DEFINER.
GRANT EXECUTE ON FUNCTION pi4.admin_audit_changed_fields_valid(text, text, jsonb)
TO pi4_runtime_development;

REVOKE CREATE ON DATABASE neondb FROM pi4_runtime_development;
REVOKE CREATE ON SCHEMA pi4 FROM pi4_runtime_development;
ALTER ROLE pi4_runtime_development SET search_path = pg_catalog, pi4;

-- Verificações bloqueantes e atómicas enquanto o role ainda está NOLOGIN.
DO $$
DECLARE
  runtime_oid oid;
BEGIN
  SELECT oid INTO runtime_oid
  FROM pg_roles
  WHERE rolname = 'pi4_runtime_development';

  IF runtime_oid IS NULL THEN
    RAISE EXCEPTION 'Role de runtime não encontrado';
  END IF;

  IF EXISTS (
    SELECT 1 FROM pg_roles
    WHERE oid = runtime_oid
      AND (rolcanlogin OR rolinherit OR rolsuper OR rolcreatedb OR rolcreaterole
           OR rolreplication OR rolbypassrls)
  ) THEN
    RAISE EXCEPTION 'Atributos inseguros no role de runtime';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM pg_auth_members membership
    JOIN pg_roles grantor ON grantor.oid = membership.grantor
    WHERE membership.member = runtime_oid
       OR (
         membership.roleid = runtime_oid
         AND NOT (
           membership.member = current_user::regrole
           AND grantor.rolsuper
           AND membership.admin_option
           AND NOT membership.inherit_option
           AND NOT membership.set_option
         )
       )
  ) THEN
    RAISE EXCEPTION 'O role de runtime tem uma associação fora do grant automático ao criador';
  END IF;

  IF EXISTS (SELECT 1 FROM pg_database WHERE datdba = runtime_oid)
     OR EXISTS (SELECT 1 FROM pg_namespace WHERE nspowner = runtime_oid)
     OR EXISTS (SELECT 1 FROM pg_class WHERE relowner = runtime_oid)
     OR EXISTS (SELECT 1 FROM pg_proc WHERE proowner = runtime_oid)
     OR EXISTS (SELECT 1 FROM pg_type WHERE typowner = runtime_oid) THEN
    RAISE EXCEPTION 'O role de runtime possui objetos';
  END IF;

  IF NOT has_database_privilege('pi4_runtime_development', 'neondb', 'CONNECT')
     OR has_database_privilege('pi4_runtime_development', 'neondb', 'CREATE')
     OR EXISTS (
       SELECT 1
       FROM pg_namespace
       WHERE nspname !~ '^pg_(toast_)?temp_[0-9]+$'
         AND has_schema_privilege('pi4_runtime_development', oid, 'CREATE')
     ) THEN
    RAISE EXCEPTION 'Privilégios efetivos inesperados na base ou nos schemas';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM pg_database database_record
    CROSS JOIN LATERAL aclexplode(
      COALESCE(database_record.datacl, acldefault('d', database_record.datdba))
    ) acl
    WHERE database_record.datname = 'neondb'
      AND acl.grantee = runtime_oid
      AND acl.privilege_type = 'TEMPORARY'
  ) THEN
    RAISE EXCEPTION 'O role de runtime recebeu TEMPORARY diretamente';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM pg_class c
    JOIN pg_namespace n ON n.oid = c.relnamespace
    WHERE n.nspname = 'pi4'
      AND c.relkind IN ('r', 'p', 'v', 'm', 'f')
      AND (
        has_table_privilege('pi4_runtime_development', c.oid, 'TRUNCATE')
        OR has_table_privilege('pi4_runtime_development', c.oid, 'TRIGGER')
        OR has_table_privilege('pi4_runtime_development', c.oid, 'REFERENCES')
      )
  ) THEN
    RAISE EXCEPTION 'O role de runtime possui privilégios estruturais sobre relações';
  END IF;

  IF has_table_privilege('pi4_runtime_development', 'pi4.admin_audit_events', 'UPDATE')
     OR has_table_privilege('pi4_runtime_development', 'pi4.admin_audit_events', 'DELETE')
     OR has_table_privilege('pi4_runtime_development', 'pi4.admin_audit_events', 'TRUNCATE') THEN
    RAISE EXCEPTION 'O role de runtime pode alterar ou eliminar auditoria';
  END IF;

  IF has_table_privilege('pi4_runtime_development', 'pi4.schema_migrations', 'INSERT')
     OR has_table_privilege('pi4_runtime_development', 'pi4.schema_migrations', 'UPDATE')
     OR has_table_privilege('pi4_runtime_development', 'pi4.schema_migrations', 'DELETE')
     OR has_table_privilege('pi4_runtime_development', 'pi4.schema_migrations', 'TRUNCATE') THEN
    RAISE EXCEPTION 'O role de runtime pode alterar o ledger de migrations';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM information_schema.role_table_grants
    WHERE grantee = 'pi4_runtime_development'
      AND is_grantable = 'YES'
  ) OR EXISTS (
    SELECT 1
    FROM information_schema.role_column_grants
    WHERE grantee = 'pi4_runtime_development'
      AND is_grantable = 'YES'
  ) THEN
    RAISE EXCEPTION 'O role de runtime recebeu GRANT OPTION';
  END IF;

  IF NOT (
    has_table_privilege('pi4_runtime_development', 'pi4.users', 'SELECT')
    AND has_table_privilege('pi4_runtime_development', 'pi4.users', 'INSERT')
    AND has_table_privilege('pi4_runtime_development', 'pi4.users', 'UPDATE')
    AND has_table_privilege('pi4_runtime_development', 'pi4.user_roles', 'SELECT')
    AND has_table_privilege('pi4_runtime_development', 'pi4.user_roles', 'INSERT')
    AND has_table_privilege('pi4_runtime_development', 'pi4.user_roles', 'UPDATE')
    AND has_table_privilege('pi4_runtime_development', 'pi4.clinic_memberships', 'DELETE')
    AND has_table_privilege('pi4_runtime_development', 'pi4.collaborator_permissions', 'DELETE')
    AND has_table_privilege('pi4_runtime_development', 'pi4.auth_sessions', 'SELECT')
    AND has_table_privilege('pi4_runtime_development', 'pi4.auth_sessions', 'INSERT')
    AND has_table_privilege('pi4_runtime_development', 'pi4.auth_sessions', 'UPDATE')
    AND has_table_privilege('pi4_runtime_development', 'pi4.clinics', 'SELECT')
    AND has_table_privilege('pi4_runtime_development', 'pi4.doctors', 'SELECT')
    AND has_table_privilege('pi4_runtime_development', 'pi4.doctors', 'INSERT')
    AND has_table_privilege('pi4_runtime_development', 'pi4.doctors', 'UPDATE')
    AND has_table_privilege('pi4_runtime_development', 'pi4.doctor_clinics', 'SELECT')
    AND has_table_privilege('pi4_runtime_development', 'pi4.doctor_clinics', 'INSERT')
    AND has_table_privilege('pi4_runtime_development', 'pi4.doctor_clinics', 'UPDATE')
    AND has_table_privilege('pi4_runtime_development', 'pi4.admin_audit_events', 'SELECT')
    AND has_column_privilege('pi4_runtime_development', 'pi4.admin_audit_events', 'id', 'INSERT')
    AND has_column_privilege('pi4_runtime_development', 'pi4.admin_audit_events', 'actor_user_id', 'INSERT')
    AND has_column_privilege('pi4_runtime_development', 'pi4.admin_audit_events', 'entity_type', 'INSERT')
    AND has_column_privilege('pi4_runtime_development', 'pi4.admin_audit_events', 'entity_id', 'INSERT')
    AND has_column_privilege('pi4_runtime_development', 'pi4.admin_audit_events', 'operation', 'INSERT')
    AND has_column_privilege('pi4_runtime_development', 'pi4.admin_audit_events', 'changed_fields', 'INSERT')
  ) THEN
    RAISE EXCEPTION 'Faltam privilégios necessários à aplicação';
  END IF;
END
$$;

-- A matriz seguinte compara os privilégios efetivos (incluindo PUBLIC e roles)
-- com a allowlist integral, em vez de verificar apenas a presença dos GRANTs esperados.
DO $$
DECLARE
  runtime_oid oid;
  relation_record record;
  column_record record;
  object_record record;
  privilege_name text;
  expected boolean;
  actual boolean;
  readable_tables CONSTANT text[] := ARRAY[
    'users', 'user_roles', 'clinic_memberships', 'collaborator_permissions',
    'auth_sessions', 'clinics', 'doctors', 'doctor_clinics', 'admin_audit_events'
  ];
  insertable_tables CONSTANT text[] := ARRAY[
    'users', 'user_roles', 'clinic_memberships', 'collaborator_permissions',
    'auth_sessions', 'doctors', 'doctor_clinics'
  ];
  updatable_tables CONSTANT text[] := ARRAY[
    'users', 'user_roles', 'clinic_memberships', 'collaborator_permissions',
    'auth_sessions', 'doctors', 'doctor_clinics'
  ];
  deletable_tables CONSTANT text[] := ARRAY[
    'clinic_memberships', 'collaborator_permissions'
  ];
  audit_insert_columns CONSTANT text[] := ARRAY[
    'id', 'actor_user_id', 'entity_type', 'entity_id', 'operation', 'changed_fields'
  ];
BEGIN
  SELECT oid INTO runtime_oid
  FROM pg_roles
  WHERE rolname = 'pi4_runtime_development';

  FOR relation_record IN
    SELECT c.oid, c.relname
    FROM pg_class c
    JOIN pg_namespace n ON n.oid = c.relnamespace
    WHERE n.nspname = 'pi4'
      AND c.relkind IN ('r', 'p', 'v', 'm', 'f')
    ORDER BY c.relname
  LOOP
    FOREACH privilege_name IN ARRAY ARRAY[
      'SELECT', 'INSERT', 'UPDATE', 'DELETE', 'TRUNCATE', 'REFERENCES', 'TRIGGER', 'MAINTAIN'
    ]
    LOOP
      expected := CASE privilege_name
        WHEN 'SELECT' THEN relation_record.relname = ANY (readable_tables)
        WHEN 'INSERT' THEN relation_record.relname = ANY (insertable_tables)
        WHEN 'UPDATE' THEN relation_record.relname = ANY (updatable_tables)
        WHEN 'DELETE' THEN relation_record.relname = ANY (deletable_tables)
        ELSE false
      END;
      actual := has_table_privilege(
        'pi4_runtime_development', relation_record.oid, privilege_name
      );
      IF actual IS DISTINCT FROM expected THEN
        RAISE EXCEPTION 'Privilégio efetivo inesperado em pi4.%: % (esperado %, obtido %)',
          relation_record.relname, privilege_name, expected, actual;
      END IF;
    END LOOP;
  END LOOP;

  -- INSERT no audit log não pode abranger occurred_at nem outcome.
  FOR column_record IN
    SELECT c.oid, c.relname, a.attname
    FROM pg_class c
    JOIN pg_namespace n ON n.oid = c.relnamespace
    JOIN pg_attribute a ON a.attrelid = c.oid
    WHERE n.nspname = 'pi4'
      AND c.relkind IN ('r', 'p', 'v', 'm', 'f')
      AND a.attnum > 0
      AND NOT a.attisdropped
    ORDER BY c.relname, a.attnum
  LOOP
    FOREACH privilege_name IN ARRAY ARRAY['SELECT', 'INSERT', 'UPDATE', 'REFERENCES']
    LOOP
      expected := CASE privilege_name
        WHEN 'SELECT' THEN column_record.relname = ANY (readable_tables)
        WHEN 'INSERT' THEN column_record.relname = ANY (insertable_tables)
          OR (
            column_record.relname = 'admin_audit_events'
            AND column_record.attname = ANY (audit_insert_columns)
          )
        WHEN 'UPDATE' THEN column_record.relname = ANY (updatable_tables)
        ELSE false
      END;
      actual := has_column_privilege(
        'pi4_runtime_development', column_record.oid, column_record.attname, privilege_name
      );
      IF actual IS DISTINCT FROM expected THEN
        RAISE EXCEPTION 'Privilégio efetivo inesperado em pi4.%.%: % (esperado %, obtido %)',
          column_record.relname, column_record.attname, privilege_name, expected, actual;
      END IF;
    END LOOP;
  END LOOP;

  FOR object_record IN
    SELECT c.oid, c.relname
    FROM pg_class c
    JOIN pg_namespace n ON n.oid = c.relnamespace
    WHERE n.nspname = 'pi4' AND c.relkind = 'S'
  LOOP
    FOREACH privilege_name IN ARRAY ARRAY['SELECT', 'USAGE', 'UPDATE']
    LOOP
      IF has_sequence_privilege(
        'pi4_runtime_development', object_record.oid, privilege_name
      ) THEN
        RAISE EXCEPTION 'Privilégio efetivo inesperado na sequência pi4.%: %',
          object_record.relname, privilege_name;
      END IF;
    END LOOP;
  END LOOP;

  IF EXISTS (
    SELECT 1
    FROM pg_proc p
    JOIN pg_namespace n ON n.oid = p.pronamespace
    CROSS JOIN LATERAL aclexplode(COALESCE(p.proacl, acldefault('f', p.proowner))) acl
    WHERE n.nspname = 'pi4'
      AND acl.grantee = runtime_oid
      AND acl.privilege_type = 'EXECUTE'
      AND p.oid <> 'pi4.admin_audit_changed_fields_valid(text,text,jsonb)'::regprocedure
  ) THEN
    RAISE EXCEPTION 'O role de runtime recebeu EXECUTE direto numa rotina não autorizada';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM pg_proc p
    JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'pi4'
      AND has_function_privilege('pi4_runtime_development', p.oid, 'EXECUTE')
      AND NOT (
        p.oid = 'pi4.admin_audit_changed_fields_valid(text,text,jsonb)'::regprocedure
        OR (
          p.oid IN (
            to_regprocedure('pi4.ensure_order_has_works()'),
            to_regprocedure('pi4.ensure_work_has_stages()'),
            to_regprocedure('pi4.reject_snapshot_mutation()'),
            to_regprocedure('pi4.lock_stage_type()')
          )
          AND p.prorettype = 'trigger'::regtype AND NOT p.prosecdef
        ) IS TRUE
      )
  ) THEN
    RAISE EXCEPTION 'O role de runtime pode executar uma rotina não autorizada no schema pi4';
  END IF;

  IF NOT has_function_privilege(
    'pi4_runtime_development',
    'pi4.admin_audit_changed_fields_valid(text,text,jsonb)',
    'EXECUTE'
  ) THEN
    RAISE EXCEPTION 'Falta EXECUTE na validação obrigatória de changed_fields';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM pg_db_role_setting settings
    JOIN pg_roles roles ON roles.oid = settings.setrole
    WHERE roles.rolname = 'pi4_runtime_development'
      AND settings.setdatabase = 0
      AND 'search_path=pg_catalog, pi4' = ANY (settings.setconfig)
  ) THEN
    RAISE EXCEPTION 'search_path seguro não configurado no role de runtime';
  END IF;
END
$$;

COMMIT;
-- ISOLATED_TEST_END

-- Esta consulta inclui privilégios herdados de PUBLIC.
SELECT
  has_database_privilege('pi4_runtime_development', 'neondb', 'CONNECT') AS can_connect,
  has_database_privilege('pi4_runtime_development', 'neondb', 'TEMPORARY') AS can_create_temporary_objects,
  has_database_privilege('pi4_runtime_development', 'neondb', 'CREATE') AS can_create_database_objects,
  has_schema_privilege('pi4_runtime_development', 'pi4', 'USAGE') AS can_use_pi4,
  has_schema_privilege('pi4_runtime_development', 'pi4', 'CREATE') AS can_create_in_pi4,
  has_schema_privilege('pi4_runtime_development', 'public', 'CREATE') AS can_create_in_public;

-- Só depois do COMMIT das verificações é definida a credencial e ativado LOGIN.
-- Se qualquer verificação falhar, ON_ERROR_STOP termina e a transação reverte tudo.
\password pi4_runtime_development
ALTER ROLE pi4_runtime_development LOGIN;

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1
    FROM pg_roles
    WHERE rolname = 'pi4_runtime_development'
      AND rolcanlogin
      AND NOT rolinherit
      AND NOT rolsuper
      AND NOT rolcreatedb
      AND NOT rolcreaterole
      AND NOT rolreplication
      AND NOT rolbypassrls
  ) THEN
    RAISE EXCEPTION 'Ativação final do role de runtime falhou';
  END IF;
END
$$;
