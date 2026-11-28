/// Meta Pixel (Facebook Ads). En web llama window.metaPixelTrack() de
/// web/index.html; en Android/iOS no hace nada.
export 'meta_pixel_stub.dart' if (dart.library.html) 'meta_pixel_web.dart';
