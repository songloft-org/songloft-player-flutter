import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/storage/app_preferences.dart';
import '../../../../features/auth/presentation/providers/auth_provider.dart';
import '../../../../features/player/data/spectrum_codec.dart';
import '../../../../features/player/presentation/providers/spectrum_provider.dart';

/// 设备本地的频谱显示偏好（不参与服务端同步）。
/// 写入 AppPreferences，同时镜像到运行时的 spectrumPrefsProvider 让播放页即时生效。
class SpectrumPreferencesNotifier extends Notifier<SpectrumPrefs> {
  bool _userTouched = false;
  Future<void> _writes = Future<void>.value();

  @override
  SpectrumPrefs build() {
    _userTouched = false;
    _load();
    return const SpectrumPrefs(enabled: false, palette: SpectrumPalette.color);
  }

  Future<void> _load() async {
    try {
      final prefs = await ref.read(appPreferencesProvider.future);
      if (!ref.mounted || _userTouched) return;
      final enabled = prefs.isSpectrumEnabled();
      final palette =
          prefs.getSpectrumPalette() == 'mono'
              ? SpectrumPalette.mono
              : SpectrumPalette.color;
      final value = SpectrumPrefs(enabled: enabled, palette: palette);
      state = value;
      ref.read(spectrumPrefsProvider.notifier).state = value;
    } catch (_) {
      // 读取失败保留默认值
    }
  }

  Future<void> setEnabled(bool enabled) async {
    await _apply(
      state.copyWith(enabled: enabled),
      (prefs) => prefs.setSpectrumEnabled(enabled),
    );
  }

  Future<void> setPalette(SpectrumPalette palette) async {
    await _apply(
      state.copyWith(palette: palette),
      (prefs) => prefs.setSpectrumPalette(palette.name),
    );
  }

  Future<void> _apply(
    SpectrumPrefs value,
    Future<bool> Function(AppPreferences prefs) write,
  ) async {
    _userTouched = true;
    state = value;
    ref.read(spectrumPrefsProvider.notifier).state = value;
    final preferences = ref.read(appPreferencesProvider.future);
    _writes = _writes.then((_) async {
      try {
        final prefs = await preferences;
        await write(prefs);
      } catch (_) {
        // 本地持久化失败不阻塞当前会话
      }
    });
    return _writes;
  }
}

final spectrumPreferencesProvider =
    NotifierProvider<SpectrumPreferencesNotifier, SpectrumPrefs>(
      SpectrumPreferencesNotifier.new,
    );
