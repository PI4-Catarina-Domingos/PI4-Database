-- Aplicar na mesma transação que 011–013. O workflow é ativado separadamente.
DO $$
BEGIN
  IF NOT ((current_database()='neondb'
           AND current_setting('neon.branch_id',true) IS NOT DISTINCT FROM 'br-icy-hall-bjuudymk')
       OR (current_database() IN ('pi4_core_test','pi4_upgrade_test')
           AND inet_server_addr() IS NOT DISTINCT FROM '127.0.0.1'::inet
           AND current_setting('neon.branch_id',true) IS NULL))
     OR (SELECT count(*) FROM pi4.schema_migrations WHERE name IN
       ('010_abd_api.sql','011_patients.sql','012_operational_workflow.sql',
        '013_operational_collaboration.sql')) <> 4
  THEN RAISE EXCEPTION 'Destino OP-01 inválido'; END IF;
END $$;
GRANT EXECUTE ON FUNCTION pi4.operational_fields_valid(text,text,jsonb) TO pi4_runtime_development;
GRANT SELECT, INSERT(id,clinic_id,name), UPDATE(name,active,revision)
  ON pi4.patients TO pi4_runtime_development;
GRANT INSERT(patient_id) ON pi4.orders TO pi4_runtime_development;
-- Na development, a execução da procedure é a permissão concedida na ativação.
-- Nos dois destinos locais descartáveis, ativar para os testes de integração.
DO $$
BEGIN
  IF current_database() IN ('pi4_core_test','pi4_upgrade_test') THEN
    GRANT EXECUTE ON PROCEDURE pi4.submit_order(uuid,uuid,text) TO pi4_runtime_development;
  END IF;
END $$;
GRANT SELECT, INSERT(user_id,active), UPDATE(active) ON pi4.production_eligibilities TO pi4_runtime_development;
GRANT SELECT, UPDATE(revision) ON pi4.production_workflows TO pi4_runtime_development;
GRANT SELECT, UPDATE(status,assigned_user_id,assigned_at,started_at,completed_at,revision)
  ON pi4.stage_executions TO pi4_runtime_development;
GRANT SELECT, INSERT(id,execution_id,paused_by_user_id,reason), UPDATE(resumed_at,resumed_by_user_id)
  ON pi4.stage_pauses TO pi4_runtime_development;
GRANT SELECT, INSERT(id,work_id,execution_id,actor_user_id,operation,assignee_user_id,work_revision,event_sequence)
  ON pi4.production_events TO pi4_runtime_development;
GRANT SELECT, INSERT ON pi4.production_event_reasons TO pi4_runtime_development;
GRANT SELECT, INSERT(id,work_id,work_stage_id,author_user_id,content)
  ON pi4.production_notes TO pi4_runtime_development;
GRANT SELECT, INSERT(id,work_id,work_stage_id,uploaded_by_user_id,original_name,media_type,size_bytes,storage_key,sha256)
  ON pi4.production_documents TO pi4_runtime_development;
GRANT SELECT, UPDATE(read_at) ON pi4.production_notifications TO pi4_runtime_development;

DO $$
DECLARE
  runtime constant text := 'pi4_runtime_development';
BEGIN
  -- A conta de gestão pode administrar a role sem ter autorização para SET ROLE.
  -- Validar a ACL efetiva por nome dentro da transação.
  IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname=runtime
             AND (rolsuper OR rolcreatedb OR rolcreaterole OR rolbypassrls OR rolreplication))
     OR has_database_privilege(runtime,current_database(),'CREATE')
     OR has_schema_privilege(runtime,'pi4','CREATE')
     OR has_schema_privilege(runtime,'public','CREATE')
     OR has_table_privilege(runtime,'pi4.schema_migrations','SELECT,INSERT,UPDATE,DELETE,TRUNCATE')
     OR has_column_privilege(runtime,'pi4.orders','status','UPDATE')
     OR has_any_column_privilege(runtime,'pi4.stage_executions','INSERT')
     OR has_any_column_privilege(runtime,'pi4.production_workflows','INSERT')
     OR has_any_column_privilege(runtime,'pi4.production_notifications','INSERT')
     OR has_function_privilege(runtime,'pi4.sync_order_progress()','EXECUTE')
     OR has_function_privilege(runtime,'pi4.submit_order(uuid,uuid,text)','EXECUTE')
        IS DISTINCT FROM (current_database() IN ('pi4_core_test','pi4_upgrade_test'))
     OR NOT has_function_privilege(runtime,'pi4.operational_fields_valid(text,text,jsonb)','EXECUTE')
     OR NOT has_column_privilege(runtime,'pi4.patients','name','INSERT')
     OR NOT has_column_privilege(runtime,'pi4.orders','patient_id','INSERT')
     OR NOT has_column_privilege(runtime,'pi4.stage_executions','status','UPDATE')
     OR NOT has_column_privilege(runtime,'pi4.production_notifications','read_at','UPDATE')
     OR EXISTS (
       SELECT 1 FROM unnest(ARRAY['admin_audit_events','production_events',
         'production_event_reasons','production_notes','production_documents']) AS t(name)
       WHERE has_any_column_privilege(runtime,'pi4.'||name,'UPDATE')
          OR has_table_privilege(runtime,'pi4.'||name,'DELETE,TRUNCATE')
     )
  THEN RAISE EXCEPTION 'Privilégios OP-01 incompatíveis'; END IF;
END $$;
