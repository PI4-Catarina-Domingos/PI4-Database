-- O nome histórico permanece na encomenda. Nunca associar homónimos por inferência.
CREATE TABLE pi4.patients (
  id uuid PRIMARY KEY,
  clinic_id uuid NOT NULL REFERENCES pi4.clinics(id) ON DELETE RESTRICT,
  name text NOT NULL CHECK (name ~ '[^[:space:]]' AND length(name) <= 200),
  active boolean NOT NULL DEFAULT true,
  revision bigint NOT NULL DEFAULT 1 CHECK (revision > 0),
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  UNIQUE (clinic_id, id)
);
CREATE INDEX patients_lookup ON pi4.patients (clinic_id, lower(name), id);
ALTER TABLE pi4.orders
  ADD COLUMN patient_id uuid,
  ADD CONSTRAINT orders_patient_clinic CHECK (patient_id IS NULL OR clinic_id IS NOT NULL),
  ADD CONSTRAINT orders_patient_ref FOREIGN KEY (clinic_id, patient_id)
    REFERENCES pi4.patients(clinic_id, id) ON DELETE RESTRICT;
CREATE INDEX orders_patient_ref_idx ON pi4.orders(patient_id) WHERE patient_id IS NOT NULL;

CREATE FUNCTION pi4.capture_patient_name() RETURNS trigger
LANGUAGE plpgsql SET search_path = pg_catalog AS $$
BEGIN
  IF NEW.patient_id IS NOT NULL THEN
    SELECT name INTO NEW.patient_name FROM pi4.patients
      WHERE id=NEW.patient_id AND clinic_id=NEW.clinic_id AND active FOR SHARE;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Invalid patient reference' USING ERRCODE='23514';
    END IF;
  END IF;
  RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION pi4.capture_patient_name() FROM PUBLIC;
CREATE TRIGGER capture_patient BEFORE INSERT ON pi4.orders
  FOR EACH ROW EXECUTE FUNCTION pi4.capture_patient_name();
CREATE TRIGGER immutable_patient BEFORE UPDATE OF patient_id,patient_name ON pi4.orders
  FOR EACH ROW EXECUTE FUNCTION pi4.reject_snapshot_mutation();

-- O registo administrativo guarda apenas nomes de campos.
CREATE FUNCTION pi4.operational_fields_valid(entity text, op text, fields jsonb) RETURNS boolean
LANGUAGE sql IMMUTABLE STRICT PARALLEL SAFE SET search_path = pg_catalog AS $$
  SELECT CASE
    WHEN entity='PATIENT' THEN
      (op='CREATE' AND fields='["clinic_id","name"]'::jsonb) OR
      (op='UPDATE' AND fields IN ('["active"]'::jsonb,'["name"]'::jsonb,'["active","name"]'::jsonb))
    WHEN entity='ELIGIBILITY' THEN op='UPDATE' AND fields='["active"]'::jsonb
    ELSE pi4.core_fields_valid(entity,op,fields)
  END
$$;
REVOKE ALL ON FUNCTION pi4.operational_fields_valid(text,text,jsonb) FROM PUBLIC;
ALTER TABLE pi4.admin_audit_events
  DROP CONSTRAINT admin_audit_events_entity_type_check,
  DROP CONSTRAINT admin_audit_events_changed_fields_check,
  ADD CONSTRAINT admin_audit_events_entity_type_check CHECK (
    entity_type IN ('USER','DOCTOR','COLLABORATOR','CLINIC','ORDER','WORK','WORK_TYPE','PATIENT','ELIGIBILITY')
  ),
  ADD CONSTRAINT admin_audit_events_changed_fields_check CHECK (
    pi4.operational_fields_valid(entity_type, operation, changed_fields)
  );
