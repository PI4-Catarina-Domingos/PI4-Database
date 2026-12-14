-- DB-05. Atribuição da clínica e captura transacional do catálogo.
-- 006–008 preservam os hashes dos aliases já distribuídos.
ALTER TABLE pi4.clinics ADD COLUMN updated_at timestamptz NOT NULL DEFAULT now();
ALTER TABLE pi4.orders ADD COLUMN updated_at timestamptz NOT NULL DEFAULT now();
ALTER TABLE pi4.work_types ADD COLUMN updated_at timestamptz NOT NULL DEFAULT now();
CREATE INDEX orders_status_created_idx ON pi4.orders(status, created_at DESC, id DESC);
CREATE INDEX works_type_idx ON pi4.works(work_type_id);
CREATE INDEX orders_patient_idx ON pi4.orders(clinic_id, patient_name, created_at DESC);

CREATE FUNCTION pi4.touch_updated_at() RETURNS trigger LANGUAGE plpgsql
SET search_path = pg_catalog AS $$
BEGIN
  NEW.updated_at := clock_timestamp();
  RETURN NEW;
END $$;
CREATE TRIGGER clinics_touch BEFORE UPDATE ON pi4.clinics
  FOR EACH ROW EXECUTE FUNCTION pi4.touch_updated_at();
CREATE TRIGGER orders_touch BEFORE UPDATE ON pi4.orders
  FOR EACH ROW EXECUTE FUNCTION pi4.touch_updated_at();
CREATE TRIGGER work_types_touch BEFORE UPDATE ON pi4.work_types
  FOR EACH ROW EXECUTE FUNCTION pi4.touch_updated_at();

CREATE FUNCTION pi4.validate_order_entry() RETURNS trigger LANGUAGE plpgsql
SET search_path = pg_catalog AS $$
BEGIN
  IF TG_OP = 'INSERT' AND NEW.status <> 'Novo' THEN
    RAISE EXCEPTION 'Invalid initial status' USING ERRCODE = '23514';
  END IF;
  IF TG_OP = 'UPDATE' AND OLD.clinic_id IS NOT NULL AND NEW.clinic_id IS DISTINCT FROM OLD.clinic_id THEN
    RAISE EXCEPTION 'Cannot transfer an order between clinics' USING ERRCODE = '23514';
  END IF;
  IF NEW.clinic_id IS NOT NULL THEN
    PERFORM 1 FROM pi4.clinics WHERE id = NEW.clinic_id AND active FOR SHARE;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Invalid clinic' USING ERRCODE = '23514';
    END IF;
  END IF;
  RETURN NEW;
END $$;
CREATE TRIGGER order_entry BEFORE INSERT OR UPDATE OF clinic_id ON pi4.orders
  FOR EACH ROW EXECUTE FUNCTION pi4.validate_order_entry();

-- O runtime só insere uma referência ao tipo. A BD gera posição, nome e etapas.
CREATE FUNCTION pi4.prepare_work() RETURNS trigger LANGUAGE plpgsql
SET search_path = pg_catalog AS $$
BEGIN
  PERFORM 1 FROM pi4.orders WHERE id = NEW.order_id FOR UPDATE;
  SELECT coalesce(max(position),0)+1 INTO NEW.position FROM pi4.works WHERE order_id = NEW.order_id;
  IF NEW.position > 50 THEN
    RAISE EXCEPTION 'Order capacity exceeded' USING ERRCODE = '23514';
  END IF;
  SELECT name INTO NEW.type_name_snapshot FROM pi4.work_types
    WHERE id = NEW.work_type_id AND active FOR SHARE;
  IF NOT FOUND OR NOT EXISTS (
    SELECT 1 FROM pi4.work_type_stages WHERE work_type_id = NEW.work_type_id
    HAVING count(*) > 0 AND count(*) = max(position)
  ) THEN
    RAISE EXCEPTION 'Invalid work type or stages' USING ERRCODE = '23514';
  END IF;
  RETURN NEW;
END $$;
CREATE TRIGGER prepare_work BEFORE INSERT ON pi4.works
  FOR EACH ROW EXECUTE FUNCTION pi4.prepare_work();

-- Só o trigger pode escrever no histórico. Sem SQL dinâmico ou nomes não qualificados.
CREATE FUNCTION pi4.capture_stages() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, pg_temp AS $$
BEGIN
  INSERT INTO pi4.work_stages(id, work_id, position, name_snapshot)
  SELECT gen_random_uuid(), NEW.id, position, name
  FROM pi4.work_type_stages WHERE work_type_id = NEW.work_type_id ORDER BY position;
  RETURN NULL;
END $$;
REVOKE ALL ON FUNCTION pi4.capture_stages() FROM PUBLIC;
CREATE TRIGGER capture_stages AFTER INSERT ON pi4.works
  FOR EACH ROW EXECUTE FUNCTION pi4.capture_stages();
CREATE TRIGGER immutable_work_position BEFORE UPDATE OF position, id OR DELETE ON pi4.works
  FOR EACH ROW EXECUTE FUNCTION pi4.reject_snapshot_mutation();
REVOKE EXECUTE ON FUNCTION pi4.touch_updated_at(), pi4.prepare_work(), pi4.validate_order_entry(),
  pi4.enforce_order_status_transition() FROM PUBLIC;

-- Reutiliza a lista de campos validada em 005 e alarga apenas o domínio novo.
ALTER TABLE pi4.admin_audit_events
  DROP CONSTRAINT admin_audit_events_entity_type_check,
  DROP CONSTRAINT admin_audit_events_changed_fields_check,
  ADD CONSTRAINT admin_audit_events_entity_type_check CHECK (
    entity_type IN ('USER','DOCTOR','COLLABORATOR','CLINIC','ORDER','WORK','WORK_TYPE')
  );
CREATE FUNCTION pi4.core_fields_valid(entity text, op text, fields jsonb) RETURNS boolean
LANGUAGE sql IMMUTABLE STRICT PARALLEL SAFE SET search_path = pg_catalog AS $$
  SELECT CASE WHEN jsonb_typeof(fields) <> 'array' THEN false
    WHEN entity IN ('USER','COLLABORATOR','DOCTOR')
      THEN pi4.admin_audit_changed_fields_valid(entity, op, fields)
    ELSE jsonb_array_length(fields) > 0 AND
      jsonb_array_length(fields) = (SELECT count(DISTINCT value) FROM jsonb_array_elements(fields))
      AND CASE entity
        WHEN 'CLINIC' THEN op IN ('CREATE','UPDATE') AND fields <@
          '["name","nif","email","phone","address","active"]'::jsonb
        WHEN 'WORK_TYPE' THEN op IN ('CREATE','UPDATE') AND fields <@ '["name","active","stages"]'::jsonb
        WHEN 'WORK' THEN op = 'CREATE' AND fields = '["work_type_id"]'::jsonb
        WHEN 'ORDER' THEN (op = 'CREATE' AND fields <@ '["clinic_id","doctor_name","patient_name"]'::jsonb)
          OR (op = 'UPDATE' AND fields IN ('["clinic_id"]'::jsonb,'["status"]'::jsonb))
        ELSE false END END
$$;
REVOKE ALL ON FUNCTION pi4.core_fields_valid(text,text,jsonb) FROM PUBLIC;
ALTER TABLE pi4.admin_audit_events ADD CONSTRAINT admin_audit_events_changed_fields_check
  CHECK (pi4.core_fields_valid(entity_type, operation, changed_fields));
