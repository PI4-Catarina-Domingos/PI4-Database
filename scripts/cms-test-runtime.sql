-- Only for disposable loopback test databases. Not a grant for Neon.
DO $$
BEGIN
  IF current_database() NOT IN ('pi4_core_test','pi4_upgrade_test')
     OR inet_server_addr() IS DISTINCT FROM '127.0.0.1'::inet
     OR current_setting('neon.branch_id',true) IS NOT NULL
     OR NOT EXISTS (SELECT FROM pi4.schema_migrations WHERE name='015_site_revisions.sql')
     OR NOT EXISTS (SELECT FROM pi4.schema_migrations WHERE name='016_access_events.sql')
  THEN RAISE EXCEPTION 'CMS test database required'; END IF;
  GRANT SELECT, INSERT (version, author_id, action, source_version, content)
    ON pi4.site_revisions TO pi4_runtime_development;
  GRANT SELECT, INSERT (id, author_id, media_type, size_bytes, sha256)
    ON pi4.site_media TO pi4_runtime_development;
  GRANT INSERT (id, actor_id, resource, resource_id) ON pi4.access_events TO pi4_runtime_development;
END $$;
