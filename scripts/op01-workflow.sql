-- Usar numa transação com SET LOCAL pi4.workflow_request = 'on' ou 'off'.
-- Executar separadamente do migrador, após validar o ledger e os dados.
DO $$
DECLARE
  requested text := current_setting('pi4.workflow_request',true);
  runtime constant text := 'pi4_runtime_development';
BEGIN
  IF current_database() <> 'neondb'
     OR current_setting('neon.branch_id',true) IS DISTINCT FROM 'br-icy-hall-bjuudymk'
     OR current_user = runtime THEN
    RAISE EXCEPTION 'Destino ou role de configuração OP-01 inválido';
  END IF;
  PERFORM pg_advisory_xact_lock(412026,1);
  IF requested = 'off' THEN
    REVOKE EXECUTE ON PROCEDURE pi4.submit_order(uuid,uuid,text) FROM pi4_runtime_development;
  ELSIF requested = 'on' THEN
    IF (SELECT count(*) FROM pi4.schema_migrations) <> 13
       OR (SELECT count(*) FROM pi4.schema_migrations WHERE name IN
            ('011_patients.sql','012_operational_workflow.sql','013_operational_collaboration.sql')) <> 3
       OR EXISTS (SELECT 1 FROM pg_constraint WHERE connamespace='pi4'::regnamespace AND NOT convalidated)
       OR EXISTS (SELECT 1 FROM pg_trigger t JOIN pg_class c ON c.oid=t.tgrelid
                  WHERE c.relnamespace='pi4'::regnamespace AND t.tgenabled NOT IN ('O','A'))
       OR NOT has_column_privilege(runtime,'pi4.stage_executions','revision','UPDATE')
       OR NOT has_column_privilege(runtime,'pi4.production_notifications','read_at','UPDATE')
       OR has_column_privilege(runtime,'pi4.orders','status','UPDATE')
       OR has_schema_privilege(runtime,'pi4','CREATE') THEN
      RAISE EXCEPTION 'Pré-condições OP-01 em falta';
    END IF;
    GRANT EXECUTE ON PROCEDURE pi4.submit_order(uuid,uuid,text) TO pi4_runtime_development;
  ELSE
    RAISE EXCEPTION 'Definir explicitamente pi4.workflow_request na transação';
  END IF;
  IF has_function_privilege(runtime,'pi4.submit_order(uuid,uuid,text)','EXECUTE')
     IS DISTINCT FROM (requested='on') THEN
    RAISE EXCEPTION 'A permissão para iniciar workflows não corresponde ao estado pedido';
  END IF;
END $$;
