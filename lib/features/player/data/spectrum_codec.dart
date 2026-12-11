import 'dart:typed_data';

/// SPC1 频谱数据解析（与服务端 internal/services/spectrum_codec.go 对应）。
///
/// 格式（小端）："SPC1" | sampleRate u16 | frameMs u16 | bands u16 |
/// frameCount u32 | 每帧 bands 字节（0-255 频段能量）。
class SpectrumFrame {
  final Uint8List bands;

  const SpectrumFrame(this.bands);
}

class SpectrumData {
  final int sampleRate;
  final int frameMs;
  final int bands;
  final List<SpectrumFrame> frames;

  const SpectrumData({
    required this.sampleRate,
    required this.frameMs,
    required this.bands,
    required this.frames,
  });

  /// 按播放进度（毫秒）取帧，超出范围钳制到首尾。
  SpectrumFrame? frameAt(int positionMs) {
    if (frames.isEmpty || frameMs <= 0) return null;
    var idx = positionMs ~/ frameMs;
    if (idx < 0) idx = 0;
    if (idx >= frames.length) idx = frames.length - 1;
    return frames[idx];
  }

  /// 取 [positionMs] 两侧的帧与插值系数，用于帧间平滑。
  (SpectrumFrame?, SpectrumFrame?, double) framesAround(int positionMs) {
    if (frames.isEmpty || frameMs <= 0) return (null, null, 0.0);
    final exact = positionMs / frameMs;
    var i = exact.floor();
    if (i < 0) i = 0;
    if (i >= frames.length) return (frames.last, frames.last, 0.0);
    final next = i + 1 < frames.length ? i + 1 : i;
    return (frames[i], frames[next], exact - i);
  }

  /// 按位置取插值后的频段能量（线性插值，0-255），避免 25fps 硬跳阶。
  Uint8List bandsAt(int positionMs) {
    final (cur, next, t) = framesAround(positionMs);
    if (cur == null) return Uint8List(0);
    if (next == null || next.bands.length != cur.bands.length || t <= 0) {
      return cur.bands;
    }
    final out = Uint8List(cur.bands.length);
    for (var i = 0; i < out.length; i++) {
      out[i] = (cur.bands[i] + (next.bands[i] - cur.bands[i]) * t)
          .round()
          .clamp(0, 255);
    }
    return out;
  }
}

/// 解析 SPC1 二进制；格式错误返回 null（不抛异常，坏数据直接降级为无频谱）。
SpectrumData? parseSpectrum(Uint8List buf) {
  const header = 14;
  if (buf.length < header) return null;
  if (buf[0] != 0x53 || buf[1] != 0x50 || buf[2] != 0x43 || buf[3] != 0x31) {
    return null; // SPC1
  }
  final view = ByteData.sublistView(buf);
  final sampleRate = view.getUint16(4, Endian.little);
  final frameMs = view.getUint16(6, Endian.little);
  final bands = view.getUint16(8, Endian.little);
  final count = view.getUint32(10, Endian.little);
  if (bands == 0 || bands > 256 || frameMs == 0) return null;
  final need = header + count * bands;
  if (need > buf.length) return null;

  final frames = <SpectrumFrame>[];
  for (var i = 0; i < count; i++) {
    final off = header + i * bands;
    frames.add(SpectrumFrame(Uint8List.sublistView(buf, off, off + bands)));
  }
  return SpectrumData(
    sampleRate: sampleRate,
    frameMs: frameMs,
    bands: bands,
    frames: frames,
  );
}

/// 频谱配色模式。
enum SpectrumPalette { mono, color }

/// 把单帧频段能量按配色映射为颜色。
/// - mono：黑白灰阶，亮度=能量。
/// - color：低→高 从青绿到橙红的渐变（参考常见桌面播放器频谱）。
SpectrumColor spectrumColor(
  int band,
  int totalBands,
  int value,
  SpectrumPalette palette,
) {
  final v = value.clamp(0, 255) / 255.0;
  if (palette == SpectrumPalette.mono) {
    final g = (255 * v).round();
    return SpectrumColor(g, g, g);
  }
  // 色相从 190°（青）到 10°（红）随频段升高；明度随能量。
  final t = totalBands <= 1 ? 0.0 : band / (totalBands - 1);
  final hue = 190 - t * 180; // 190 -> 10
  final hsv = _hsvToRgb(hue / 360.0, 0.85, 0.35 + 0.65 * v);
  return hsv;
}

class SpectrumColor {
  final int r;
  final int g;
  final int b;
  const SpectrumColor(this.r, this.g, this.b);
}

SpectrumColor _hsvToRgb(double h, double s, double v) {
  if (s <= 0) {
    final g = (v * 255).round();
    return SpectrumColor(g, g, g);
  }
  final i = (h * 6).floor();
  final f = h * 6 - i;
  final p = v * (1 - s);
  final q = v * (1 - f * s);
  final t = v * (1 - (1 - f) * s);
  double r = 0, g = 0, b = 0;
  switch (i % 6) {
    case 0:
      r = v;
      g = t;
      b = p;
      break;
    case 1:
      r = q;
      g = v;
      b = p;
      break;
    case 2:
      r = p;
      g = v;
      b = t;
      break;
    case 3:
      r = p;
      g = q;
      b = v;
      break;
    case 4:
      r = t;
      g = p;
      b = v;
      break;
    case 5:
      r = v;
      g = p;
      b = q;
      break;
  }
  return SpectrumColor((r * 255).round(), (g * 255).round(), (b * 255).round());
}
