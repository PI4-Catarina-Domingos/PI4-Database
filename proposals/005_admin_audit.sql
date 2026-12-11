-- Proposta aprovada; versão executável migrations/005_admin_audit.sql aplicada em Neon development.
CREATE FUNCTION pi4.admin_audit_changed_fields_valid(
  target_entity_type text,
  target_operation text,
  target_changed_fields jsonb
) RETURNS boolean
LANGUAGE plpgsql
IMMUTABLE
STRICT
PARALLEL SAFE
SET search_path = pg_catalog
AS $$
DECLARE
  field_count integer;
  distinct_field_count integer;
BEGIN
  IF jsonb_typeof(target_changed_fields) <> 'array' THEN
    RETURN false;
  END IF;

  SELECT count(*), count(DISTINCT field)
  INTO field_count, distinct_field_count
  FROM jsonb_array_elements(target_changed_fields) AS fields(field)
  WHERE jsonb_typeof(field) = 'string';

  IF field_count <> jsonb_array_length(target_changed_fields)
     OR field_count <> distinct_field_count THEN
    RETURN false;
  END IF;

  IF NOT (CASE target_entity_type
    WHEN 'USER' THEN target_changed_fields <@
      '["email", "display_name", "role_code", "active", "clinic_id", "can_create_orders", "can_create_works"]'::jsonb
    WHEN 'COLLABORATOR' THEN target_changed_fields <@
      '["email", "display_name", "active", "can_create_orders", "can_create_works"]'::jsonb
    WHEN 'DOCTOR' THEN target_changed_fields <@
      '["name", "email", "phone", "license_number", "specialty", "active", "clinic_ids"]'::jsonb
    ELSE false
  END) THEN
    RETURN false;
  END IF;

  RETURN CASE target_operation
    WHEN 'CREATE' THEN field_count > 0
    WHEN 'UPDATE' THEN field_count > 0 AND CASE target_entity_type
      WHEN 'USER' THEN target_changed_fields <@ '["email", "display_name"]'::jsonb
      WHEN 'COLLABORATOR' THEN target_changed_fields <@ '["email", "display_name"]'::jsonb
      WHEN 'DOCTOR' THEN target_changed_fields <@
        '["name", "email", "phone", "license_number", "specialty"]'::jsonb
      ELSE false
    END
    WHEN 'ROLE_CHANGE' THEN target_entity_type = 'USER'
      AND target_changed_fields @> '["role_code"]'::jsonb
      AND target_changed_fields <@
        '["role_code", "clinic_id", "can_create_orders", "can_create_works"]'::jsonb
    WHEN 'PERMISSIONS_CHANGE' THEN target_entity_type IN ('USER', 'COLLABORATOR')
      AND field_count > 0
      AND target_changed_fields <@ '["can_create_orders", "can_create_works"]'::jsonb
    WHEN 'ACTIVATE' THEN target_entity_type IN ('USER', 'COLLABORATOR', 'DOCTOR')
      AND target_changed_fields = '["active"]'::jsonb
    WHEN 'DEACTIVATE' THEN target_entity_type IN ('USER', 'COLLABORATOR', 'DOCTOR')
      AND target_changed_fields = '["active"]'::jsonb
    WHEN 'PASSWORD_RESET' THEN target_entity_type IN ('USER', 'COLLABORATOR')
      AND target_changed_fields = '[]'::jsonb
    WHEN 'SESSIONS_REVOKE' THEN target_entity_type IN ('USER', 'COLLABORATOR')
      AND target_changed_fields = '[]'::jsonb
    WHEN 'CLINIC_ASSOCIATIONS_CHANGE' THEN
      (target_entity_type = 'DOCTOR' AND target_changed_fields = '["clinic_ids"]'::jsonb)
      OR (target_entity_type = 'USER' AND target_changed_fields = '["clinic_id"]'::jsonb)
    ELSE false
  END;
END;
$$;

CREATE TABLE pi4.admin_audit_events (
  id uuid PRIMARY KEY,
  actor_user_id uuid NOT NULL REFERENCES pi4.users(id) ON DELETE RESTRICT,
  entity_type text NOT NULL CHECK (entity_type IN ('USER', 'COLLABORATOR', 'DOCTOR')),
  entity_id uuid NOT NULL,
  operation text NOT NULL CHECK (operation IN (
    'CREATE',
    'UPDATE',
    'ROLE_CHANGE',
    'PERMISSIONS_CHANGE',
    'ACTIVATE',
    'DEACTIVATE',
    'PASSWORD_RESET',
    'SESSIONS_REVOKE',
    'CLINIC_ASSOCIATIONS_CHANGE'
  )),
  occurred_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  changed_fields jsonb NOT NULL DEFAULT '[]'::jsonb,
  outcome text NOT NULL DEFAULT 'SUCCEEDED' CHECK (outcome = 'SUCCEEDED')
);

ALTER TABLE pi4.admin_audit_events
  ADD CONSTRAINT admin_audit_events_changed_fields_check
  CHECK (pi4.admin_audit_changed_fields_valid(entity_type, operation, changed_fields));

CREATE INDEX admin_audit_events_entity_time_idx
  ON pi4.admin_audit_events (entity_type, entity_id, occurred_at DESC, id DESC);
CREATE INDEX admin_audit_events_actor_time_idx
  ON pi4.admin_audit_events (actor_user_id, occurred_at DESC, id DESC);

CREATE FUNCTION pi4.reject_admin_audit_mutation() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
  RAISE EXCEPTION 'Administrative audit events are append-only' USING ERRCODE = '23514';
END;
$$;

CREATE TRIGGER immutable_admin_audit_events
BEFORE UPDATE OR DELETE ON pi4.admin_audit_events
FOR EACH ROW EXECUTE FUNCTION pi4.reject_admin_audit_mutation();
ALTER TABLE pi4.admin_audit_events
  ENABLE ALWAYS TRIGGER immutable_admin_audit_events;

CREATE TRIGGER immutable_admin_audit_events_truncate
BEFORE TRUNCATE ON pi4.admin_audit_events
FOR EACH STATEMENT EXECUTE FUNCTION pi4.reject_admin_audit_mutation();
ALTER TABLE pi4.admin_audit_events
  ENABLE ALWAYS TRIGGER immutable_admin_audit_events_truncate;

REVOKE ALL ON TABLE pi4.admin_audit_events FROM PUBLIC;
REVOKE ALL ON FUNCTION pi4.admin_audit_changed_fields_valid(text, text, jsonb) FROM PUBLIC;
REVOKE ALL ON FUNCTION pi4.reject_admin_audit_mutation() FROM PUBLIC;

-- Ao role de runtime será concedido SELECT e INSERT apenas nas colunas de evento;
-- occurred_at e outcome ficam sempre sob controlo da base de dados.
-- changed_fields aceita apenas strings únicas, autorizadas para a entidade e operação;
-- PASSWORD_RESET e SESSIONS_REVOKE usam um array vazio. Nunca guarda valores.
-- Falhas rejeitadas/rollback não podem ser registadas atomicamente na mesma transação;
-- devem seguir para logging operacional separado, sem fingir persistência transacional.
-- O owner/superuser continua a ser uma fronteira de confiança: pode alterar ou remover
-- qualquer mecanismo no seu próprio schema. O role de runtime não recebe ownership/DDL.
