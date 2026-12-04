-- Proposta ABD. Pressupõe apenas 001_order_capture e 002_auth_sessions.
-- Executar num único bloco transacional. Sem GRANT ao runtime da release.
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

CREATE VIEW pi4.v_collaborators WITH (security_invoker = true) AS
SELECT id, email, display_name, active, created_at, can_create_orders,
       can_create_works, active_sessions
FROM pi4.v_admin_users
WHERE role_code = 'COLLABORATOR';

CREATE VIEW pi4.v_orders_summary WITH (security_invoker = true) AS
SELECT o.id, o.clinic_id, c.name AS clinic_name, o.created_at, counts.work_count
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

CREATE VIEW pi4.v_work_stages WITH (security_invoker = true) AS
SELECT s.id, s.work_id, w.order_id, s.position, s.name_snapshot
FROM pi4.work_stages s
JOIN pi4.works w ON w.id = s.work_id;

CREATE VIEW pi4.v_dashboard_statistics WITH (security_invoker = true) AS
SELECT (SELECT count(*) FROM pi4.orders) AS order_count,
       (SELECT count(*) FROM pi4.works) AS work_count,
       (SELECT count(*) FROM pi4.work_stages) AS stage_count,
       (SELECT count(*) FROM pi4.users u
        JOIN pi4.user_roles r ON r.user_id = u.id
        WHERE u.active AND r.role_code = 'COLLABORATOR') AS active_collaborator_count;

REVOKE ALL ON pi4.v_admin_users, pi4.v_collaborators, pi4.v_orders_summary,
  pi4.v_works_summary, pi4.v_work_stages, pi4.v_dashboard_statistics FROM PUBLIC;
