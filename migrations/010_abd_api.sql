-- Projeções usadas pela API. Sem sessões, credenciais ou valores na auditoria.
CREATE VIEW pi4.v_admin_users WITH (security_invoker = true) AS
SELECT u.id, u.email, u.display_name, u.active, u.created_at, r.role_code,
       m.clinic_id, c.name AS clinic_name,
       COALESCE(p.can_create_orders, r.role_code = 'ADMIN', false) AS can_create_orders,
       COALESCE(p.can_create_works, r.role_code = 'ADMIN', false) AS can_create_works,
       sessions.active_sessions
FROM pi4.users u
LEFT JOIN pi4.user_roles r ON r.user_id = u.id
LEFT JOIN pi4.clinic_memberships m ON m.user_id = u.id
LEFT JOIN pi4.clinics c ON c.id = m.clinic_id
LEFT JOIN pi4.collaborator_permissions p ON p.user_id = u.id
CROSS JOIN LATERAL (
  SELECT count(*) AS active_sessions
  FROM pi4.auth_sessions s
  WHERE s.user_id = u.id AND s.revoked_at IS NULL
    AND s.expires_at > statement_timestamp()
) sessions;

CREATE VIEW pi4.v_orders_summary WITH (security_invoker = true) AS
SELECT o.id, o.clinic_id, c.name AS clinic_name, o.created_at, o.status, o.doctor_name, o.patient_name, counts.work_count
FROM pi4.orders o
LEFT JOIN pi4.clinics c ON c.id = o.clinic_id
CROSS JOIN LATERAL (
  SELECT count(*) AS work_count FROM pi4.works w WHERE w.order_id = o.id
) counts;

CREATE VIEW pi4.v_works_summary WITH (security_invoker = true) AS
SELECT w.id, w.order_id, w.position, w.work_type_id, w.type_name_snapshot, counts.stage_count
FROM pi4.works w
CROSS JOIN LATERAL (
  SELECT count(*) AS stage_count FROM pi4.work_stages s WHERE s.work_id = w.id
) counts;

CREATE VIEW pi4.v_dashboard_statistics WITH (security_invoker = true) AS
SELECT (SELECT count(*) FROM pi4.orders) AS order_count,
       (SELECT count(*) FROM pi4.orders WHERE status = 'Por aceitar') AS pending_count,
       (SELECT count(*) FROM pi4.works) AS work_count,
       (SELECT count(*) FROM pi4.work_stages) AS stage_count,
       (SELECT count(*) FROM pi4.users u
        JOIN pi4.user_roles r ON r.user_id = u.id
        WHERE u.active AND r.role_code = 'COLLABORATOR') AS active_collaborator_count;

REVOKE ALL ON pi4.v_admin_users, pi4.v_orders_summary, pi4.v_works_summary,
  pi4.v_dashboard_statistics FROM PUBLIC;

CREATE PROCEDURE pi4.revoke_user_sessions_audited(
  IN p_actor_id uuid,
  IN p_user_id uuid,
  OUT sessions_revoked bigint
)
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = pg_catalog, pi4, pg_temp
AS $$
DECLARE
  revoked_at_time timestamptz;
BEGIN
  -- O serviço chamador autentica a sessão web e fornece a identidade validada.
  IF NOT EXISTS (
    SELECT 1 FROM pi4.users u
    JOIN pi4.user_roles r ON r.user_id = u.id
    WHERE u.id = p_actor_id AND u.active AND r.role_code = 'ADMIN'
  ) THEN
    RAISE EXCEPTION 'Active administrator required' USING ERRCODE = '42501';
  END IF;

  -- Mesmo bloqueio sobre o utilizador que a revogação explícita do Django.
  PERFORM 1 FROM pi4.users WHERE id = p_user_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'User not found' USING ERRCODE = 'P0002';
  END IF;

  revoked_at_time := clock_timestamp();
  UPDATE pi4.auth_sessions
  SET revoked_at = revoked_at_time
  WHERE user_id = p_user_id AND revoked_at IS NULL;
  GET DIAGNOSTICS sessions_revoked = ROW_COUNT;

  INSERT INTO pi4.admin_audit_events (id, actor_user_id, entity_type, entity_id, operation, changed_fields)
  VALUES (gen_random_uuid(), p_actor_id, 'USER', p_user_id, 'SESSIONS_REVOKE', '[]'::jsonb);
END;
$$;

REVOKE ALL ON PROCEDURE pi4.revoke_user_sessions_audited(uuid, uuid) FROM PUBLIC;
