-- Catalogues only. Walk dependants including view rules, FKs, triggers, defaults and TOAST.
-- An outside view's rewrite rule, for example, has an edge back to its own relation.
WITH RECURSIVE tree(cls, obj) AS (
  SELECT 'pg_namespace'::regclass::oid, 'pi4'::regnamespace::oid
  UNION
  SELECT d.classid, d.objid FROM pg_depend d
  JOIN tree t ON (d.refclassid, d.refobjid) = (t.cls, t.obj)
), objects AS (
  SELECT t.*, i.type, i.schema AS ns
  FROM tree t CROSS JOIN LATERAL pg_identify_object(t.cls,t.obj,0) i
), relations AS (
  SELECT * FROM pg_class WHERE relnamespace = 'pi4'::regnamespace
), routines AS (
  SELECT * FROM pg_proc WHERE pronamespace = 'pi4'::regnamespace
), boundaries AS (
  SELECT d.* FROM tree t JOIN pg_depend d ON (d.classid,d.objid) = (t.cls,t.obj)
  WHERE NOT EXISTS (SELECT FROM tree z WHERE (z.cls,z.obj)=(d.refclassid,d.refobjid))
    AND NOT (d.refclassid='pg_language'::regclass AND d.deptype='n' AND
             d.refobjid IN (SELECT oid FROM pg_language WHERE lanname IN ('plpgsql','sql')))
)
SELECT
  n.oid::text AS schema_id,
  (SELECT jsonb_object_agg(type, total) FROM
     (SELECT type, count(*) total FROM objects GROUP BY type) counts) AS objects,
  (SELECT array_agg(relname::text ORDER BY relname COLLATE "C")
     FROM relations WHERE relkind='r') AS tables,
  (SELECT count(*)::int FROM boundaries) AS boundary_edges,
  (SELECT count(*)::int FROM objects WHERE
    (ns IS NOT NULL AND ns NOT IN ('pi4','pg_toast')) OR
    cls NOT IN ('pg_class'::regclass, 'pg_proc'::regclass, 'pg_type'::regclass,
      'pg_constraint'::regclass, 'pg_attrdef'::regclass, 'pg_trigger'::regclass,
      'pg_rewrite'::regclass, 'pg_namespace'::regclass)) AS unexpected_objects,
  (SELECT count(*)::int FROM pg_proc p JOIN pg_namespace s ON s.oid=p.pronamespace
     WHERE s.nspname NOT IN ('pg_catalog','information_schema','pi4')
       AND (p.prosrc ILIKE '%pi4%' OR array_to_string(p.proconfig,',') ILIKE '%pi4%')) AS external_code,
  -- Markers are only used to invalidate approvals after catalogue changes. No row contents.
  (SELECT string_agg(cls::text||':'||obj::text, ',' ORDER BY cls,obj) FROM tree) AS object_ids,
  (SELECT string_agg(c.oid::text||':'||c.xmin::text, ',' ORDER BY c.oid)
     FROM pg_class c WHERE relnamespace=n.oid) AS relation_versions,
  (SELECT string_agg(p.oid::text||':'||p.xmin::text, ',' ORDER BY p.oid)
     FROM pg_proc p WHERE pronamespace=n.oid) AS routine_versions,
  n.xmin::text AS schema_version,
  (SELECT count(*)::int FROM aclexplode(n.nspacl) a WHERE a.grantee<>n.nspowner
     AND a.grantee='pi4_runtime_development'::regrole AND privilege_type='USAGE'
     AND NOT is_grantable) AS inherited_usage,
  (SELECT count(*)::int FROM aclexplode(n.nspacl) a WHERE a.grantee<>n.nspowner) AS schema_grants,
  n.nspowner=current_user::regrole AND
    NOT EXISTS (SELECT FROM relations WHERE relowner<>n.nspowner OR relkind NOT IN ('r','i','v')
                OR relpersistence<>'p' OR relrowsecurity OR relispartition) AND
    NOT EXISTS (SELECT FROM routines WHERE proowner<>n.nspowner) AS owned_and_plain,
  NOT EXISTS (SELECT FROM pg_event_trigger WHERE evtenabled<>'D') AND
    NOT EXISTS (SELECT FROM pg_publication) AND
    NOT EXISTS (SELECT FROM pg_default_acl WHERE defaclnamespace=0 AND defaclrole=n.nspowner) AND
    NOT EXISTS (SELECT FROM pg_namespace WHERE nspname !~ '^pg_' AND
                nspname NOT IN ('information_schema','pi4','public')) AND
    NOT EXISTS (SELECT FROM pg_class WHERE relnamespace='public'::regnamespace
                AND relkind IN ('r','p','m','f','v','S')) AS dedicated
FROM pg_namespace n WHERE n.nspname='pi4';
