import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/spectrum_codec.dart';
import '../providers/spectrum_provider.dart';

/// 播放页频谱可视化小组件。
/// 只读服务端预生成 + 按进度回放的帧数据；开关关闭或数据为空时不占空间。
class SpectrumVisualizer extends ConsumerWidget {
  const SpectrumVisualizer({super.key, this.height = 56});

  final double height;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final prefs = ref.watch(spectrumPrefsProvider);
    if (!prefs.enabled) return const SizedBox.shrink();

    final playback = ref.watch(spectrumProvider);
    final data = playback.data;
    if (data == null || data.frames.isEmpty) return SizedBox(height: height);

    return SizedBox(
      height: height,
      child: CustomPaint(
        painter: _SpectrumPainter(
          values: data.bandsAt(playback.positionMs),
          palette: prefs.palette,
        ),
        size: Size.infinite,
      ),
    );
  }
}

class _SpectrumPainter extends CustomPainter {
  _SpectrumPainter({required this.values, required this.palette});

  final Uint8List values;
  final SpectrumPalette palette;

  @override
  void paint(Canvas canvas, Size size) {
    final bands = values.length;
    if (bands == 0 || size.width <= 0 || size.height <= 0) return;

    const gap = 2.0;
    final barWidth = (size.width - gap * (bands - 1)) / bands;
    if (barWidth <= 0) return;

    for (var i = 0; i < bands; i++) {
      final value = values[i];
      final h = (value / 255.0) * size.height;
      final color = spectrumColor(i, bands, value, palette);
      final paint =
          Paint()
            ..color = Color.fromRGBO(color.r, color.g, color.b, 0.9)
            ..style = PaintingStyle.fill;
      final x = i * (barWidth + gap);
      final y = size.height - h;
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(x, y, barWidth, h),
          const Radius.circular(2),
        ),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_SpectrumPainter old) =>
      old.values != values || old.palette != palette;
}
