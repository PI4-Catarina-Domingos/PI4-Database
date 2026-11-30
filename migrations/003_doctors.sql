
CREATE TABLE pi4.doctors (
    id uuid PRIMARY KEY,
    name text NOT NULL
        CHECK (length(btrim(name)) BETWEEN 1 AND 200),
    email text NOT NULL
        CHECK (length(btrim(email)) BETWEEN 3 AND 254),
    phone text NOT NULL
        CHECK (length(btrim(phone)) BETWEEN 1 AND 30),
    license_number text NOT NULL
        CHECK (length(btrim(license_number)) BETWEEN 1 AND 50),
    specialty text NOT NULL
        CHECK (length(btrim(specialty)) BETWEEN 1 AND 100),
    created_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE pi4.doctor_clinics (
    id uuid PRIMARY KEY,
    doctor_id uuid NOT NULL
        REFERENCES pi4.doctors(id) ON DELETE RESTRICT,
    clinic_id uuid NOT NULL
        REFERENCES pi4.clinics(id) ON DELETE RESTRICT,
    created_at timestamptz NOT NULL DEFAULT now(),

    CONSTRAINT doctor_clinics_doctor_clinic_key
        UNIQUE (doctor_id, clinic_id)
);

CREATE INDEX doctor_clinics_clinic_id_idx
    ON pi4.doctor_clinics(clinic_id);
