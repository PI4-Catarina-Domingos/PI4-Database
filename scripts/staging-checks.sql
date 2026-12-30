-- Verificação só de leitura. As funções has_* consideram também os direitos de PUBLIC.
DO $$
DECLARE
  runtime oid := 'pi4_runtime_staging'::regrole;
  rel record;
BEGIN
  IF current_database() <> 'neondb'
     OR current_setting('neon.branch_id', true) IS DISTINCT FROM 'br-soft-pine-bjdi08p1'
     OR EXISTS (SELECT FROM pg_roles WHERE oid = runtime AND
        (rolinherit OR rolsuper OR rolcreatedb OR rolcreaterole OR rolreplication OR rolbypassrls))
     OR EXISTS (SELECT FROM pg_auth_members WHERE member = runtime)
     OR has_database_privilege(runtime,current_database(),'CREATE,TEMPORARY')
     OR NOT has_database_privilege(runtime,current_database(),'CONNECT')
     OR NOT has_schema_privilege(runtime,'pi4','USAGE')
     OR EXISTS (SELECT FROM pg_namespace WHERE has_schema_privilege(runtime,oid,'CREATE'))
  THEN RAISE EXCEPTION 'Destino ou privilégios administrativos incompatíveis'; END IF;

  FOR rel IN SELECT oid, relname, relacl FROM pg_class
             WHERE relnamespace = 'pi4'::regnamespace AND relkind IN ('r','p','v','m','f')
  LOOP
    IF EXISTS (SELECT FROM aclexplode(rel.relacl) WHERE grantee = 0 OR (grantee = runtime AND is_grantable))
       OR EXISTS (SELECT FROM pg_attribute a CROSS JOIN LATERAL aclexplode(a.attacl) acl
                  WHERE a.attrelid = rel.oid AND (acl.grantee = 0 OR (acl.grantee = runtime AND acl.is_grantable)))
       OR has_table_privilege(runtime,rel.oid,'TRUNCATE,TRIGGER,MAINTAIN')
       OR has_any_column_privilege(runtime,rel.oid,'REFERENCES')
       OR (rel.relname NOT IN ('clinic_memberships','collaborator_permissions','work_type_stages')
           AND has_table_privilege(runtime,rel.oid,'DELETE'))
    THEN RAISE EXCEPTION 'ACL pública ou excessiva em pi4.%', rel.relname; END IF;

    IF rel.relname IN ('schema_migrations','access_events')
       AND has_any_column_privilege(runtime,rel.oid,'SELECT')
    THEN RAISE EXCEPTION 'Leitura indevida em pi4.%', rel.relname; END IF;
    IF rel.relname IN ('schema_migrations','tooth_definitions','patient_odontogram','work_teeth',
                       'work_stages','production_workflows','stage_executions','production_notifications')
       AND has_any_column_privilege(runtime,rel.oid,'INSERT')
    THEN RAISE EXCEPTION 'Inserção indevida em pi4.%', rel.relname; END IF;
    IF rel.relname IN ('schema_migrations','admin_audit_events','production_events','production_event_reasons',
                       'production_notes','production_documents','site_media','site_revisions','access_events',
                       'tooth_definitions','patient_odontogram','work_teeth','works','work_stages')
       AND has_any_column_privilege(runtime,rel.oid,'UPDATE')
    THEN RAISE EXCEPTION 'Alteração indevida em pi4.%', rel.relname; END IF;
  END LOOP;

  IF has_column_privilege(runtime,'pi4.orders','status','UPDATE')
     OR has_table_privilege(runtime,'pi4.access_events','INSERT')
     OR NOT has_column_privilege(runtime,'pi4.access_events','resource','INSERT')
     OR NOT has_function_privilege(runtime,'pi4.submit_order(uuid,uuid,text)','EXECUTE')
     OR NOT has_function_privilege(runtime,'pi4.revoke_user_sessions_audited(uuid,uuid)','EXECUTE')
     OR EXISTS (
       SELECT FROM pg_proc WHERE pronamespace = 'pi4'::regnamespace
         AND has_function_privilege(runtime,oid,'EXECUTE')
         AND oid NOT IN ('pi4.submit_order(uuid,uuid,text)'::regprocedure,
                         'pi4.revoke_user_sessions_audited(uuid,uuid)'::regprocedure,
                         'pi4.admin_audit_changed_fields_valid(text,text,jsonb)'::regprocedure,
                         'pi4.core_fields_valid(text,text,jsonb)'::regprocedure,
                         'pi4.operational_fields_valid(text,text,jsonb)'::regprocedure)
     )
  THEN RAISE EXCEPTION 'ACL de operações incompatível'; END IF;
END $$;
