-- Proposta aprovada; versão executável migrations/004_doctors_status.sql aplicada em Neon development.
DO $$
BEGIN
  IF EXISTS (
    SELECT 1
    FROM pi4.doctors
    GROUP BY lower(btrim(license_number))
    HAVING count(*) > 1
  ) THEN
    RAISE EXCEPTION 'Não é possível garantir unicidade: existem licenças médicas duplicadas';
  END IF;
END
$$;

ALTER TABLE pi4.doctors
  ADD COLUMN active boolean NOT NULL DEFAULT true;

ALTER TABLE pi4.doctor_clinics
  ADD COLUMN active boolean NOT NULL DEFAULT true;

CREATE UNIQUE INDEX doctors_license_number_normalized_key
  ON pi4.doctors (lower(btrim(license_number)));

CREATE INDEX doctors_active_name_id_idx
  ON pi4.doctors (active, name, id);
