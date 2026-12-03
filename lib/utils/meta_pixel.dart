/// Meta Pixel (Facebook Ads). En web llama window.metaPixelTrack() de
/// web/index.html; en Android/iOS no hace nada. Además guarda una copia del
/// evento en Supabase (pixel_events) para el panel de estadísticas de Admin.
import 'meta_pixel_stub.dart' if (dart.library.html) 'meta_pixel_web.dart'
    as platform;
import '../services/pixel_log.dart';

void metaPixelTrack(String event, [Map<String, Object?>? params]) {
  platform.metaPixelTrack(event, params);
  logPixelEvent(event, params);
}
