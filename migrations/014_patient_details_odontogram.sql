-- Dados clínicos/demográficos dos pacientes e estrutura de Odontograma (FDI).
-- Mantém compatibilidade retroativa com 011_patients.sql (campos novos opcionais).

ALTER TABLE pi4.patients
  ADD COLUMN gender text
    CHECK (gender IS NULL OR gender IN ('Feminino', 'Masculino', 'Outro')),
  ADD COLUMN age integer
    CHECK (age IS NULL OR age BETWEEN 0 AND 130),
  ADD COLUMN birth_date date
    CHECK (birth_date IS NULL OR birth_date <= CURRENT_DATE),
  ADD COLUMN phone text
    CHECK (phone IS NULL OR length(btrim(phone)) BETWEEN 1 AND 30),
  ADD COLUMN email text
    CHECK (email IS NULL OR (email = lower(btrim(email)) AND length(email) BETWEEN 3 AND 254)),
  ADD COLUMN nif text
    CHECK (nif IS NULL OR nif ~ '^[0-9]{9}$'),
  ADD COLUMN notes text
    CHECK (notes IS NULL OR length(btrim(notes)) BETWEEN 1 AND 4000),
  ADD COLUMN updated_at timestamptz NOT NULL DEFAULT clock_timestamp();

CREATE UNIQUE INDEX patients_clinic_nif_unique_idx
  ON pi4.patients (clinic_id, nif)
  WHERE nif IS NOT NULL;

CREATE TRIGGER patients_touch
  BEFORE UPDATE ON pi4.patients
  FOR EACH ROW EXECUTE FUNCTION pi4.touch_updated_at();

-- Catálogo anatómico FDI (32 dentes permanentes + 20 dentes decíduos).
CREATE TABLE pi4.tooth_definitions (
  fdi_code smallint PRIMARY KEY,
  dentition text NOT NULL CHECK (dentition IN ('PERMANENT', 'PRIMARY')),
  arch text NOT NULL CHECK (arch IN ('UPPER', 'LOWER')),
  quadrant smallint NOT NULL CHECK (quadrant BETWEEN 1 AND 8),
  position smallint NOT NULL CHECK (position BETWEEN 1 AND 8),
  UNIQUE (quadrant, position),
  CHECK (
    (dentition = 'PERMANENT' AND quadrant BETWEEN 1 AND 4 AND position BETWEEN 1 AND 8)
    OR
    (dentition = 'PRIMARY' AND quadrant BETWEEN 5 AND 8 AND position BETWEEN 1 AND 5)
  ),
  CHECK (fdi_code = quadrant * 10 + position),
  CHECK (
    (arch = 'UPPER' AND quadrant IN (1, 2, 5, 6))
    OR
    (arch = 'LOWER' AND quadrant IN (3, 4, 7, 8))
  )
);

INSERT INTO pi4.tooth_definitions (fdi_code, dentition, arch, quadrant, position)
SELECT
  (q * 10 + p)::smallint,
  'PERMANENT',
  CASE WHEN q IN (1, 2) THEN 'UPPER' ELSE 'LOWER' END,
  q::smallint,
  p::smallint
FROM generate_series(1, 4) AS q
CROSS JOIN generate_series(1, 8) AS p
UNION ALL
SELECT
  (q * 10 + p)::smallint,
  'PRIMARY',
  CASE WHEN q IN (5, 6) THEN 'UPPER' ELSE 'LOWER' END,
  q::smallint,
  p::smallint
FROM generate_series(5, 8) AS q
CROSS JOIN generate_series(1, 5) AS p;

-- Odontograma associado diretamente à ficha do paciente.
CREATE TABLE pi4.patient_odontogram (
  patient_id uuid NOT NULL REFERENCES pi4.patients(id) ON DELETE RESTRICT,
  fdi_code smallint NOT NULL REFERENCES pi4.tooth_definitions(fdi_code) ON DELETE RESTRICT,
  status text NOT NULL DEFAULT 'INTERVENED'
    CHECK (status IN ('INTERVENED', 'PLANNED', 'MISSING', 'COMPLETED')),
  notes text CHECK (notes IS NULL OR length(btrim(notes)) BETWEEN 1 AND 500),
  updated_by_user_id uuid REFERENCES pi4.users(id) ON DELETE RESTRICT,
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  updated_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  PRIMARY KEY (patient_id, fdi_code)
);

CREATE INDEX patient_odontogram_fdi_idx
  ON pi4.patient_odontogram (fdi_code, patient_id);

CREATE TRIGGER patient_odontogram_touch
  BEFORE UPDATE ON pi4.patient_odontogram
  FOR EACH ROW EXECUTE FUNCTION pi4.touch_updated_at();

-- Dentes intervencionados associados a um trabalho específico.
CREATE TABLE pi4.work_teeth (
  work_id uuid NOT NULL REFERENCES pi4.works(id) ON DELETE RESTRICT,
  fdi_code smallint NOT NULL REFERENCES pi4.tooth_definitions(fdi_code) ON DELETE RESTRICT,
  notes text CHECK (notes IS NULL OR length(btrim(notes)) BETWEEN 1 AND 500),
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  PRIMARY KEY (work_id, fdi_code)
);

CREATE INDEX work_teeth_fdi_idx
  ON pi4.work_teeth (fdi_code, work_id);

REVOKE ALL ON TABLE pi4.tooth_definitions, pi4.patient_odontogram, pi4.work_teeth FROM PUBLIC;

-- Alarga a auditoria administrativa para os novos campos de paciente e odontograma.
CREATE OR REPLACE FUNCTION pi4.operational_fields_valid(entity text, op text, fields jsonb) RETURNS boolean
LANGUAGE sql IMMUTABLE STRICT PARALLEL SAFE SET search_path = pg_catalog AS $$
  SELECT CASE
    WHEN jsonb_typeof(fields) <> 'array' THEN false
    WHEN jsonb_array_length(fields) <> (
      SELECT count(DISTINCT value) FROM jsonb_array_elements(fields) WHERE jsonb_typeof(value) = 'string'
    ) THEN false
    WHEN entity = 'PATIENT' THEN
      (op = 'CREATE'
        AND fields @> '["clinic_id","name"]'::jsonb
        AND fields <@ '["clinic_id","name","gender","age","birth_date","phone","email","nif","notes"]'::jsonb)
      OR
      (op = 'UPDATE'
        AND jsonb_array_length(fields) > 0
        AND fields <@ '["active","name","gender","age","birth_date","phone","email","nif","notes"]'::jsonb)
    WHEN entity = 'PATIENT_ODONTOGRAM' THEN
      op IN ('CREATE', 'UPDATE', 'DELETE')
        AND jsonb_array_length(fields) > 0
        AND fields <@ '["patient_id","fdi_code","status","notes","teeth"]'::jsonb
    WHEN entity = 'WORK_TOOTH' THEN
      op IN ('CREATE', 'UPDATE', 'DELETE')
        AND jsonb_array_length(fields) > 0
        AND fields <@ '["work_id","fdi_code","notes","teeth"]'::jsonb
    WHEN entity = 'ELIGIBILITY' THEN op = 'UPDATE' AND fields = '["active"]'::jsonb
    ELSE pi4.core_fields_valid(entity, op, fields)
  END
$$;
REVOKE ALL ON FUNCTION pi4.operational_fields_valid(text, text, jsonb) FROM PUBLIC;

ALTER TABLE pi4.admin_audit_events
  DROP CONSTRAINT admin_audit_events_entity_type_check,
  ADD CONSTRAINT admin_audit_events_entity_type_check CHECK (
    entity_type IN (
      'USER', 'DOCTOR', 'COLLABORATOR', 'CLINIC', 'ORDER', 'WORK',
      'WORK_TYPE', 'PATIENT', 'ELIGIBILITY', 'PATIENT_ODONTOGRAM', 'WORK_TOOTH'
    )
  );

-- Concede privilégios mínimos necessários às roles de runtime existentes.
DO $$
DECLARE
  role_name text;
BEGIN
  FOREACH role_name IN ARRAY ARRAY['pi4_runtime_development', 'pi4_runtime'] LOOP
    IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = role_name) THEN
      EXECUTE format(
        'GRANT SELECT, INSERT(id, clinic_id, name, gender, age, birth_date, phone, email, nif, notes), ' ||
        'UPDATE(name, active, revision, gender, age, birth_date, phone, email, nif, notes) ' ||
        'ON pi4.patients TO %I',
        role_name
      );
      EXECUTE format('GRANT SELECT ON pi4.tooth_definitions TO %I', role_name);
      EXECUTE format(
        'GRANT SELECT, INSERT(patient_id, fdi_code, status, notes, updated_by_user_id), ' ||
        'UPDATE(status, notes, updated_by_user_id), DELETE ON pi4.patient_odontogram TO %I',
        role_name
      );
      EXECUTE format(
        'GRANT SELECT, INSERT(work_id, fdi_code, notes), UPDATE(notes), DELETE ON pi4.work_teeth TO %I',
        role_name
      );
      EXECUTE format(
        'GRANT EXECUTE ON FUNCTION pi4.operational_fields_valid(text, text, jsonb) TO %I',
        role_name
      );
    END IF;
  END LOOP;
END
$$;
