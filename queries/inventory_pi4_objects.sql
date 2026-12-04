WITH objects AS (
  SELECT CASE c.relkind WHEN 'v' THEN 'view' ELSE 'materialized view' END AS object_type,
         format('%I.%I', n.nspname, c.relname) AS object_name,
         NULL::text AS relation_name,
         false AS internal,
         NULL::boolean AS security_definer,
         c.reloptions AS options,
         pg_get_viewdef(c.oid, true) AS definition
  FROM pg_catalog.pg_class c
  JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
  WHERE n.nspname = 'pi4' AND c.relkind IN ('v', 'm')

  UNION ALL

  SELECT CASE p.prokind WHEN 'p' THEN 'procedure' ELSE 'function' END,
         format('%I.%I(%s)', n.nspname, p.proname, pg_get_function_identity_arguments(p.oid)),
         NULL, false, p.prosecdef, p.proconfig, pg_get_functiondef(p.oid)
  FROM pg_catalog.pg_proc p
  JOIN pg_catalog.pg_namespace n ON n.oid = p.pronamespace
  WHERE n.nspname = 'pi4' AND p.prokind IN ('f', 'p', 'w')

  UNION ALL

  SELECT 'trigger', t.tgname::text, format('%I.%I', n.nspname, c.relname),
         t.tgisinternal, p.prosecdef, ARRAY['enabled=' || t.tgenabled::text],
         pg_get_triggerdef(t.oid, true)
  FROM pg_catalog.pg_trigger t
  JOIN pg_catalog.pg_class c ON c.oid = t.tgrelid
  JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
  JOIN pg_catalog.pg_proc p ON p.oid = t.tgfoid
  WHERE n.nspname = 'pi4'
)
SELECT * FROM objects
ORDER BY object_type, internal, relation_name, object_name;
