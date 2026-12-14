-- Executar dentro da mesma transação que 006–010, depois do preflight.
DO $$
BEGIN
  IF NOT (current_database() = 'neondb' AND
          current_setting('neon.branch_id', true) IS NOT DISTINCT FROM 'br-icy-hall-bjuudymk')
     AND NOT (current_database() IN ('pi4_core_test','pi4_upgrade_test')
              AND inet_server_addr() IS NOT DISTINCT FROM '127.0.0.1'::inet
              AND current_setting('neon.branch_id', true) IS NULL) THEN
    RAISE EXCEPTION 'Destino DB-05 inválido';
  END IF;
END $$;
GRANT INSERT(id,name,nif,email,phone,address,active), UPDATE(name,nif,email,phone,address,active)
  ON pi4.clinics TO pi4_runtime_development;
GRANT SELECT, INSERT(id,clinic_id,doctor_name,patient_name), UPDATE(clinic_id)
  ON pi4.orders TO pi4_runtime_development;
GRANT SELECT, INSERT(id,name,active), UPDATE(name,active)
  ON pi4.work_types TO pi4_runtime_development;
GRANT SELECT, INSERT, DELETE ON pi4.work_type_stages TO pi4_runtime_development;
GRANT SELECT, INSERT(id,order_id,work_type_id) ON pi4.works TO pi4_runtime_development;
GRANT SELECT ON pi4.work_stages, pi4.v_admin_users, pi4.v_orders_summary, pi4.v_works_summary,
  pi4.v_dashboard_statistics TO pi4_runtime_development;
GRANT EXECUTE ON FUNCTION pi4.core_fields_valid(text,text,jsonb) TO pi4_runtime_development;
GRANT EXECUTE ON PROCEDURE pi4.revoke_user_sessions_audited(uuid,uuid) TO pi4_runtime_development;

DO $$
DECLARE
  runtime constant text := 'pi4_runtime_development';
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pi4.schema_migrations WHERE name='010_abd_api.sql')
     OR EXISTS (SELECT 1 FROM pg_roles WHERE rolname=runtime
                AND (rolsuper OR rolcreatedb OR rolcreaterole OR rolbypassrls OR rolreplication))
     OR has_schema_privilege(runtime,'pi4','CREATE')
     OR has_schema_privilege(runtime,'public','CREATE')
     OR has_database_privilege(runtime,current_database(),'CREATE')
     OR has_table_privilege(runtime,'pi4.schema_migrations','SELECT,INSERT,UPDATE,DELETE,TRUNCATE')
     OR has_table_privilege(runtime,'pi4.admin_audit_events','DELETE,TRUNCATE')
     OR has_any_column_privilege(runtime,'pi4.admin_audit_events','UPDATE')
     OR has_any_column_privilege(runtime,'pi4.work_stages','INSERT,UPDATE')
     OR has_table_privilege(runtime,'pi4.work_stages','DELETE,TRUNCATE')
     OR has_function_privilege(runtime,'pi4.capture_stages()','EXECUTE')
     OR NOT has_function_privilege(runtime,'pi4.revoke_user_sessions_audited(uuid,uuid)','EXECUTE') THEN
    RAISE EXCEPTION 'DB-05 recusada por privilégios incompatíveis';
  END IF;
END $$;
