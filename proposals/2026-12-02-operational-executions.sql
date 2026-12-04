-- PROPOSTA NÃO APLICADA · Sprint 3.5
-- Fora do migrador. Requer aprovação da estrutura e das decisões identificadas
-- em PI4-Django/docs/OPERATIONAL-API.md. Sem versão, backfill, ativação ou GRANT.
-- Pressupõe o MVP com uma execução por snapshot e no máximo uma etapa ativa.
-- A presença de um trabalho existente não demonstra aceitação para produção.

BEGIN;

-- A FK composta das execuções protege a correspondência entre etapa e trabalho.
ALTER TABLE pi4.work_stages
  ADD CONSTRAINT work_stages_work_id_id_key UNIQUE (work_id, id);

CREATE TABLE pi4.production_workflows (
  work_id uuid PRIMARY KEY REFERENCES pi4.works(id) ON DELETE RESTRICT,
  activated_by_user_id uuid NOT NULL REFERENCES pi4.users(id) ON DELETE RESTRICT,
  activated_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  revision bigint NOT NULL DEFAULT 1 CHECK (revision > 0)
);

CREATE TABLE pi4.stage_executions (
  id uuid PRIMARY KEY,
  work_id uuid NOT NULL REFERENCES pi4.production_workflows(work_id) ON DELETE RESTRICT,
  work_stage_id uuid NOT NULL UNIQUE,
  status text NOT NULL CHECK (status IN ('BLOCKED', 'AVAILABLE', 'IN_PROGRESS', 'PAUSED', 'COMPLETED')),
  assigned_user_id uuid REFERENCES pi4.users(id) ON DELETE RESTRICT,
  assigned_at timestamptz,
  started_at timestamptz,
  completed_at timestamptz,
  revision bigint NOT NULL DEFAULT 1 CHECK (revision > 0),
  UNIQUE (work_id, id),
  FOREIGN KEY (work_id, work_stage_id) REFERENCES pi4.work_stages(work_id, id) ON DELETE RESTRICT,
  CHECK ((assigned_user_id IS NULL) = (assigned_at IS NULL)),
  CHECK (status <> 'BLOCKED' OR assigned_user_id IS NULL),
  CHECK ((status IN ('IN_PROGRESS', 'PAUSED', 'COMPLETED')) = (started_at IS NOT NULL)),
  CHECK ((status = 'COMPLETED') = (completed_at IS NOT NULL)),
  CHECK (started_at IS NULL OR (assigned_at IS NOT NULL AND started_at >= assigned_at)),
  CHECK (completed_at IS NULL OR completed_at >= started_at)
);

CREATE UNIQUE INDEX stage_executions_one_live_per_work
  ON pi4.stage_executions (work_id)
  WHERE status IN ('AVAILABLE', 'IN_PROGRESS', 'PAUSED');

CREATE INDEX stage_executions_current_assignee_idx
  ON pi4.stage_executions (assigned_user_id, work_id)
  WHERE status IN ('AVAILABLE', 'IN_PROGRESS', 'PAUSED');

CREATE INDEX stage_executions_unassigned_idx
  ON pi4.stage_executions (work_id)
  WHERE status = 'AVAILABLE' AND assigned_user_id IS NULL;

CREATE TABLE pi4.stage_pauses (
  id uuid PRIMARY KEY,
  execution_id uuid NOT NULL REFERENCES pi4.stage_executions(id) ON DELETE RESTRICT,
  paused_by_user_id uuid NOT NULL REFERENCES pi4.users(id) ON DELETE RESTRICT,
  reason text NOT NULL CHECK (reason ~ '[^[:space:]]'),
  paused_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  resumed_by_user_id uuid REFERENCES pi4.users(id) ON DELETE RESTRICT,
  resumed_at timestamptz,
  CHECK ((resumed_by_user_id IS NULL) = (resumed_at IS NULL)),
  CHECK (resumed_at IS NULL OR resumed_at >= paused_at)
);

CREATE UNIQUE INDEX stage_pauses_one_open_per_execution
  ON pi4.stage_pauses (execution_id)
  WHERE resumed_at IS NULL;

CREATE TABLE pi4.production_events (
  id uuid PRIMARY KEY,
  work_id uuid NOT NULL,
  execution_id uuid NOT NULL,
  actor_user_id uuid NOT NULL REFERENCES pi4.users(id) ON DELETE RESTRICT,
  operation text NOT NULL CHECK (operation IN (
    'CLAIM', 'ASSIGN', 'START', 'PAUSE', 'RESUME', 'COMPLETE', 'FORWARD', 'NEXT_AVAILABLE'
  )),
  assignee_user_id uuid REFERENCES pi4.users(id) ON DELETE RESTRICT,
  occurred_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  work_revision bigint NOT NULL CHECK (work_revision > 0),
  event_sequence integer NOT NULL CHECK (event_sequence > 0),
  UNIQUE (work_id, work_revision, event_sequence),
  FOREIGN KEY (work_id, execution_id) REFERENCES pi4.stage_executions(work_id, id) ON DELETE RESTRICT
);

CREATE FUNCTION pi4.reject_production_event_mutation() RETURNS trigger
LANGUAGE plpgsql SET search_path = pg_catalog AS $$
BEGIN
  RAISE EXCEPTION 'Production events are append-only' USING ERRCODE = '23514';
END;
$$;

CREATE TRIGGER production_events_append_only
BEFORE UPDATE OR DELETE OR TRUNCATE ON pi4.production_events
FOR EACH STATEMENT EXECUTE FUNCTION pi4.reject_production_event_mutation();
ALTER TABLE pi4.production_events ENABLE ALWAYS TRIGGER production_events_append_only;

-- A API deve validar sob lock os gates de recurso, aceitação, revisão e identidade
-- e manter coerentes execução, pausa, evento e sucessora na mesma transação.
-- D06, D13 e D24 podem exigir campos e restrições adicionais antes da promoção.
COMMIT;
