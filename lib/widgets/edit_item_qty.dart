import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Cambia la cantidad de un platillo que YA está en la cuenta (guardado en
/// `order_items`). Lo usan la tablet del mesero y la caja.
///
/// Abre un diálogo con − / + para ajustar de una sola vez (así salen, por
/// ejemplo, 3 gorditas extra en UN ticket de cocina y no en tres).
///
/// Devuelve true si se guardó un cambio.
Future<bool> showEditItemQtyDialog(
  BuildContext context, {
  required String itemId,
  required String orderId,
  required String name,
  required int currentQty,
  required int initialQty,
}) async {
  var qty = initialQty < 1 ? 1 : initialQty;
  var sendToKitchen = true;

  final accepted = await showDialog<bool>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setS) => AlertDialog(
        backgroundColor: const Color(0xFFFAF1DE),
        title: const Text('Cambiar cantidad',
            style: TextStyle(color: Color(0xFF3D2E1A))),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(name,
                textAlign: TextAlign.center,
                style: const TextStyle(
                    color: Color(0xFF3D2E1A), fontWeight: FontWeight.bold)),
            const SizedBox(height: 12),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                IconButton(
                  iconSize: 36,
                  icon: const Icon(Icons.remove_circle_outline),
                  color: Colors.redAccent,
                  onPressed: qty > 1 ? () => setS(() => qty--) : null,
                ),
                SizedBox(
                  width: 64,
                  child: Text('$qty',
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                          color: Color(0xFFFF6D00),
                          fontSize: 28,
                          fontWeight: FontWeight.bold)),
                ),
                IconButton(
                  iconSize: 36,
                  icon: const Icon(Icons.add_circle_outline),
                  color: const Color(0xFFFF6D00),
                  onPressed: () => setS(() => qty++),
                ),
              ],
            ),
            if (qty > currentQty)
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                value: sendToKitchen,
                onChanged: (v) => setS(() => sendToKitchen = v ?? true),
                title: Text('Mandar ${qty - currentQty} más a cocina',
                    style: const TextStyle(
                        color: Color(0xFF3D2E1A), fontSize: 14)),
              ),
            if (qty < currentQty)
              const Padding(
                padding: EdgeInsets.only(top: 8),
                child: Text('Avisa a cocina: al bajar no se imprime ticket.',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: Color(0xFF7A6E5A), fontSize: 13)),
              ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancelar',
                style: TextStyle(color: Color(0xFFA08F70))),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFFFF6D00),
              foregroundColor: Colors.white,
            ),
            onPressed:
                qty == currentQty ? null : () => Navigator.pop(ctx, true),
            child: const Text('Guardar'),
          ),
        ],
      ),
    ),
  );
  if (accepted != true) return false;

  try {
    await _changeItemQty(
      itemId: itemId,
      orderId: orderId,
      expectedQty: currentQty,
      newQty: qty,
      sendToKitchen: sendToKitchen,
    );
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('$name: ahora son $qty')),
      );
    }
    return true;
  } catch (e) {
    debugPrint('Error al cambiar cantidad: $e');
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('No se pudo cambiar la cantidad: $e')),
      );
    }
    return false;
  }
}

Future<void> _changeItemQty({
  required String itemId,
  required String orderId,
  required int expectedQty,
  required int newQty,
  required bool sendToKitchen,
}) async {
  final supabase = Supabase.instance.client;
  const changed = 'la cuenta cambió, intenta de nuevo';

  final row = await supabase
      .from('order_items')
      .select()
      .eq('id', itemId)
      .maybeSingle();
  final order = await supabase
      .from('orders')
      .select('total_amount, sent_to_kitchen_at')
      .eq('id', orderId)
      .single();
  if (row == null || (row['quantity'] as num).toInt() != expectedQty) {
    throw changed;
  }

  final delta = newQty - expectedQty;
  // Si la orden aún no se manda a cocina, basta con subir la cantidad: las
  // piezas extra saldrán en su primer ticket.
  final notify =
      delta > 0 && sendToKitchen && order['sent_to_kitchen_at'] != null;
  final alreadyInKitchen =
      row['printed_at'] != null || row['status'] != 'pending';

  if (notify && alreadyInKitchen) {
    // Ya impreso: renglón nuevo solo con las piezas extra, para que cocina
    // reciba únicamente lo que falta y no todo otra vez.
    final extra = Map<String, dynamic>.from(row)
      ..remove('id')
      ..remove('created_at');
    extra['quantity'] = delta;
    extra['status'] = 'pending';
    extra['printed_at'] = null;
    await supabase.from('order_items').insert(extra);
  } else {
    // El filtro por cantidad evita pisar un cambio hecho en otra tablet.
    final updated = await supabase
        .from('order_items')
        .update({'quantity': newQty})
        .eq('id', itemId)
        .eq('quantity', expectedQty)
        .select('id');
    if (updated.isEmpty) throw changed;
  }

  final total = (order['total_amount'] as num).toDouble() +
      (row['price_at_time'] as num).toDouble() * delta;
  await supabase.from('orders').update({
    'total_amount': total < 0 ? 0 : total,
    // Igual que al agregar platillos: despierta al print-worker.
    if (notify) ...{
      'status': 'pending',
      'sent_to_kitchen_at': DateTime.now().toUtc().toIso8601String(),
      'printed_at': null,
    },
  }).eq('id', orderId);
}
