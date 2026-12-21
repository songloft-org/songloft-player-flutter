import 'dart:convert';
import 'dart:io' show Directory, FileSystemException, Platform;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

import '../../../core/utils/webview_support.dart';
import '../../../l10n/app_localizations.dart';
import '../../../shared/widgets/confirm_dialog.dart';
import '../../player/domain/player_state.dart';
import '../../player/presentation/providers/player_provider.dart';
import 'plugin_host_dispatch.dart';
import 'plugin_player_ui.dart';

bool _savingPluginFile = false;
bool _requestingPluginClipboard = false;

/// 插件页 ↔ Flutter 宿主的**原生**桥接（客户端 SDK 的能力层，native 平台）。
///
/// 让在客户端 webview 中打开的插件页面调用宿主播放器能力（改写正在播放队列、
/// 播放控制、订阅播放状态等）。协议见 `@songloft/client-sdk` 与 `common.js`：
///   - JS → Dart：`flutter_inappwebview.callHandler('songloftHost', {ns, method, params})`
///     回调统一返回 `{ok:true, data}` 或 `{ok:false, error}`。
///   - Dart → JS：播放状态变更经 `window.postMessage({type:'songloft-player-state', state})`
///     推给页面（节流：仅关键字段变化时推送，避免进度每秒刷屏）。
///
/// 分发逻辑委托传输无关的 [PluginHostDispatcher]（与 Web/iframe 链路共用）。
/// 两个 native 插件页面（`plugin_tab_page_native` / `plugin_webview_page_native`）
/// 复用本 mixin，避免逻辑重复。Web 平台的 iframe 链路见 `plugin_tab_page_stub.dart`。
mixin PluginHostBridgeMixin<T extends ConsumerStatefulWidget>
    on ConsumerState<T> {
  static const String _handlerName = 'songloftHost';

  InAppWebViewController? _bridgeController;
  String? _lastPushedStateSig;
  PluginHostDispatcher? _dispatcher;
  int _clipboardPageGeneration = 0;

  bool get isPluginUiActive;

  PluginHostDispatcher get _hostDispatcher =>
      _dispatcher ??= PluginHostDispatcher(
        ref,
        platformName: _platformName(),
        cookieProvider: _getCookiesForOrigin,
        savePluginFile:
            Platform.isAndroid || Platform.isIOS ? _savePluginFile : null,
        readPluginClipboard:
            Platform.isAndroid || Platform.isIOS ? _readPluginClipboard : null,
        openPlayerUi:
            ({required queue}) => openPluginPlayerUi(
              context,
              ref,
              queue: queue,
              isActive: () => isPluginUiActive,
            ),
      );

  void invalidatePluginClipboard() => _clipboardPageGeneration++;

  Future<String?> _readPluginClipboard() async {
    final generation = _clipboardPageGeneration;
    bool isCurrentPage() =>
        mounted && isPluginUiActive && generation == _clipboardPageGeneration;
    bool canRequestPaste() =>
        isCurrentPage() &&
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

    if (!canRequestPaste() || _requestingPluginClipboard) return null;
    _requestingPluginClipboard = true;
    try {
      final l10n = AppLocalizations.of(context);
      final approved = await ConfirmDialog.show(
        context,
        title: l10n.homePluginClipboardPrompt,
        confirmText: l10n.homePluginClipboardPaste,
      );
      if (!approved || !canRequestPaste()) return null;
      final text = (await Clipboard.getData(Clipboard.kTextPlain))?.text;
      return isCurrentPage() && text != null && text.isNotEmpty ? text : null;
    } on PlatformException {
      return null;
    } finally {
      _requestingPluginClipboard = false;
    }
  }

  Future<bool> _savePluginFile(String encoded, String filename) async {
    if (!mounted || !isPluginUiActive) {
      throw StateError('plugin page is no longer active');
    }
    if (_savingPluginFile) {
      throw StateError('a file save is already in progress');
    }

    const maxBytes = 8 * 1024 * 1024;
    if (encoded.length > ((maxBytes + 2) ~/ 3) * 4 ||
        encoded.length % 4 != 0 ||
        RegExp(r'[^A-Za-z0-9+/=]').hasMatch(encoded)) {
      throw const FormatException('invalid download data');
    }
    final bytes = base64Decode(encoded);
    if (bytes.length > maxBytes) throw StateError('download exceeds 8 MiB');

    _savingPluginFile = true;
    Directory? staging;
    try {
      var pickerName = filename;
      if (Platform.isIOS) {
        // file_picker 10.x stages exports in Documents using fileName.
        // Isolate the staging source so existing user files cannot be replaced.
        final documents = await getApplicationDocumentsDirectory();
        staging = await documents.createTemp('songloft-plugin-export-');
        pickerName =
            '${staging.path.split(Platform.pathSeparator).last}/$filename';
      }
      if (!mounted || !isPluginUiActive) {
        throw StateError('plugin page is no longer active');
      }
      return await FilePicker.platform.saveFile(
            fileName: pickerName,
            bytes: bytes,
          ) !=
          null;
    } finally {
      try {
        await staging?.delete(recursive: true);
      } on FileSystemException {
        // Preserve the save result if iOS already removed the export source.
      }
      _savingPluginFile = false;
    }
  }

  Future<Map<String, String>> _getCookiesForOrigin(String origin) async {
    // Linux 桌面没有 flutter_inappwebview 平台实现，`CookieManager.instance()`
    // 与 `InAppWebView` 一样会在 null-check 上崩溃（songloft-org/songloft-player#47）。
    // 先抛明确错误，由 dispatcher 统一转成 `{ok:false, error}` 的 reject。
    if (!isWebViewPlatformAvailable()) {
      throw Exception(
        'getCookies is not available: no WebView implementation on this platform',
      );
    }
    final cookieManager = CookieManager.instance();
    final cookies = await cookieManager.getCookies(url: WebUri(origin));
    final result = <String, String>{};
    for (final cookie in cookies) {
      result[cookie.name] = cookie.value;
    }
    return result;
  }

  /// 在 `onWebViewCreated` 里调用，注册 JS→Dart handler。
  void registerHostBridge(InAppWebViewController controller) {
    _bridgeController = controller;
    controller.addJavaScriptHandler(
      handlerName: _handlerName,
      callback: (args) {
        final req =
            (args.isNotEmpty && args[0] is Map)
                ? Map<String, dynamic>.from(args[0] as Map)
                : <String, dynamic>{};
        return _hostDispatcher.handleCall(req);
      },
    );
  }

  /// 在 `build()` 里调用，监听播放状态并推送给插件页。
  /// `ref.listen` 在 build 中调用是 Riverpod 的推荐用法，订阅生命周期由框架管理。
  void listenPlayerState() {
    ref.listen<PlayerState>(playerStateProvider, (prev, next) {
      final sig = _hostDispatcher.stateSignature(next);
      if (sig == _lastPushedStateSig) return;
      _lastPushedStateSig = sig;
      final controller = _bridgeController;
      if (controller == null) return;
      final json = jsonEncode(_hostDispatcher.stateToJson(next));
      controller.evaluateJavascript(
        source:
            "window.postMessage({type:'songloft-player-state',state:$json},'*')",
      );
    });
  }

  String _platformName() {
    if (kIsWeb) return 'web';
    if (Platform.isAndroid) return 'android';
    if (Platform.isIOS) return 'ios';
    if (Platform.isMacOS) return 'macos';
    if (Platform.isWindows) return 'windows';
    if (Platform.isLinux) return 'linux';
    return 'unknown';
  }
}
