CREATE INDEX works_id_text_prefix_idx
  ON pi4.works ((id::text) text_pattern_ops);
CREATE INDEX works_type_snapshot_prefix_idx
  ON pi4.works (lower(type_name_snapshot) text_pattern_ops);
CREATE INDEX work_stages_name_prefix_idx
  ON pi4.work_stages (work_id, lower(name_snapshot) text_pattern_ops);
CREATE INDEX production_events_work_recent_idx
  ON pi4.production_events (work_id, occurred_at DESC);

CREATE TABLE pi4.production_notes (
  id uuid PRIMARY KEY,
  work_id uuid NOT NULL REFERENCES pi4.production_workflows(work_id) ON DELETE RESTRICT,
  work_stage_id uuid,
  author_user_id uuid NOT NULL REFERENCES pi4.users(id) ON DELETE RESTRICT,
  content text NOT NULL CHECK (length(btrim(content)) BETWEEN 1 AND 4000),
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  FOREIGN KEY (work_id, work_stage_id)
    REFERENCES pi4.work_stages(work_id, id) ON DELETE RESTRICT
);
CREATE INDEX production_notes_work_created_idx
  ON pi4.production_notes (work_id, created_at DESC, id DESC);

CREATE TABLE pi4.production_documents (
  id uuid PRIMARY KEY,
  work_id uuid NOT NULL REFERENCES pi4.production_workflows(work_id) ON DELETE RESTRICT,
  work_stage_id uuid,
  uploaded_by_user_id uuid NOT NULL REFERENCES pi4.users(id) ON DELETE RESTRICT,
  original_name text NOT NULL CHECK (
    length(original_name) BETWEEN 1 AND 255
    AND position('/' IN original_name) = 0
    AND position(chr(92) IN original_name) = 0
  ),
  media_type text NOT NULL CHECK (
    media_type IN ('application/pdf', 'image/jpeg', 'image/png', 'model/stl')
  ),
  size_bytes bigint NOT NULL CHECK (size_bytes BETWEEN 1 AND 52428800),
  storage_key uuid NOT NULL UNIQUE,
  sha256 char(64) NOT NULL CHECK (sha256 ~ '^[0-9a-f]{64}$'),
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  FOREIGN KEY (work_id, work_stage_id)
    REFERENCES pi4.work_stages(work_id, id) ON DELETE RESTRICT
);
CREATE INDEX production_documents_work_created_idx
  ON pi4.production_documents (work_id, created_at DESC, id DESC);

CREATE TABLE pi4.production_notifications (
  id uuid PRIMARY KEY,
  recipient_user_id uuid NOT NULL REFERENCES pi4.users(id) ON DELETE RESTRICT,
  notification_type text NOT NULL CHECK (
    notification_type IN (
      'WORK_ASSIGNED', 'STAGE_AVAILABLE', 'STATE_CHANGED',
      'NOTE_ADDED', 'DOCUMENT_ADDED'
    )
  ),
  work_id uuid NOT NULL REFERENCES pi4.production_workflows(work_id) ON DELETE RESTRICT,
  work_stage_id uuid,
  source_key text NOT NULL CHECK (length(source_key) BETWEEN 1 AND 255),
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  read_at timestamptz,
  FOREIGN KEY (work_id, work_stage_id)
    REFERENCES pi4.work_stages(work_id, id) ON DELETE RESTRICT,
  UNIQUE (recipient_user_id, source_key),
  CHECK (read_at IS NULL OR read_at >= created_at)
);
CREATE INDEX production_notifications_recipient_created_idx
  ON pi4.production_notifications
    (recipient_user_id, created_at DESC, id DESC);
CREATE INDEX production_notifications_unread_idx
  ON pi4.production_notifications (recipient_user_id, created_at DESC)
  WHERE read_at IS NULL;

CREATE FUNCTION pi4.notify_production_event_assignee() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE notification_type text;
BEGIN
  IF NEW.assignee_user_id IS NULL THEN
    RETURN NEW;
  END IF;

  SELECT CASE
    WHEN NEW.operation IN ('CLAIM', 'ASSIGN', 'FORWARD') THEN 'WORK_ASSIGNED'
    WHEN NEW.operation = 'NEXT_AVAILABLE' THEN 'STAGE_AVAILABLE'
    ELSE 'STATE_CHANGED'
  END INTO notification_type;

  IF EXISTS (
    SELECT 1 FROM pi4.production_eligibilities e
    JOIN pi4.users u ON u.id = e.user_id
    JOIN pi4.user_roles r ON r.user_id = u.id
    WHERE e.user_id = NEW.assignee_user_id
      AND e.active AND u.active AND r.role_code = 'COLLABORATOR'
  ) THEN
    INSERT INTO pi4.production_notifications (
      id, recipient_user_id, notification_type, work_id, work_stage_id, source_key
    ) VALUES (
      gen_random_uuid(), NEW.assignee_user_id, notification_type, NEW.work_id,
      (SELECT work_stage_id FROM pi4.stage_executions WHERE id = NEW.execution_id),
      'event:' || NEW.id::text
    ) ON CONFLICT (recipient_user_id, source_key) DO NOTHING;
  END IF;

  RETURN NEW;
END;
$$;
CREATE TRIGGER production_event_notifications
AFTER INSERT ON pi4.production_events
FOR EACH ROW EXECUTE FUNCTION pi4.notify_production_event_assignee();

CREATE FUNCTION pi4.notify_production_note_assignee() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE recipient uuid;
BEGIN
  SELECT e.assigned_user_id INTO recipient
  FROM pi4.stage_executions e
  JOIN pi4.production_eligibilities eligibility
    ON eligibility.user_id = e.assigned_user_id AND eligibility.active
  JOIN pi4.users u ON u.id = e.assigned_user_id AND u.active
  JOIN pi4.user_roles r ON r.user_id = u.id AND r.role_code = 'COLLABORATOR'
  WHERE e.work_id = NEW.work_id
    AND e.status IN ('AVAILABLE', 'IN_PROGRESS', 'PAUSED')
    AND (NEW.work_stage_id IS NULL OR e.work_stage_id = NEW.work_stage_id)
  ORDER BY e.assigned_at DESC NULLS LAST, e.id
  LIMIT 1;

  IF recipient IS NOT NULL THEN
    INSERT INTO pi4.production_notifications (
      id, recipient_user_id, notification_type, work_id, work_stage_id, source_key
    ) VALUES (
      gen_random_uuid(), recipient, 'NOTE_ADDED', NEW.work_id, NEW.work_stage_id,
      'note:' || NEW.id::text
    ) ON CONFLICT (recipient_user_id, source_key) DO NOTHING;
  END IF;
  RETURN NEW;
END;
$$;
CREATE TRIGGER production_note_notifications
AFTER INSERT ON pi4.production_notes
FOR EACH ROW EXECUTE FUNCTION pi4.notify_production_note_assignee();

CREATE FUNCTION pi4.notify_production_document_assignee() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE recipient uuid;
BEGIN
  SELECT e.assigned_user_id INTO recipient
  FROM pi4.stage_executions e
  JOIN pi4.production_eligibilities eligibility
    ON eligibility.user_id = e.assigned_user_id AND eligibility.active
  JOIN pi4.users u ON u.id = e.assigned_user_id AND u.active
  JOIN pi4.user_roles r ON r.user_id = u.id AND r.role_code = 'COLLABORATOR'
  WHERE e.work_id = NEW.work_id
    AND e.status IN ('AVAILABLE', 'IN_PROGRESS', 'PAUSED')
    AND (NEW.work_stage_id IS NULL OR e.work_stage_id = NEW.work_stage_id)
  ORDER BY e.assigned_at DESC NULLS LAST, e.id
  LIMIT 1;

  IF recipient IS NOT NULL THEN
    INSERT INTO pi4.production_notifications (
      id, recipient_user_id, notification_type, work_id, work_stage_id, source_key
    ) VALUES (
      gen_random_uuid(), recipient, 'DOCUMENT_ADDED', NEW.work_id, NEW.work_stage_id,
      'document:' || NEW.id::text
    ) ON CONFLICT (recipient_user_id, source_key) DO NOTHING;
  END IF;
  RETURN NEW;
END;
$$;
CREATE TRIGGER production_document_notifications
AFTER INSERT ON pi4.production_documents
FOR EACH ROW EXECUTE FUNCTION pi4.notify_production_document_assignee();

CREATE TRIGGER production_notes_append_only
BEFORE UPDATE OR DELETE OR TRUNCATE ON pi4.production_notes
FOR EACH STATEMENT EXECUTE FUNCTION pi4.reject_production_event_mutation();
ALTER TABLE pi4.production_notes ENABLE ALWAYS TRIGGER production_notes_append_only;
CREATE TRIGGER production_documents_append_only
BEFORE UPDATE OR DELETE OR TRUNCATE ON pi4.production_documents
FOR EACH STATEMENT EXECUTE FUNCTION pi4.reject_production_event_mutation();
ALTER TABLE pi4.production_documents ENABLE ALWAYS TRIGGER production_documents_append_only;

REVOKE ALL ON FUNCTION pi4.notify_production_event_assignee(), pi4.notify_production_note_assignee(),
  pi4.notify_production_document_assignee() FROM PUBLIC;
