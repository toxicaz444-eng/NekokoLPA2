import 'dart:io' as io;
import 'dart:math' as math;
import 'dart:typed_data';
import 'package:image/image.dart' as img;
import 'package:zxing_lib/zxing.dart' hide Reader;
import 'package:zxing_lib/common.dart';
import 'package:logging/logging.dart';

final _log = Logger('ZxingDecoder');

const _hints = DecodeHint(
  tryHarder: true,
  alsoInverted: true,
  possibleFormats: [BarcodeFormat.qrCode],
);

/// Decodes a QR code from an image file on desktop.
///
/// Screenshots of QR codes are often cropped right at the code (no white
/// margin), very large, transparent PNGs or white-on-dark. Each of those can
/// make a single decode attempt fail, so several variants are tried.
Future<String?> decodeQrWithZxing(String path) async {
  try {
    final bytes = await io.File(path).readAsBytes();
    var image = img.decodeImage(bytes);
    if (image == null) {
      _log.warning('Unsupported or unreadable image: $path');
      return null;
    }
    image = img.bakeOrientation(image);

    final variants = <img.Image>[image];
    final longest = math.max(image.width, image.height);
    if (longest > 1600) {
      variants.add(img.copyResize(
        image,
        width: image.width >= image.height ? 1200 : null,
        height: image.height > image.width ? 1200 : null,
      ));
    }
    if (longest < 400) {
      variants.add(img.copyResize(
        image,
        width: image.width * 3,
        height: image.height * 3,
        interpolation: img.Interpolation.nearest,
      ));
    }

    for (final v in variants) {
      for (final pad in const [0, 24]) {
        final source = _luminance(v, pad);
        for (final useHybrid in const [true, false]) {
          final binarizer = useHybrid
              ? HybridBinarizer(source)
              : GlobalHistogramBinarizer(source);
          try {
            final result =
                MultiFormatReader().decode(BinaryBitmap(binarizer), _hints);
            if (result.text.isNotEmpty) return result.text.trim();
          } catch (_) {
            // try the next variant
          }
        }
      }
    }
    _log.info('No QR code found in $path');
    return null;
  } catch (e) {
    _log.warning("zxing_lib decode failed: $e");
    return null;
  }
}

/// Converts [image] to an RGB luminance source, flattening transparency onto
/// white and adding a [pad]-pixel white quiet zone around it.
RGBLuminanceSource _luminance(img.Image image, int pad) {
  final w = image.width + pad * 2;
  final h = image.height + pad * 2;
  final pixels = Int32List(w * h)..fillRange(0, w * h, 0xFFFFFF);
  for (final p in image) {
    final a = p.maxChannelValue == 0 ? 1.0 : p.a / p.maxChannelValue;
    final scale = p.maxChannelValue == 0 ? 1.0 : 255 / p.maxChannelValue;
    int ch(num c) => (c * scale * a + 255 * (1 - a)).round().clamp(0, 255);
    final r = image.hasAlpha ? ch(p.r) : (p.r * scale).round().clamp(0, 255);
    final g = image.hasAlpha ? ch(p.g) : (p.g * scale).round().clamp(0, 255);
    final b = image.hasAlpha ? ch(p.b) : (p.b * scale).round().clamp(0, 255);
    pixels[(p.y + pad) * w + (p.x + pad)] = (r << 16) | (g << 8) | b;
  }
  return RGBLuminanceSource(w, h, pixels);
}
