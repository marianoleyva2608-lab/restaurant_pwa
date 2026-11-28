import 'dart:convert';
import 'dart:js_interop';

@JS('metaPixelTrack')
external void _jsTrack(JSString event, JSString? paramsJson);

/// Manda un evento al pixel de Meta. Solo llamarlo desde pantallas del
/// cliente (pedidos en línea), nunca desde caja/mesero/cocina.
void metaPixelTrack(String event, [Map<String, Object?>? params]) {
  try {
    _jsTrack(event.toJS, params == null ? null : jsonEncode(params).toJS);
  } catch (_) {}
}
