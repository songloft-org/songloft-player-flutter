import 'dart:async';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/network/api_client.dart';
import '../../data/spectrum_codec.dart';
import '../../domain/player_state.dart';
import 'player_provider.dart';

/// 频谱显示状态：是否启用、配色（mono/color）。
class SpectrumPrefs {
  final bool enabled;
  final SpectrumPalette palette;

  const SpectrumPrefs({required this.enabled, required this.palette});

  SpectrumPrefs copyWith({bool? enabled, SpectrumPalette? palette}) {
    return SpectrumPrefs(
      enabled: enabled ?? this.enabled,
      palette: palette ?? this.palette,
    );
  }
}

/// 频谱偏好 provider（运行时状态；持久化在设置页读写 AppPreferences）。
class SpectrumPrefsNotifier extends Notifier<SpectrumPrefs> {
  @override
  SpectrumPrefs build() =>
      const SpectrumPrefs(enabled: false, palette: SpectrumPalette.color);
}

final spectrumPrefsProvider =
    NotifierProvider<SpectrumPrefsNotifier, SpectrumPrefs>(
      SpectrumPrefsNotifier.new,
    );

/// 一首歌的解码结果 + 当前帧索引。
class SpectrumPlayback {
  final SpectrumData? data;
  final int frameIndex;

  /// 当前播放位置（毫秒），供 UI 做帧间插值。
  final int positionMs;
  final bool loading;

  const SpectrumPlayback({
    this.data,
    this.frameIndex = 0,
    this.positionMs = 0,
    this.loading = false,
  });
}

/// 频谱回放控制器：按 song id 拉取并缓存 SPC1，用 ticker 逐帧推进，
/// 监听 playerState 的 currentSong / currentTime / isPlaying 做同步。
class SpectrumNotifier extends Notifier<SpectrumPlayback> {
  Timer? _ticker;
  int? _loadedSongId;
  int _currentSongId = 0;
  int _positionMs = 0;
  bool _playing = false;
  int _lastStatePositionMs = 0;
  DateTime? _lastTick;

  @override
  SpectrumPlayback build() {
    ref.listen<PlayerState>(
      playerStateProvider,
      (_, next) => _onPlayerState(next),
    );
    // 设置页改开关/配色时镜像 provider 会变，频谱实例跟着刷新。
    ref.listen<SpectrumPrefs>(
      spectrumPrefsProvider,
      (_, _) => refresh(),
    );
    ref.onDispose(() => _ticker?.cancel());
    _ticker = Timer.periodic(const Duration(milliseconds: 40), (_) => _tick());
    return const SpectrumPlayback();
  }

  void _onPlayerState(PlayerState state) {
    final prefs = ref.read(spectrumPrefsProvider);
    if (!prefs.enabled) return;

    final songId = state.currentSong?.id ?? 0;
    final posMs = state.currentTime.inMilliseconds;
    final playing = state.isPlaying;

    // seek 或切歌：以宿主位置为准重置进度
    if (songId != _currentSongId) {
      _currentSongId = songId;
      _positionMs = posMs;
      _lastStatePositionMs = posMs;
      _load(songId);
    } else if ((posMs - _lastStatePositionMs).abs() > 500) {
      // 位置跳变（seek），重置
      _positionMs = posMs;
      _lastStatePositionMs = posMs;
    }
    _playing = playing;
    _emit();
  }

  Future<void> _load(int songId) async {
    if (songId <= 0) {
      if (ref.mounted) state = const SpectrumPlayback();
      return;
    }
    if (_loadedSongId == songId && state.data != null) {
      _emit();
      return;
    }
    if (ref.mounted) state = const SpectrumPlayback(loading: true);
    try {
      final dio = ref.read(dioProvider);
      final resp = await dio.get<List<int>>(
        '/api/v1/songs/$songId/spectrum',
        options: Options(responseType: ResponseType.bytes),
      );
      final data = resp.data;
      if (data == null) throw StateError('empty spectrum');
      final parsed = parseSpectrum(Uint8List.fromList(data));
      if (!ref.mounted) return;
      // 请求期间可能已切歌：旧歌的慢响应不得覆盖新歌的频谱。
      if (songId != _currentSongId) return;
      _loadedSongId = songId;
      state = SpectrumPlayback(data: parsed, positionMs: _positionMs);
      _emit();
    } catch (_) {
      // 生成失败/网络错误：静默降级为无频谱，不影响播放。
      // 同样要防串歌：旧请求的失败不能清空当前新歌的频谱。
      if (ref.mounted && songId == _currentSongId) {
        state = const SpectrumPlayback();
      }
    }
  }

  void _tick() {
    // 暂停/加载期间丢弃时间基准，恢复后按一帧推进，
    // 避免把暂停时长算进频谱进度导致跳帧。
    if (!_playing || state.data == null) {
      _lastTick = null;
      return;
    }
    final data = state.data!;
    final now = DateTime.now();
    final elapsed =
        _lastTick == null
            ? data.frameMs
            : now.difference(_lastTick!).inMilliseconds;
    _lastTick = now;
    // 按真实流逝时间推进，避免 ticker 抖动造成频谱越走越偏。
    _positionMs += elapsed > 0 ? elapsed : data.frameMs;
    final maxMs = data.frames.length * data.frameMs;
    if (_positionMs > maxMs) _positionMs = maxMs;
    _emit();
  }

  void _emit() {
    final data = state.data;
    if (data == null || data.frames.isEmpty) return;
    var idx = _positionMs ~/ data.frameMs;
    if (idx < 0) idx = 0;
    if (idx >= data.frames.length) idx = data.frames.length - 1;
    if (idx != state.frameIndex ||
        _positionMs != state.positionMs ||
        state.loading) {
      state = SpectrumPlayback(
        data: data,
        frameIndex: idx,
        positionMs: _positionMs,
      );
    }
  }

  /// 设置页切换开关时调用：立即加载当前歌曲。
  void refresh() {
    _lastTick = null;
    final prefs = ref.read(spectrumPrefsProvider);
    if (prefs.enabled) {
      _currentSongId = 0; // 强制重新走 _load
      _onPlayerState(ref.read(playerStateProvider));
    } else {
      _loadedSongId = null;
      state = const SpectrumPlayback();
    }
  }
}

final spectrumProvider = NotifierProvider<SpectrumNotifier, SpectrumPlayback>(
  SpectrumNotifier.new,
);
