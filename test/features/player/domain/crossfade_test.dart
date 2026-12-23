import 'package:flutter_test/flutter_test.dart';
import 'package:songloft_flutter/features/player/domain/crossfade.dart';

void main() {
  group('crossfadeNextDelayMs', () {
    test('按节奏等待，setVolume 耗时被补偿', () {
      // 第 0 步结束已耗时 8ms，这一步本该在 20ms 发生 → 等 12ms
      expect(
        crossfadeNextDelayMs(
          elapsedMs: 8,
          step: 0,
          steps: 5,
          stepMs: 20,
        ),
        12,
      );
    });

    test('耗时超时不等待', () {
      expect(
        crossfadeNextDelayMs(
          elapsedMs: 30,
          step: 0,
          steps: 5,
          stepMs: 20,
        ),
        0,
      );
    });

    test('最后一步不等待', () {
      expect(
        crossfadeNextDelayMs(
          elapsedMs: 100,
          step: 5,
          steps: 5,
          stepMs: 20,
        ),
        0,
      );
    });
  });

  group('crossfadeRamp', () {
    test('包含起点与终点，终点被 clamp 到 0-1', () {
      final up = crossfadeRamp(0, 1, 100);
      expect(up.first, 0);
      expect(up.last, 1);
      expect(up.length, 6);

      final down = crossfadeRamp(1, 0, 100);
      expect(down.first, 1);
      expect(down.last, 0);

      final clamped = crossfadeRamp(0, 2, 100);
      expect(clamped.last, 1);
    });

    test('单调变化且所有值合法', () {
      final ramp = crossfadeRamp(0.2, 0.8, 180);
      for (var i = 1; i < ramp.length; i++) {
        expect(ramp[i], greaterThanOrEqualTo(ramp[i - 1]));
        expect(ramp[i], greaterThanOrEqualTo(0.0));
        expect(ramp[i], lessThanOrEqualTo(1.0));
      }
    });

    test('非正时长只返回终点', () {
      expect(crossfadeRamp(0, 0.5, 0), <double>[0.5]);
    });
  });

  group('shouldCrossfade', () {
    bool decide({
      bool enabled = true,
      bool isLive = false,
      bool isCasting = false,
      bool hasPrevious = true,
      bool sameSong = false,
    }) {
      return shouldCrossfade(
        enabled: enabled,
        isLive: isLive,
        isCasting: isCasting,
        hasPreviousSong: hasPrevious,
        previousSongIsSame: sameSong,
      );
    }

    test('普通切歌才做', () {
      expect(decide(), isTrue);
    });

    test('开关关闭 / 直播 / 投屏 / 首次 / 重播同一首都不做', () {
      expect(decide(enabled: false), isFalse);
      expect(decide(isLive: true), isFalse);
      expect(decide(isCasting: true), isFalse);
      expect(decide(hasPrevious: false), isFalse);
      expect(decide(sameSong: true), isFalse);
    });
  });
}
