-- Apenas para os clusters descartáveis. Não concede DDL nem escrita direta de estados.
DO $$
BEGIN
  IF current_database() NOT IN ('pi4_core_test','pi4_upgrade_test')
     OR inet_server_addr() IS DISTINCT FROM '127.0.0.1'::inet
     OR current_setting('neon.branch_id',true) IS NOT NULL
     OR NOT EXISTS (SELECT 1 FROM pi4.schema_migrations WHERE name='013_operational_collaboration.sql')
  THEN RAISE EXCEPTION 'Destino OP-01 inválido'; END IF;
END $$;
GRANT EXECUTE ON FUNCTION pi4.operational_fields_valid(text,text,jsonb) TO pi4_runtime_development;
GRANT SELECT, INSERT(id,clinic_id,name), UPDATE(name,active,revision)
  ON pi4.patients TO pi4_runtime_development;
GRANT INSERT(patient_id) ON pi4.orders TO pi4_runtime_development;
GRANT EXECUTE ON PROCEDURE pi4.submit_order(uuid,uuid,text) TO pi4_runtime_development;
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
