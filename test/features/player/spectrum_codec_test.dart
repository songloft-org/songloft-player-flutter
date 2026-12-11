import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:songloft_flutter/features/player/data/spectrum_codec.dart';

Uint8List _makeSpc(int frames, int bands) {
  final buf = Uint8List(14 + frames * bands);
  buf[0] = 0x53;
  buf[1] = 0x50;
  buf[2] = 0x43;
  buf[3] = 0x31;
  final view = ByteData.sublistView(buf);
  view.setUint16(4, 8000, Endian.little);
  view.setUint16(6, 40, Endian.little);
  view.setUint16(8, bands, Endian.little);
  view.setUint32(10, frames, Endian.little);
  for (var i = 0; i < frames; i++) {
    for (var b = 0; b < bands; b++) {
      buf[14 + i * bands + b] = (i * 10 + b) & 0xff;
    }
  }
  return buf;
}

void main() {
  group('parseSpectrum', () {
    test('解析合法 SPC1', () {
      final data = parseSpectrum(_makeSpc(100, 32))!;
      expect(data.sampleRate, 8000);
      expect(data.frameMs, 40);
      expect(data.bands, 32);
      expect(data.frames.length, 100);
      expect(data.frames[0].bands[0], 0);
      expect(data.frames[1].bands[0], 10);
    });

    test('坏 magic 返回 null', () {
      final buf = _makeSpc(2, 4);
      buf[0] = 0x58;
      expect(parseSpectrum(buf), isNull);
    });

    test('帧数超出实际长度返回 null', () {
      final buf = _makeSpc(2, 4);
      final view = ByteData.sublistView(buf);
      view.setUint32(10, 999, Endian.little);
      expect(parseSpectrum(buf), isNull);
    });

    test('过短返回 null', () {
      expect(parseSpectrum(Uint8List(5)), isNull);
    });
  });

  group('frameAt / framesAround', () {
    test('按进度取帧并钳制', () {
      final data = parseSpectrum(_makeSpc(3, 4))!;
      expect(data.frameAt(0)!.bands[0], 0);
      expect(data.frameAt(50)!.bands[0], 10);
      expect(data.frameAt(99999)!.bands[0], 20);
      expect(data.frameAt(-5)!.bands[0], 0);
    });

    test('帧间插值系数正确', () {
      final data = parseSpectrum(_makeSpc(3, 4))!;
      final (a, b, t) = data.framesAround(50);
      expect(a!.bands[0], 10);
      expect(b!.bands[0], 20);
      expect(t, closeTo(0.25, 0.001)); // 50/40 = 1.25
    });
  });

  group('bandsAt 帧间插值', () {
    test('整帧位置返回原值', () {
      final data = parseSpectrum(_makeSpc(3, 4))!;
      expect(data.bandsAt(0), [0, 1, 2, 3]);
    });

    test('半帧位置线性插值', () {
      final buf = _makeSpc(2, 4);
      for (var b = 0; b < 4; b++) buf[14 + 4 + b] = 100;
      final data = parseSpectrum(buf)!;
      final got = data.bandsAt(20);
      expect(got, [(0 + 100) / 2, (1 + 100) / 2, (2 + 100) / 2, (3 + 100) / 2]
          .map((v) => v.round()));
    });

    test('末帧之后钳制到末帧', () {
      final data = parseSpectrum(_makeSpc(2, 4))!;
      expect(data.bandsAt(99999).length, 4);
    });
  });

  group('spectrumColor', () {
    test('黑白模式灰阶', () {
      final c = spectrumColor(0, 32, 255, SpectrumPalette.mono);
      expect(c.r, 255);
      expect(c.g, 255);
      expect(c.b, 255);
      final d = spectrumColor(0, 32, 0, SpectrumPalette.mono);
      expect(d.r, 0);
    });

    test('彩色模式低高频色相不同', () {
      final low = spectrumColor(0, 32, 200, SpectrumPalette.color);
      final high = spectrumColor(31, 32, 200, SpectrumPalette.color);
      // 低频偏青（b>r），高频偏红（r>b）
      expect(low.b, greaterThan(low.r));
      expect(high.r, greaterThan(high.b));
    });
  });
}
