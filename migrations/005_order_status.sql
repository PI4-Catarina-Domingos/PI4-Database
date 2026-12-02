ALTER TABLE pi4.orders
  ADD COLUMN status text NOT NULL DEFAULT 'Novo',
  ADD CONSTRAINT order_status_valid
    CHECK (status IN ('Novo', 'Por aceitar', 'Aceite', 'Em processamento', 'Concluído'));

CREATE FUNCTION pi4.enforce_order_status_transition() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  IF NEW.status = OLD.status OR
     (OLD.status = 'Novo' AND NEW.status = 'Por aceitar') OR
     (OLD.status = 'Por aceitar' AND NEW.status = 'Aceite') OR
     (OLD.status = 'Aceite' AND NEW.status = 'Em processamento') OR
     (OLD.status = 'Em processamento' AND NEW.status = 'Concluído') THEN
    RETURN NEW;
  END IF;
  RAISE EXCEPTION 'Invalid order status transition' USING ERRCODE = '23514';
END;
$$;

CREATE TRIGGER order_status_transition
  BEFORE UPDATE OF status ON pi4.orders
  FOR EACH ROW EXECUTE FUNCTION pi4.enforce_order_status_transition();
