import 'dart:io';

import 'package:image/image.dart' as img;

/// آیکون تطبیقی اندروید فقط بخش مرکزی تصویر را نشان می‌دهد (ناحیهٔ امن).
/// پس آیکون اصلی را کوچک‌تر روی زمینهٔ شفاف می‌گذاریم تا در همهٔ شکل‌ها
/// (دایره، مربع گرد، قطره) کامل دیده شود.
void main() {
  final bytes = File('assets/icon/app_icon.png').readAsBytesSync();
  final source = img.decodeImage(bytes)!;
  final canvas = img.Image(width: 1024, height: 1024, numChannels: 4);
  final size = (1024 * 0.7).round();
  final resized = img.copyResize(source, width: size, height: size);
  final offset = (1024 - size) ~/ 2;
  img.compositeImage(canvas, resized, dstX: offset, dstY: offset);
  File('assets/icon/app_icon_foreground.png')
      .writeAsBytesSync(img.encodePng(canvas));
  stdout.writeln('assets/icon/app_icon_foreground.png written');
}
