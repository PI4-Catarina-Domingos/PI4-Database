-- Sprint 1: identidade e sessões locais. Uma role e, no máximo, uma clínica por conta.
-- A política de múltiplos perfis/clínicas continua aberta; evoluir por nova migração.
CREATE TABLE pi4.users (
  id uuid PRIMARY KEY,
  email text NOT NULL UNIQUE CHECK (email = lower(btrim(email)) AND length(email) BETWEEN 3 AND 254),
  display_name text NOT NULL CHECK (length(btrim(display_name)) BETWEEN 1 AND 200),
  password_hash text NOT NULL CHECK (length(password_hash) BETWEEN 40 AND 512),
  active boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE pi4.user_roles (
  user_id uuid PRIMARY KEY REFERENCES pi4.users(id) ON DELETE RESTRICT,
  role_code text NOT NULL CHECK (role_code IN ('ADMIN', 'COLLABORATOR', 'CLINIC'))
);

CREATE TABLE pi4.clinic_memberships (
  user_id uuid PRIMARY KEY REFERENCES pi4.users(id) ON DELETE RESTRICT,
  clinic_id uuid NOT NULL REFERENCES pi4.clinics(id) ON DELETE RESTRICT
);
CREATE INDEX clinic_memberships_clinic_id_idx ON pi4.clinic_memberships(clinic_id);

CREATE TABLE pi4.collaborator_permissions (
  user_id uuid PRIMARY KEY REFERENCES pi4.users(id) ON DELETE RESTRICT,
  can_create_orders boolean NOT NULL DEFAULT false,
  can_create_works boolean NOT NULL DEFAULT false
);

CREATE TABLE pi4.auth_sessions (
  id uuid PRIMARY KEY,
  user_id uuid NOT NULL REFERENCES pi4.users(id) ON DELETE RESTRICT,
  token_hash text NOT NULL UNIQUE CHECK (token_hash ~ '^[0-9a-f]{64}$'),
  created_at timestamptz NOT NULL DEFAULT now(),
  expires_at timestamptz NOT NULL,
  revoked_at timestamptz,
  CHECK (expires_at > created_at),
  CHECK (revoked_at IS NULL OR revoked_at >= created_at)
);
CREATE INDEX auth_sessions_user_active_idx ON pi4.auth_sessions(user_id, expires_at) WHERE revoked_at IS NULL;
