-- One ordered site document per revision. No live pointer that can drift from history.
CREATE TABLE pi4.site_media (
    id uuid PRIMARY KEY,
    author_id uuid NOT NULL REFERENCES pi4.users(id) ON DELETE RESTRICT,
    created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    media_type text NOT NULL CHECK (media_type IN
        ('image/jpeg','image/webp','image/png','video/mp4','model/gltf-binary')),
    size_bytes integer NOT NULL CHECK (size_bytes BETWEEN 1 AND 4194304),
    sha256 text NOT NULL CHECK (sha256 ~ '^[0-9a-f]{64}$')
);

CREATE TABLE pi4.site_revisions (
    version integer PRIMARY KEY CHECK (version > 0),
    author_id uuid NOT NULL REFERENCES pi4.users(id) ON DELETE RESTRICT,
    created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    action text NOT NULL CHECK (action IN ('save','publish','restore')),
    source_version integer REFERENCES pi4.site_revisions(version) ON DELETE RESTRICT,
    content jsonb NOT NULL,
    CHECK (jsonb_typeof(content) = 'object'
           AND content ?& ARRAY['name','sections','seoTitle','seoDescription','logo']
           AND jsonb_typeof(content->'sections') = 'array'
           AND octet_length(content::text) <= 98304),
    CHECK ((source_version IS NULL) = (action = 'save')),
    CHECK (source_version < version),
    CHECK (action <> 'publish' OR source_version = version - 1)
);
CREATE INDEX site_published ON pi4.site_revisions (version DESC) WHERE action = 'publish';
REVOKE ALL ON pi4.site_revisions, pi4.site_media FROM PUBLIC;
