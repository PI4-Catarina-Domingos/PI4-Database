-- Access metadata only. Never copy clinical content, search text or file names.
CREATE TABLE pi4.access_events (
    id uuid PRIMARY KEY,
    actor_id uuid NOT NULL REFERENCES pi4.users(id) ON DELETE RESTRICT,
    occurred_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    resource text NOT NULL CHECK (resource IN ('document','notes','patient','order','mobile_sync')),
    resource_id uuid
);
CREATE INDEX access_events_by_actor ON pi4.access_events(actor_id, occurred_at DESC);
CREATE INDEX access_events_by_time ON pi4.access_events(occurred_at);
REVOKE ALL ON pi4.access_events FROM PUBLIC;
