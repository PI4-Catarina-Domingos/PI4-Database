-- Staging only. Verify effective access as well as direct and PUBLIC ACLs.
-- Run before recovery commits, and again in a read-only transaction after provisioning.
DO $archive$
DECLARE
  archived oid := 'pi4_before_recovery_20261228'::regnamespace;
  app oid;
BEGIN
  IF current_database() <> 'neondb'
     OR current_setting('neon.branch_id', true) IS DISTINCT FROM 'br-soft-pine-bjdi08p1'
     OR to_regrole('pi4_runtime_development') IS NULL
     OR (SELECT count(*) FROM pg_class WHERE relnamespace=archived AND relkind='r') <> 25
  THEN RAISE EXCEPTION 'Arquivo ou destino inesperado'; END IF;

  -- Default EXECUTE for PUBLIC is implicit if proacl is null.
  IF EXISTS (SELECT FROM pg_namespace n, LATERAL aclexplode(n.nspacl) a
             WHERE n.oid=archived AND a.grantee<>n.nspowner)
     OR EXISTS (SELECT FROM pg_class c, LATERAL aclexplode(c.relacl) a
                WHERE c.relnamespace=archived AND a.grantee<>c.relowner)
     OR EXISTS (SELECT FROM pg_attribute t JOIN pg_class c ON c.oid=t.attrelid
                CROSS JOIN LATERAL aclexplode(t.attacl) a
                WHERE c.relnamespace=archived AND a.grantee<>c.relowner)
     OR EXISTS (SELECT FROM pg_proc p, LATERAL aclexplode(coalesce(p.proacl,acldefault('f',p.proowner))) a
                WHERE p.pronamespace=archived AND a.grantee<>p.proowner)
  THEN RAISE EXCEPTION 'Permissões residuais no arquivo'; END IF;

  FOR app IN SELECT oid FROM pg_roles WHERE rolname IN ('pi4_runtime_development','pi4_runtime_staging')
  LOOP
    IF has_schema_privilege(app,archived,'USAGE,CREATE')
       OR EXISTS (SELECT FROM pg_auth_members WHERE member=app)
       OR EXISTS (SELECT FROM pg_class WHERE relnamespace=archived AND relkind IN ('r','v')
                  AND (has_table_privilege(app,oid,'SELECT,INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER,MAINTAIN')
                       OR has_any_column_privilege(app,oid,'SELECT,INSERT,UPDATE,REFERENCES')))
       OR EXISTS (SELECT FROM pg_proc WHERE pronamespace=archived AND has_function_privilege(app,oid,'EXECUTE'))
    THEN RAISE EXCEPTION 'Acesso efetivo ao arquivo por uma role da aplicação'; END IF;
  END LOOP;
END $archive$;
