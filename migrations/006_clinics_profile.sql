-- Incremento de Clientes/Clínicas: adiciona campos de identificação, contacto e estado.
-- Nunca editar migrações anteriores (001/002).
ALTER TABLE pi4.clinics
  ADD COLUMN nif text CHECK (nif IS NULL OR nif ~ '^[0-9]{9}$'),
  ADD COLUMN email text CHECK (email IS NULL OR (email = lower(btrim(email)) AND length(email) BETWEEN 3 AND 254)),
  ADD COLUMN phone text CHECK (phone IS NULL OR length(btrim(phone)) BETWEEN 1 AND 30),
  ADD COLUMN address text CHECK (address IS NULL OR length(btrim(address)) BETWEEN 1 AND 300),
  ADD COLUMN active boolean NOT NULL DEFAULT true,
  ADD COLUMN created_at timestamptz NOT NULL DEFAULT now();

CREATE UNIQUE INDEX clinics_nif_unique_idx
  ON pi4.clinics (nif)
  WHERE nif IS NOT NULL;