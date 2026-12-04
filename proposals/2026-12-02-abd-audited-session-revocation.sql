-- Proposta ABD. Pressupõe 002_auth_sessions e 005_admin_audit aprovadas.
-- Instalar em transação. Não concede EXECUTE a nenhum role da aplicação.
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
