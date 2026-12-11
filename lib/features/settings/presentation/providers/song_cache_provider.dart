import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/backend/run_mode_provider.dart';
import '../../../../core/storage/song_cache_service.dart';
import '../../../../shared/models/song.dart';

/// 某首歌能否在本机缓存（songloft-org/songloft#312）：
/// - Web 无持久文件存储，一律不可
/// - 直播/电台流无法缓存
/// - Bundle 本地模式下 `local` 歌曲后端就在设备上，缓存属重复占用
bool canCacheLocally(Song song, {required RunMode runMode}) {
  if (kIsWeb) return false;
  if (song.isLive) return false;
  if (runMode == RunMode.local && song.type == 'local') return false;
  return true;
}

/// 本机歌曲缓存状态。`state` 是修订号，每次增删缓存后自增以触发 UI 重建；
/// 具体查询/操作转发到单例 [SongCacheService]。
final songCacheProvider = NotifierProvider<SongCacheNotifier, int>(
  SongCacheNotifier.new,
);

final songCacheServiceProvider = Provider<SongCacheService>(
  (ref) => SongCacheService(),
);

class SongCacheNotifier extends Notifier<int> {
  SongCacheService get _service => ref.read(songCacheServiceProvider);

  @override
  int build() {
    // 首帧异步载入索引，完成后 bump 修订号刷新已挂载的 UI。
    if (!kIsWeb) {
      _service
          .load()
          .then((_) {
            if (ref.mounted) state = state + 1;
          })
          .catchError((Object e) {
            debugPrint('[SongCache] load failed: $e');
          });
    }
    return 0;
  }

  // ── 查询（同步，读内存索引）───────────────────────────────────────────────
  bool isCached(int songId) => _service.isCached(songId);
  CachedSongEntry? entry(int songId) => _service.entry(songId);
  int totalSize() => _service.totalSize();
  int cachedCount() => _service.cachedCount();
  List<CachedSongEntry> get manualEntries => _service.manualEntries;
  Map<int, List<CachedSongEntry>> playlistGroups() => _service.playlistGroups();

  // ── 操作 ──────────────────────────────────────────────────────────────────

  /// 缓存单曲（打 [kSongCacheTagManual] 标签）。
  Future<void> cacheSong(
    Song song, {
    required String quality,
    required int maxSize,
    int maxSongs = 0,
    void Function(int received, int total)? onProgress,
    CancelToken? cancelToken,
  }) async {
    await _service.cache(
      song,
      tag: kSongCacheTagManual,
      quality: quality,
      maxSize: maxSize,
      maxSongs: maxSongs,
      onProgress: onProgress,
      cancelToken: cancelToken,
    );
    bump();
  }

  /// 批量缓存一个曲库目录下的所有歌。
  /// 返回 (成功数, 因到上限跳过的首数, 失败数)。已缓存的歌计为成功。
  /// [songs] 由目录页按 pathPrefix 拉取后传入，[tag] 用目录名区分来源。
  Future<({int cached, int skipped, int failed})> cacheDirectory(
    List<Song> songs, {
    required String tag,
    required String quality,
    required int maxSize,
    required int maxSongs,
    void Function(int done, int total)? onProgress,
    CancelToken? cancelToken,
  }) async {
    var cached = 0;
    var skipped = 0;
    var failed = 0;
    for (var i = 0; i < songs.length; i++) {
      if (cancelToken?.isCancelled == true) break;
      final song = songs[i];
      try {
        await _service.cache(
          song,
          tag: tag,
          quality: quality,
          maxSize: maxSize,
          maxSongs: maxSongs,
          cancelToken: cancelToken,
        );
        cached++;
      } on SongCacheLimitExceeded {
        skipped++;
      } on SongCacheCountLimitExceeded {
        skipped++;
      } catch (_) {
        failed++;
      }
      onProgress?.call(i + 1, songs.length);
    }
    bump();
    return (cached: cached, skipped: skipped, failed: failed);
  }

  Future<void> removeSong(int songId) async {
    try {
      await _service.removeSong(songId);
    } finally {
      bump();
    }
  }

  Future<void> removePlaylist(int playlistId) async {
    try {
      await _service.removePlaylist(playlistId);
    } finally {
      bump();
    }
  }

  Future<void> clearAll() async {
    try {
      await _service.clearAll();
    } finally {
      bump();
    }
  }

  /// 供批量队列在多首完成后统一刷新一次 UI。
  void bump() {
    if (ref.mounted) state = state + 1;
  }
}
