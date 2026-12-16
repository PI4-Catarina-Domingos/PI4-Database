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
  reason text NOT NULL CHECK (reason ~ '[^[:space:]]' AND length(reason) <= 1000),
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

CREATE TABLE pi4.production_eligibilities (
  user_id uuid PRIMARY KEY REFERENCES pi4.users(id) ON DELETE RESTRICT,
  active boolean NOT NULL DEFAULT true
);

CREATE TABLE pi4.production_event_reasons (
  event_id uuid PRIMARY KEY REFERENCES pi4.production_events(id) ON DELETE RESTRICT,
  reason text NOT NULL CHECK (reason ~ '[^[:space:]]' AND length(reason) <= 1000)
);

CREATE TRIGGER production_event_reasons_append_only
BEFORE UPDATE OR DELETE OR TRUNCATE ON pi4.production_event_reasons
FOR EACH STATEMENT EXECUTE FUNCTION pi4.reject_production_event_mutation();
ALTER TABLE pi4.production_event_reasons ENABLE ALWAYS TRIGGER production_event_reasons_append_only;

-- Uma decisão explícita do administrador inicia todas as etapas da encomenda.
-- Nenhuma encomenda anterior muda de estado ao instalar o esquema.
CREATE PROCEDURE pi4.submit_order(p_order uuid, p_admin uuid, p_status text)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE previous text;
BEGIN
  PERFORM 1 FROM pi4.users u JOIN pi4.user_roles r ON r.user_id=u.id
    WHERE u.id=p_admin AND u.active AND r.role_code='ADMIN' FOR SHARE OF u,r;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Invalid administrator' USING ERRCODE='42501';
  END IF;
  SELECT status INTO previous FROM pi4.orders WHERE id=p_order FOR UPDATE;
  IF NOT FOUND OR p_status IS NULL OR NOT (
      (previous='Novo' AND p_status='Por aceitar') OR
      (previous='Por aceitar' AND p_status='Aceite')
  ) THEN
    RAISE EXCEPTION 'Invalid order transition' USING ERRCODE='23514';
  END IF;
  UPDATE pi4.orders SET status=p_status WHERE id=p_order;
  IF p_status='Aceite' THEN
    INSERT INTO pi4.production_workflows(work_id, activated_by_user_id)
      SELECT id, p_admin FROM pi4.works WHERE order_id=p_order ORDER BY id;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Missing work' USING ERRCODE='23514';
    END IF;
    INSERT INTO pi4.stage_executions(id,work_id,work_stage_id,status)
      SELECT gen_random_uuid(),w.id,s.id,
             CASE WHEN s.position=1 THEN 'AVAILABLE' ELSE 'BLOCKED' END
      FROM pi4.works w JOIN pi4.work_stages s ON s.work_id=w.id
      WHERE w.order_id=p_order ORDER BY w.id,s.position;
  END IF;
END $$;
REVOKE ALL ON PROCEDURE pi4.submit_order(uuid,uuid,text) FROM PUBLIC;

CREATE FUNCTION pi4.check_open_order() RETURNS trigger
LANGUAGE plpgsql SET search_path = pg_catalog AS $$
BEGIN
  PERFORM 1 FROM pi4.orders WHERE id=NEW.order_id AND status IN ('Novo','Por aceitar') FOR UPDATE;
  IF NOT FOUND AND EXISTS (SELECT 1 FROM pi4.orders WHERE id=NEW.order_id) THEN
    RAISE EXCEPTION 'Order closed for new work' USING ERRCODE='23514';
  END IF;
  RETURN NEW;
END $$;
CREATE TRIGGER check_open_order BEFORE INSERT ON pi4.works
  FOR EACH ROW EXECUTE FUNCTION pi4.check_open_order();

CREATE FUNCTION pi4.check_execution_transition() RETURNS trigger
LANGUAGE plpgsql SET search_path = pg_catalog AS $$
BEGIN
  IF NEW.revision <> OLD.revision + 1 OR (
    (OLD.status='BLOCKED' AND NEW.status='AVAILABLE' AND NEW.assigned_user_id IS NULL
      AND NOT EXISTS (
        SELECT 1 FROM pi4.stage_executions e
        JOIN pi4.work_stages s ON s.id=e.work_stage_id
        JOIN pi4.work_stages current_stage ON current_stage.id=OLD.work_stage_id
        WHERE e.work_id=OLD.work_id AND s.position<current_stage.position AND e.status<>'COMPLETED'
      ))
    OR (OLD.status='AVAILABLE' AND NEW.status='AVAILABLE' AND NEW.assigned_user_id IS NOT NULL
        AND NEW.assigned_user_id IS DISTINCT FROM OLD.assigned_user_id)
    OR (NEW.assigned_user_id=OLD.assigned_user_id AND NEW.assigned_at=OLD.assigned_at AND (
      (OLD.status='AVAILABLE' AND NEW.status='IN_PROGRESS')
      OR (NEW.started_at=OLD.started_at AND (
         (OLD.status='IN_PROGRESS' AND NEW.status IN ('PAUSED','COMPLETED'))
         OR (OLD.status='PAUSED' AND NEW.status='IN_PROGRESS')
      ))
    ))
  ) IS NOT TRUE THEN
    RAISE EXCEPTION 'Invalid execution transition' USING ERRCODE='23514';
  END IF;
  RETURN NEW;
END $$;
CREATE TRIGGER check_execution_transition BEFORE UPDATE ON pi4.stage_executions
  FOR EACH ROW EXECUTE FUNCTION pi4.check_execution_transition();

-- Serializar na encomenda antes de alterar execuções de trabalhos irmãos.
CREATE FUNCTION pi4.sync_order_progress() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE parent uuid;
BEGIN
  SELECT order_id INTO parent FROM pi4.works WHERE id=NEW.work_id;
  PERFORM 1 FROM pi4.orders WHERE id=parent FOR UPDATE;
  IF NEW.status='IN_PROGRESS' THEN
    UPDATE pi4.orders SET status='Em processamento' WHERE id=parent AND status='Aceite';
  ELSIF NEW.status='COMPLETED' AND NOT EXISTS (
    SELECT 1 FROM pi4.works w LEFT JOIN pi4.stage_executions e ON e.work_id=w.id
    WHERE w.order_id=parent AND e.status IS DISTINCT FROM 'COMPLETED'
  ) THEN
    UPDATE pi4.orders SET status='Concluído' WHERE id=parent AND status='Em processamento';
  END IF;
  RETURN NULL;
END $$;
CREATE TRIGGER sync_order_progress AFTER UPDATE OF status ON pi4.stage_executions
  FOR EACH ROW WHEN (NEW.status IN ('IN_PROGRESS','COMPLETED'))
  EXECUTE FUNCTION pi4.sync_order_progress();
REVOKE ALL ON FUNCTION pi4.reject_production_event_mutation(), pi4.check_open_order(),
  pi4.check_execution_transition(),pi4.sync_order_progress() FROM PUBLIC;
