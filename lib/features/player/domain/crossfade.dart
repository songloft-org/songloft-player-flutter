/// 切歌淡入淡出的参数与纯计算逻辑（不依赖 Flutter / Riverpod，便于单测）。
///
/// 作用对象是播放器自身的音量倍率，不改系统音量；淡入结束恢复到用户设定值。
library;

/// 淡出时长：足够消除切歌爆音，又不会让人感觉"卡了一下"。
const int crossfadeOutMs = 120;

/// 淡入时长：新曲开始前渐入，避免第一声突兀。
const int crossfadeInMs = 180;

/// 每一级音量停留时间。
const int crossfadeStepMs = 20;

/// 计算淡入淡出的采样序列（含起点与终点），音量限制在 0-1。
List<double> crossfadeRamp(double from, double to, int durationMs) {
  if (durationMs <= 0) return <double>[to.clamp(0.0, 1.0)];
  final steps = (durationMs / crossfadeStepMs).round().clamp(1, 30);
  final start = from.clamp(0.0, 1.0);
  final end = to.clamp(0.0, 1.0);
  return List<double>.generate(steps + 1, (i) {
    if (i == 0) return start;
    if (i == steps) return end;
    return (start + (end - start) * i / steps).clamp(0.0, 1.0);
  });
}

/// 计算第 [step] 步之后应等待的时间（毫秒），补偿 setVolume 本身的耗时，
/// 让整段渐变时长贴合 durationMs，而不是每步都额外叠加 IPC 开销。
/// [elapsedMs] 是从渐变开始到当前步结束的真实耗时。
int crossfadeNextDelayMs({
  required int elapsedMs,
  required int step,
  required int steps,
  required int stepMs,
}) {
  if (step >= steps) return 0;
  final due = (step + 1) * stepMs;
  final remaining = due - elapsedMs;
  return remaining > 0 ? remaining : 0;
}

/// 是否允许对这次播放做淡入淡出。
/// 直播/电台、首次播放（无上一首）、投屏都不做：
/// - 直播要求立即出声，淡入会吃掉开头几秒；
/// - 投屏音量由对端设备控制，客户端淡入淡出不起作用。
bool shouldCrossfade({
  required bool enabled,
  required bool isLive,
  required bool isCasting,
  required bool hasPreviousSong,
  required bool previousSongIsSame,
}) {
  return enabled &&
      !isLive &&
      !isCasting &&
      hasPreviousSong &&
      !previousSongIsSame;
}
