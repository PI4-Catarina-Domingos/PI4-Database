-- Read-only. No application values, credentials or clinical rows.
SELECT c.relname AS relation, a.attnum AS ordinal, a.attname AS column_name,
       pg_catalog.format_type(a.atttypid, a.atttypmod) AS data_type,
       a.attnotnull AS required,
       (SELECT string_agg(con.conname, ', ' ORDER BY con.conname)
          FROM pg_catalog.pg_constraint con
         WHERE con.conrelid=c.oid AND a.attnum=ANY(con.conkey)) AS constraints
  FROM pg_catalog.pg_class c
  JOIN pg_catalog.pg_namespace n ON n.oid=c.relnamespace
  JOIN pg_catalog.pg_attribute a ON a.attrelid=c.oid
 WHERE n.nspname='pi4' AND c.relkind IN ('r','p','v','m')
   AND a.attnum>0 AND NOT a.attisdropped
 ORDER BY c.relname, a.attnum;
