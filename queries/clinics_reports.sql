-- ============================================================================
-- RELATÓRIOS DE CLIENTES E CLÍNICAS (schema: pi4)
-- Parâmetros esperados pela API:
--   $1 -> data_inicio (timestamptz, opcional / NULL)
--   $2 -> data_fim    (timestamptz, opcional / NULL)
--   $3 -> clinic_id   (uuid, obrigatório se perfil = 'CLINIC'; NULL se 'ADMIN')
-- ============================================================================

-- 1. Relatório geral por clínica (com filtro opcional de datas e âmbito por perfil)
SELECT
  c.id AS clinic_id,
  c.name AS clinic_name,
  c.nif,
  c.email,
  c.phone,
  c.address,
  c.active,
  c.created_at,
  COUNT(DISTINCT o.id) AS total_orders,
  COUNT(DISTINCT w.id) AS total_works,
  COUNT(DISTINCT o.doctor_name) AS distinct_doctors,
  COUNT(DISTINCT o.patient_name) AS distinct_patients,
  COUNT(DISTINCT cm.user_id) AS associated_users,
  MIN(o.created_at) AS first_order_at,
  MAX(o.created_at) AS last_order_at
FROM pi4.clinics c
LEFT JOIN pi4.orders o
  ON o.clinic_id = c.id
 AND ($1::timestamptz IS NULL OR o.created_at >= $1::timestamptz)
 AND ($2::timestamptz IS NULL OR o.created_at < $2::timestamptz)
LEFT JOIN pi4.works w
  ON w.order_id = o.id
LEFT JOIN pi4.clinic_memberships cm
  ON cm.clinic_id = c.id
WHERE ($3::uuid IS NULL OR c.id = $3::uuid)
GROUP BY c.id, c.name, c.nif, c.email, c.phone, c.address, c.active, c.created_at
ORDER BY total_orders DESC, c.name ASC;

-- 2. Distribuição de tipos de trabalho por clínica
SELECT
  c.id AS clinic_id,
  c.name AS clinic_name,
  w.type_name_snapshot AS work_type,
  COUNT(DISTINCT w.id) AS total_works
FROM pi4.clinics c
JOIN pi4.orders o
  ON o.clinic_id = c.id
JOIN pi4.works w
  ON w.order_id = o.id
WHERE ($1::timestamptz IS NULL OR o.created_at >= $1::timestamptz)
  AND ($2::timestamptz IS NULL OR o.created_at < $2::timestamptz)
  AND ($3::uuid IS NULL OR c.id = $3::uuid)
GROUP BY c.id, c.name, w.type_name_snapshot
ORDER BY c.name ASC, total_works DESC;

-- 3. Evolução mensal de encomendas por clínica
SELECT
  c.id AS clinic_id,
  c.name AS clinic_name,
  date_trunc('month', o.created_at) AS month,
  COUNT(DISTINCT o.id) AS total_orders,
  COUNT(DISTINCT w.id) AS total_works
FROM pi4.clinics c
JOIN pi4.orders o
  ON o.clinic_id = c.id
LEFT JOIN pi4.works w
  ON w.order_id = o.id
WHERE ($1::timestamptz IS NULL OR o.created_at >= $1::timestamptz)
  AND ($2::timestamptz IS NULL OR o.created_at < $2::timestamptz)
  AND ($3::uuid IS NULL OR c.id = $3::uuid)
GROUP BY c.id, c.name, date_trunc('month', o.created_at)
ORDER BY month DESC, total_orders DESC;