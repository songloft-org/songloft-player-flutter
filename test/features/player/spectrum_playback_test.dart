import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:songloft_flutter/core/network/api_client.dart';
import 'package:songloft_flutter/features/player/data/spectrum_codec.dart';
import 'package:songloft_flutter/features/player/domain/player_state.dart';
import 'package:songloft_flutter/features/player/presentation/providers/player_provider.dart';
import 'package:songloft_flutter/features/player/presentation/providers/spectrum_provider.dart';
import 'package:songloft_flutter/shared/models/song.dart';

// 测试用假 player：只提供 state 与可写方法，避开真实音频链路。
class _FakePlayer extends PlayerNotifier {
  @override
  PlayerState build() => PlayerState.initial;

  void setSong(Song? song, {required bool playing, required Duration at}) {
    state = PlayerState(
      currentSong: song,
      isPlaying: playing,
      currentTime: at,
    );
  }
}

class _FakeDio extends DioMixin implements Dio {
  final List<int> bytes;

  _FakeDio(this.bytes) {
    httpClientAdapter = HttpClientAdapter();
    options = BaseOptions();
  }

  @override
  Future<Response<T>> get<T>(
    String path, {
    Object? data,
    Map<String, dynamic>? queryParameters,
    Options? options,
    CancelToken? cancelToken,
    ProgressCallback? onReceiveProgress,
  }) async {
    return Response<T>(
      requestOptions: RequestOptions(path: path),
      data: bytes as T,
      statusCode: 200,
    );
  }
}

Uint8List _makeSpc(int frames, int bands) {
  final buf = Uint8List(14 + frames * bands);
  buf.setAll(0, [0x53, 0x50, 0x43, 0x31]); // SPC1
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

Song _song(int id) => Song(
      id: id,
      type: 'local',
      title: 't',
      duration: 60,
      addedAt: DateTime(2026),
      updatedAt: DateTime(2026),
    );

ProviderContainer _container(_FakePlayer player, List<int> spc) {
  return ProviderContainer(overrides: [
    playerStateProvider.overrideWith(() => player),
    dioProvider.overrideWithValue(_FakeDio(spc)),
    spectrumPrefsProvider.overrideWith(
      () => _FakeSpectrumPrefs(),
    ),
  ]);
}

class _FakeSpectrumPrefs extends SpectrumPrefsNotifier {
  @override
  SpectrumPrefs build() =>
      const SpectrumPrefs(enabled: true, palette: SpectrumPalette.color);
}

void main() {
  test('暂停期间不累计时间，恢复播放后帧不跳', () {
    fakeAsync((async) {
      final player = _FakePlayer();
      final container = _container(player, _makeSpc(200, 4));
      addTearDown(container.dispose);
      // 先读一次，让两个 notifier 完成初始化并注册 ref.listen
      container.read(playerStateProvider);
      container.read(spectrumProvider);

      // 再以播放态加载一首歌
      player.setSong(_song(1), playing: true, at: Duration.zero);
      async.flushMicrotasks();
      async.elapse(const Duration(milliseconds: 200));
      async.flushMicrotasks();
      expect(container.read(spectrumProvider).data, isNotNull);

      // 播放 400ms → 帧索引约 10
      async.elapse(const Duration(milliseconds: 400));
      async.flushMicrotasks();
      final before = container.read(spectrumProvider).frameIndex;
      expect(before, greaterThan(5));

      // 暂停 30 秒，期间帧索引必须不动
      player.setSong(_song(1), playing: false, at: const Duration(milliseconds: 600));
      async.flushMicrotasks();
      final atPause = container.read(spectrumProvider).frameIndex;
      async.elapse(const Duration(seconds: 30));
      async.flushMicrotasks();
      expect(container.read(spectrumProvider).frameIndex, atPause);

      // 恢复播放：下一帧只前进一帧，不把 30 秒算进去
      player.setSong(_song(1), playing: true, at: const Duration(milliseconds: 600));
      async.flushMicrotasks();
      async.elapse(const Duration(milliseconds: 40));
      async.flushMicrotasks();
      final after = container.read(spectrumProvider).frameIndex;
      expect(after - atPause, lessThanOrEqualTo(2), reason: '暂停时长不应计入帧进度');
    });
  });
}
