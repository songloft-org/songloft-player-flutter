import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:songloft_flutter/core/network/api_exceptions.dart';
import 'package:songloft_flutter/features/jsplugin/data/jsplugin_api.dart';

class _RegistryAdapter implements HttpClientAdapter {
  RequestOptions? request;
  FutureOr<ResponseBody> Function(RequestOptions)? reply;
  String body =
      '{"plugins":[],"total":0,"page":1,"page_size":20,"results":[],"has_update":false}';

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    request = options;
    if (reply case final handler?) return handler(options);
    return ResponseBody.fromString(
      body,
      200,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

ResponseBody _json(int status, Object data) => ResponseBody.fromString(
  jsonEncode(data),
  status,
  headers: {
    Headers.contentTypeHeader: [Headers.jsonContentType],
  },
);

void main() {
  test('插件播放栏只接受静态声明中的显式 host 值', () async {
    final adapter = _RegistryAdapter();
    final api = JSPluginApi(
      dio: Dio(BaseOptions(baseUrl: 'http://localhost:58091'))
        ..httpClientAdapter = adapter,
    );

    adapter.body = '{"ui":{"playerBar":"host"}}';
    expect(await api.declaresHostPlayerBar('music'), isTrue);
    expect(
      adapter.request?.path,
      '/api/v1/jsplugin/music/static/songloft-ui.json',
    );
    for (final body in [
      '<!doctype html><title>SPA fallback</title>',
      '{"ui":{}}',
      '{"ui":{"playerBar":true}}',
      '{"ui":{"playerBar":"plugin"}}',
    ]) {
      adapter.body = body;
      expect(await api.declaresHostPlayerBar('music'), isFalse, reason: body);
    }
  });

  test('插件安装和更新使用独立超时，普通查询保留默认值', () async {
    final adapter = _RegistryAdapter();
    final dio = Dio(
      BaseOptions(
        baseUrl: 'http://localhost:58091',
        receiveTimeout: const Duration(seconds: 15),
      ),
    )..httpClientAdapter = adapter;
    final api = JSPluginApi(dio: dio);

    await api.updatePlugin(35, force: true);
    expect(adapter.request?.receiveTimeout, const Duration(minutes: 4));
    expect(adapter.request?.data, containsPair('force', true));

    adapter.reply =
        (request) =>
            _json(request.path.endsWith('install-async') ? 404 : 200, {});
    await api.installFromRegistry(
      downloadUrl: 'https://example.com/plugin.zip',
    );
    expect(adapter.request?.path, '/api/v1/jsplugins/registry/install');
    expect(adapter.request?.receiveTimeout, const Duration(minutes: 4));
    expect(
      adapter.request?.data,
      containsPair('download_url', 'https://example.com/plugin.zip'),
    );
    adapter.reply = null;

    await api.uploadPluginBytes(Uint8List.fromList([1, 2, 3]), 'plugin.zip');
    expect(adapter.request?.receiveTimeout, const Duration(minutes: 4));

    await api.updateAllPlugins();
    expect(adapter.request?.receiveTimeout, const Duration(minutes: 30));

    await api.checkUpdate(35);
    expect(adapter.request?.receiveTimeout, const Duration(seconds: 45));
    await api.getPlugins();
    expect(adapter.request?.receiveTimeout, const Duration(seconds: 15));
    expect(dio.options.receiveTimeout, const Duration(seconds: 15));
  });

  test('异步安装丢失提交回执和进度响应后使用同一任务继续', () async {
    final adapter = _RegistryAdapter();
    final api = JSPluginApi(
      dio: Dio(BaseOptions(baseUrl: 'http://localhost:58091'))
        ..httpClientAdapter = adapter,
    );
    final stages = <RegistryInstallStage>[];
    String? id;
    var submits = 0;
    var polls = 0;
    adapter.reply = (request) {
      if (request.method == 'POST') {
        expect(request.path, '/api/v1/jsplugins/registry/install-async');
        final body = request.data as Map<String, dynamic>;
        expect(body['source_url'], 'https://example.com/registry.json');
        submits++;
        if (submits == 1) {
          id = body['request_id'] as String;
          throw DioException(
            requestOptions: request,
            type: DioExceptionType.connectionError,
          );
        }
        expect(body['request_id'], id);
        return _json(202, {'job_id': id});
      }
      expect(request.path, '/api/v1/jsplugins/registry/install/progress');
      expect(request.queryParameters['job_id'], id);
      polls++;
      return switch (polls) {
        1 => _json(200, {'state': 'downloading'}),
        2 => _json(502, {}),
        3 => _json(200, {'state': 'installing'}),
        _ => _json(200, {
          'state': 'done',
          'status': 201,
          'activation_error': '启用失败',
          'body': {'success': 1},
        }),
      };
    };
    final result = await api.installFromRegistry(
      downloadUrl: 'https://example.com/plugin.zip',
      sourceUrl: 'https://example.com/registry.json',
      onProgress: stages.add,
    );
    expect(result.success, 1);
    expect(result.activationError, '启用失败');
    expect(submits, 2);
    expect(stages, [
      RegistryInstallStage.downloading,
      RegistryInstallStage.installing,
    ]);
  });

  test('进度终态保留覆盖冲突和安装错误，任务过期不重新安装', () async {
    final adapter = _RegistryAdapter();
    final api = JSPluginApi(
      dio: Dio(BaseOptions(baseUrl: 'http://localhost:58091'))
        ..httpClientAdapter = adapter,
    );
    var submitted = 0;
    var progress = _json(200, {
      'state': 'conflict',
      'status': 409,
      'message': '需要确认覆盖',
    });
    adapter.reply = (request) {
      if (request.method == 'GET') return progress;
      submitted++;
      expect(request.path, '/api/v1/jsplugins/registry/install-async');
      return _json(202, {'job_id': request.data['request_id']});
    };
    Future<JSPluginUploadResponse> install() =>
        api.installFromRegistry(downloadUrl: 'https://example.com/plugin.zip');
    await expectLater(
      install(),
      throwsA(isA<ApiException>().having((e) => e.statusCode, 'status', 409)),
    );
    progress = _json(200, {
      'state': 'failed',
      'status': 200,
      'body': {'failed': 1},
    });
    expect((await install()).failed, 1);
    progress = _json(404, {'error': '任务已过期'});
    await expectLater(
      install(),
      throwsA(isA<ApiException>().having((e) => e.statusCode, 'status', 404)),
    );
    expect(submitted, 3);
  });

  test('注册表刷新使用独立的 60 秒接收超时', () async {
    final adapter = _RegistryAdapter();
    final dio = Dio(
      BaseOptions(
        baseUrl: 'http://localhost:58091',
        receiveTimeout: const Duration(seconds: 15),
      ),
    )..httpClientAdapter = adapter;
    final api = JSPluginApi(dio: dio);

    final response = await api.refreshRegistry(allSources: true);

    expect(response.plugins, isEmpty);
    expect(adapter.request?.path, '/api/v1/jsplugins/registry/refresh');
    expect(adapter.request?.receiveTimeout, const Duration(seconds: 60));
    expect(adapter.request?.data, containsPair('all_sources', true));
  });
}
