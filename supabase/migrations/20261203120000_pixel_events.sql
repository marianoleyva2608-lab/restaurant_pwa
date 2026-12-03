-- Copia propia de los eventos del pixel de Meta (pedidos en línea) para el
-- panel "Estadísticas en línea" de Admin. Cada evento que se manda a Facebook
-- también se guarda aquí.
CREATE TABLE IF NOT EXISTS public.pixel_events (
  id           bigserial PRIMARY KEY,
  event        text NOT NULL,          -- PageView, ViewContent, AddToCart, InitiateCheckout, Purchase
  session_id   text,                   -- una visita (se genera al abrir la página)
  branch_name  text,
  value        numeric,
  content_name text,
  order_id     uuid,
  params       jsonb,
  created_at   timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS pixel_events_created_at_idx ON public.pixel_events (created_at);

-- Igual que cupones: sin RLS para que la página del cliente pueda insertar.
ALTER TABLE public.pixel_events DISABLE ROW LEVEL SECURITY;
GRANT SELECT, INSERT ON public.pixel_events TO anon, authenticated;
GRANT USAGE, SELECT ON SEQUENCE public.pixel_events_id_seq TO anon, authenticated;
