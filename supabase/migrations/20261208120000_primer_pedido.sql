-- Descuento automático de primer pedido en el panel de pedidos del cliente.
-- Se aplica solo si el teléfono no tiene pedidos anteriores; una vez por
-- teléfono (promo_redemptions). El % y activo/inactivo se cambian desde
-- "Cupones de Descuento".
INSERT INTO public.promo_codes (code, percent, description)
VALUES ('PRIMERPEDIDO', 20, 'Automático: 20% en el primer pedido del cliente (por teléfono)')
ON CONFLICT (code) DO NOTHING;
