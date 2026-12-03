import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../globals.dart';

/// Una visita = una carga de la página del cliente.
final String _sessionId = () {
  final r = Random();
  return '${DateTime.now().millisecondsSinceEpoch.toRadixString(36)}'
      '${r.nextInt(1 << 30).toRadixString(36)}';
}();

/// Guarda el evento del pixel en la tabla `pixel_events`. Solo en web (la
/// página de pedidos); nunca bloquea ni truena la pantalla si falla.
void logPixelEvent(String event, [Map<String, Object?>? params]) {
  if (!kIsWeb) return;
  final p = params ?? const {};
  final value = p['value'];
  final orderId = p['order_id'];
  final row = <String, dynamic>{
    'event': event,
    'session_id': _sessionId,
    // En PageView la sucursal todavía no se elige (se detecta después).
    'branch_name': event == 'PageView' ? null : Globals.currentBranch,
    if (value is num) 'value': value,
    if (p['content_name'] != null) 'content_name': p['content_name'].toString(),
    if (orderId != null) 'order_id': orderId.toString(),
    if (p.isNotEmpty) 'params': p,
  };
  Future(() async {
    try {
      await Supabase.instance.client.from('pixel_events').insert(row);
    } catch (e) {
      debugPrint('pixel_events: $e');
    }
  });
}
