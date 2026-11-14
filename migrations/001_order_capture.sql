-- Incremento técnico aprovado em 2026-11-12; sem máquina de estados de negócio.
-- Executado numa transação pelo runner. Nunca editar depois de aplicado.
CREATE TABLE pi4.clinics (
  id uuid PRIMARY KEY,
  name text NOT NULL CHECK (length(btrim(name)) BETWEEN 1 AND 200)
);
CREATE TABLE pi4.work_types (
  id uuid PRIMARY KEY,
  name text NOT NULL CHECK (length(btrim(name)) BETWEEN 1 AND 200),
  active boolean NOT NULL DEFAULT true
);
CREATE TABLE pi4.work_type_stages (
  id uuid PRIMARY KEY,
  work_type_id uuid NOT NULL REFERENCES pi4.work_types(id),
  position integer NOT NULL CHECK (position > 0),
  name text NOT NULL CHECK (length(btrim(name)) BETWEEN 1 AND 200),
  UNIQUE (work_type_id, position)
);
CREATE TABLE pi4.orders (
  id uuid PRIMARY KEY,
  clinic_id uuid REFERENCES pi4.clinics(id),
  doctor_name text NOT NULL CHECK (length(btrim(doctor_name)) BETWEEN 1 AND 200),
  patient_name text NOT NULL CHECK (length(btrim(patient_name)) BETWEEN 1 AND 200),
  created_at timestamptz NOT NULL DEFAULT clock_timestamp()
);
CREATE TABLE pi4.works (
  id uuid PRIMARY KEY,
  order_id uuid NOT NULL REFERENCES pi4.orders(id),
  position integer NOT NULL CHECK (position > 0),
  work_type_id uuid NOT NULL REFERENCES pi4.work_types(id),
  type_name_snapshot text NOT NULL CHECK (length(btrim(type_name_snapshot)) BETWEEN 1 AND 200),
  UNIQUE (order_id, position)
);
CREATE TABLE pi4.work_stages (
  id uuid PRIMARY KEY,
  work_id uuid NOT NULL REFERENCES pi4.works(id),
  position integer NOT NULL CHECK (position > 0),
  name_snapshot text NOT NULL CHECK (length(btrim(name_snapshot)) BETWEEN 1 AND 200),
  UNIQUE (work_id, position)
);
CREATE INDEX orders_clinic_created_id ON pi4.orders(clinic_id, created_at DESC, id DESC);
CREATE INDEX orders_created_id ON pi4.orders(created_at DESC, id DESC);

CREATE FUNCTION pi4.ensure_order_has_works() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE target uuid;
BEGIN
  IF TG_TABLE_NAME = 'orders' THEN target := NEW.id;
  ELSE target := OLD.order_id;
  END IF;
  IF EXISTS (SELECT 1 FROM pi4.orders WHERE id = target) AND
     NOT EXISTS (SELECT 1 FROM pi4.works WHERE order_id = target) THEN
    RAISE EXCEPTION 'Order requires works' USING ERRCODE = '23514';
  END IF;
  RETURN NULL;
END;
$$;
CREATE CONSTRAINT TRIGGER order_requires_works AFTER INSERT ON pi4.orders
  DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION pi4.ensure_order_has_works();
CREATE CONSTRAINT TRIGGER preserve_order_works AFTER DELETE OR UPDATE ON pi4.works
  DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION pi4.ensure_order_has_works();

CREATE FUNCTION pi4.ensure_work_has_stages() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE target uuid;
BEGIN
  IF TG_TABLE_NAME = 'works' THEN target := NEW.id;
  ELSE target := OLD.work_id;
  END IF;
  IF EXISTS (SELECT 1 FROM pi4.works WHERE id = target) AND
     NOT EXISTS (SELECT 1 FROM pi4.work_stages WHERE work_id = target) THEN
    RAISE EXCEPTION 'Work requires stage snapshots' USING ERRCODE = '23514';
  END IF;
  RETURN NULL;
END;
$$;
CREATE CONSTRAINT TRIGGER work_requires_stages AFTER INSERT ON pi4.works
  DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION pi4.ensure_work_has_stages();
CREATE CONSTRAINT TRIGGER preserve_work_stages AFTER DELETE OR UPDATE ON pi4.work_stages
  DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION pi4.ensure_work_has_stages();

-- Snapshots históricos não podem ser editados nem removidos por comandos comuns.
CREATE FUNCTION pi4.reject_snapshot_mutation() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  RAISE EXCEPTION 'Historical snapshots are immutable' USING ERRCODE = '23514';
END;
$$;
CREATE TRIGGER immutable_work_stages BEFORE UPDATE OR DELETE ON pi4.work_stages
  FOR EACH ROW EXECUTE FUNCTION pi4.reject_snapshot_mutation();
CREATE TRIGGER immutable_work_definition BEFORE UPDATE OF work_type_id, type_name_snapshot, order_id ON pi4.works
  FOR EACH ROW EXECUTE FUNCTION pi4.reject_snapshot_mutation();

-- Quem editar etapas do catálogo deve bloquear também a linha do tipo.
-- Assim, a captura FOR SHARE da API observa uma definição coerente.
CREATE FUNCTION pi4.lock_stage_type() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  IF TG_OP <> 'INSERT' THEN
    PERFORM 1 FROM pi4.work_types WHERE id = OLD.work_type_id FOR UPDATE;
  END IF;
  IF TG_OP <> 'DELETE' THEN
    PERFORM 1 FROM pi4.work_types WHERE id = NEW.work_type_id FOR UPDATE;
    RETURN NEW;
  END IF;
  RETURN OLD;
END;
$$;
CREATE TRIGGER stage_type_lock BEFORE INSERT OR UPDATE OR DELETE ON pi4.work_type_stages
  FOR EACH ROW EXECUTE FUNCTION pi4.lock_stage_type();
