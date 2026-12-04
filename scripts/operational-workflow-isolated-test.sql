-- ISOLATED TEST ONLY. Never apply this file to local shared databases or Neon.
-- These experimental authorization and forwarding-reason fields require approval.

CREATE TABLE pi4.production_eligibilities (
  user_id uuid PRIMARY KEY REFERENCES pi4.users(id) ON DELETE RESTRICT,
  active boolean NOT NULL DEFAULT true
);

CREATE TABLE pi4.production_event_reasons (
  event_id uuid PRIMARY KEY REFERENCES pi4.production_events(id) ON DELETE RESTRICT,
  reason text NOT NULL CHECK (reason ~ '[^[:space:]]')
);

CREATE TRIGGER production_event_reasons_append_only
BEFORE UPDATE OR DELETE OR TRUNCATE ON pi4.production_event_reasons
FOR EACH STATEMENT EXECUTE FUNCTION pi4.reject_production_event_mutation();
ALTER TABLE pi4.production_event_reasons ENABLE ALWAYS TRIGGER production_event_reasons_append_only;
