-- Permite encomendas sem trabalhos na criação.
-- Os trabalhos continuam a exigir snapshots de etapas completas.
DROP TRIGGER IF EXISTS preserve_order_works ON pi4.works;
DROP TRIGGER IF EXISTS order_requires_works ON pi4.orders;
DROP FUNCTION IF EXISTS pi4.ensure_order_has_works();
