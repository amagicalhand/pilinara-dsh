import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:PiliPlus/common/constants.dart';
import 'package:PiliPlus/http/api.dart';
import 'package:PiliPlus/http/browser_ua.dart';
import 'package:PiliPlus/http/dynamics.dart';
import 'package:PiliPlus/http/init.dart';
import 'package:PiliPlus/http/search.dart';
import 'package:PiliPlus/services/agent_bridge/agent_bridge_contract.dart';
import 'package:PiliPlus/utils/accounts.dart';
import 'package:PiliPlus/utils/id_utils.dart';
import 'package:PiliPlus/utils/page_utils.dart';
import 'package:PiliPlus/utils/utils.dart';
import 'package:PiliPlus/utils/wbi_sign.dart';
import 'package:dio/dio.dart';
import 'package:flutter/widgets.dart';
import 'package:get/get.dart';

typedef BridgeLogCallback =
    void Function(String method, String path, int status);

/// PiliNara 本地 Agent 桥接服务：
/// 同时提供 REST / OpenAPI 接口与 MCP (JSON-RPC 2.0) 端点，供 DSH-Go 及其他本地 Agent 调用。
class AgentBridgeServer {
  AgentBridgeServer({
    required this.token,
    this.port = 19876,
    this.allowWriteActions = false,
    this.onLog,
  });

  final String token;
  final int port;
  bool allowWriteActions;
  final BridgeLogCallback? onLog;

  HttpServer? _server;

  bool get isRunning => _server != null;
  int? get boundPort => _server?.port;

  Future<void> start() async {
    if (_server != null) return;
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, port);
    _server!.listen(_handleRequest, onError: (_) {});
  }

  Future<void> stop() async {
    await _server?.close(force: true);
    _server = null;
  }

  Future<void> _handleRequest(HttpRequest req) async {
    final res = req.response;
    res.headers.contentType = ContentType.json;
    res.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
    final path = req.uri.path;
    try {
      // Native clients have no browser origin. Do not opt into cross-origin access.
      if (req.headers['origin'] != null ||
          req.headers['sec-fetch-site'] != null ||
          req.headers[HttpHeaders.hostHeader]?.singleOrNull !=
              '127.0.0.1:${_server?.port}') {
        await _sendJson(res, HttpStatus.forbidden, {
          'ok': false,
          'error': 'Local clients only',
        });
        onLog?.call(req.method, path, HttpStatus.forbidden);
        return;
      }
      if (req.method == 'GET' && path == '/health') {
        await _sendJson(res, HttpStatus.ok, {
          'ok': true,
          'service': 'pilinara-agent-bridge',
          'port': _server!.port,
        });
        onLog?.call(req.method, path, HttpStatus.ok);
        return;
      }

      if (req.method == 'GET' && path == '/openapi.json') {
        await _sendJson(res, HttpStatus.ok, bridgeOpenApi(_server!.port));
        onLog?.call(req.method, path, HttpStatus.ok);
        return;
      }

      final authHeader =
          req.headers[HttpHeaders.authorizationHeader]?.singleOrNull;
      if (token.isEmpty || authHeader != 'Bearer $token') {
        await _sendJson(res, HttpStatus.unauthorized, {
          'ok': false,
          'error': 'Unauthorized: invalid or missing Bearer token',
        });
        onLog?.call(req.method, path, HttpStatus.unauthorized);
        return;
      }

      if (req.method == 'POST' &&
          req.headers.contentType?.mimeType != 'application/json') {
        await _sendJson(res, HttpStatus.unsupportedMediaType, {
          'ok': false,
          'error': 'Expected application/json',
        });
        onLog?.call(req.method, path, HttpStatus.unsupportedMediaType);
        return;
      }
      if (path == '/mcp' && req.method == 'POST') {
        final body = await _readJsonBody(req);
        final rpcResult = await _handleMcpRpc(body);
        await _sendJson(res, HttpStatus.ok, rpcResult);
        onLog?.call(req.method, path, HttpStatus.ok);
        return;
      }

      final result = await _dispatchRest(
        req.method,
        path,
        req.uri.queryParameters,
        req,
      );
      await _sendJson(res, result.statusCode, result.body);
      onLog?.call(req.method, path, result.statusCode);
    } on _InvalidInput catch (e) {
      await _sendJson(res, e.status, {'ok': false, 'error': e.message});
      onLog?.call(req.method, path, e.status);
    } catch (_) {
      await _sendJson(res, HttpStatus.internalServerError, {
        'ok': false,
        'error': 'Bridge request failed',
      });
      onLog?.call(req.method, path, HttpStatus.internalServerError);
    }
  }

  Future<_RestResult> _dispatchRest(
    String method,
    String path,
    Map<String, String> q,
    HttpRequest? req,
  ) async {
    switch ('$method $path') {
      case 'GET /api/v1/auth/status':
        return _RestResult.ok({
          'logged_in': Accounts.main.isLogin,
          'mid': Accounts.main.mid,
          'allow_write_actions': allowWriteActions,
        });

      case 'GET /api/v1/member/followings':
        return _memberFollowings(q);

      case 'GET /api/v1/member/dynamics':
        return _memberDynamics(q);

      case 'GET /api/v1/dynamic/reaction':
        final id = q['id'] ?? '';
        if (id.isEmpty)
          return _RestResult.badRequest('Missing required query param: id');
        final res = await Request().get(
          Api.dynReaction,
          queryParameters: {
            'id': id,
            if ((q['offset'] ?? '').isNotEmpty) 'offset': q['offset'],
            'web_location': '333.1369',
          },
        );
        return _wrapBiliResponse(res.data);

      case 'GET /api/v1/dynamic/detail':
        final id = q['id'] ?? '';
        if (id.isEmpty)
          return _RestResult.badRequest('Missing required query param: id');
        final res = await Request().get(
          Api.dynamicDetail,
          queryParameters: {
            'id': id,
            'timezone_offset': -480,
            'features': 'itemOpusStyle',
          },
        );
        return _wrapBiliResponse(res.data);

      case 'GET /api/v1/msg/unread':
        final res = await Request().get(Api.msgFeedUnread);
        return _wrapBiliResponse(res.data);

      case 'GET /api/v1/msg/like':
        final res = await Request().get(
          Api.msgFeedLike,
          queryParameters: {
            if ((q['id'] ?? '').isNotEmpty) 'id': q['id'],
            if ((q['like_time'] ?? '').isNotEmpty) 'like_time': q['like_time'],
            'platform': 'web',
            'mobi_app': 'web',
            'build': 0,
            'web_location': '333.40164',
          },
        );
        return _wrapBiliResponse(res.data);

      case 'GET /api/v1/msg/like_detail':
        final cardId = q['card_id'] ?? '';
        if (cardId.isEmpty)
          return _RestResult.badRequest(
            'Missing required query param: card_id',
          );
        final res = await Request().get(
          Api.msgLikeDetail,
          queryParameters: {
            'card_id': cardId,
            'pn': int.tryParse(q['pn'] ?? '1') ?? 1,
            'last_mid': q['last_mid'] ?? '0',
            'platform': 'web',
            'mobi_app': 'web',
            'build': 0,
            'web_location': '333.40164',
          },
        );
        return _wrapBiliResponse(res.data);

      case 'GET /api/v1/search':
        final keyword = q['keyword'] ?? '';
        if (keyword.isEmpty)
          return _RestResult.badRequest(
            'Missing required query param: keyword',
          );
        final signed = await WbiSign.makSign({
          'keyword': keyword,
          'search_type': q['type'] ?? 'video',
          'page': int.tryParse(q['page'] ?? '1') ?? 1,
        });
        final res = await Request().get(
          Api.searchByType,
          queryParameters: signed,
        );
        return _wrapBiliResponse(res.data);

      case 'GET /api/v1/video/info':
        final bvid = q['bvid'] ?? '';
        if (bvid.isEmpty)
          return _RestResult.badRequest('Missing required query param: bvid');
        final res = await Request().get(
          Api.videoIntro,
          queryParameters: await WbiSign.makSign({'bvid': bvid}),
        );
        return _wrapBiliResponse(res.data);

      case 'GET /api/v1/reply/list':
        final oid = q['oid'] ?? '';
        if (oid.isEmpty)
          return _RestResult.badRequest('Missing required query param: oid');
        final res = await Request().get(
          '${Api.replyList}/main',
          queryParameters: {
            'oid': oid,
            'type': int.tryParse(q['type'] ?? '1') ?? 1,
            'mode': int.tryParse(q['mode'] ?? '3') ?? 3,
            'pagination_str': jsonEncode({'offset': q['offset'] ?? ''}),
          },
        );
        return _wrapBiliResponse(res.data);

      case 'POST /api/v1/dynamic/thumb':
        final body = req != null
            ? await _readJsonBody(req)
            : <String, dynamic>{};
        return _handleDynamicThumb(body);

      case 'POST /api/v1/app/navigate':
        final body = req != null
            ? await _readJsonBody(req)
            : <String, dynamic>{};
        return _handleNavigate(body);

      default:
        return const _RestResult(HttpStatus.notFound, {
          'ok': false,
          'error': 'Route not found',
        });
    }
  }

  Future<_RestResult> _handleDynamicThumb(Map<String, dynamic> body) async {
    if (!allowWriteActions) {
      return const _RestResult(HttpStatus.forbidden, {
        'ok': false,
        'error': 'Write actions are disabled in PiliNara Agent Bridge settings',
      });
    }
    if (body['confirm'] != true) {
      return const _RestResult(HttpStatus.badRequest, {
        'ok': false,
        'error': 'Write action requires confirm=true',
      });
    }
    final dynId = body['dyn_id_str'];
    final up = body['up'] ?? 1;
    if (dynId is! String ||
        !RegExp(r'^[1-9][0-9]*$').hasMatch(dynId) ||
        up is! int ||
        (up != 1 && up != 2)) {
      return _RestResult.badRequest('Expected dyn_id_str and up=1 or 2');
    }
    final res = await Request().post(
      Api.thumbDynamic,
      queryParameters: {'csrf': Accounts.main.csrf},
      data: {'dyn_id_str': dynId, 'up': up},
    );
    return _wrapBiliResponse(res.data);
  }

  bool get _canNavigate =>
      isRunning &&
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed &&
      Get.key.currentState?.mounted == true;

  Future<_RestResult> _handleNavigate(Map<String, dynamic> body) async {
    const unavailable = _RestResult(HttpStatus.conflict, {
      'ok': false,
      'error': 'Open PiliNara in the foreground first',
    });
    const missing = _RestResult(HttpStatus.badGateway, {
      'ok': false,
      'error': 'Unable to resolve navigation data',
    });
    final target = body['target'];
    final id = body['id'];
    if (id is! String || id.isEmpty || id.length > 32)
      return _RestResult.badRequest('Invalid id');
    if (!_canNavigate) return unavailable;
    final numeric = RegExp(r'^[1-9][0-9]*$').hasMatch(id);
    if (target == 'dynamic' && numeric) {
      final item = (await DynamicsHttp.dynamicDetail(id: id)).dataOrNull;
      if (item == null) return missing;
      if (!_canNavigate) return unavailable;
      await PageUtils.pushDynDetail(item, isPush: true);
    } else if (target == 'video' && IdUtils.bvRegexExact.hasMatch(id)) {
      final page = await SearchHttp.ab2cWithDimension(bvid: id);
      final cid = page?.cid;
      if (cid == null) return missing;
      if (!_canNavigate) return unavailable;
      // A route future completes when the user leaves the page.
      unawaited(
        PageUtils.toVideoPage(bvid: id, cid: cid, dimension: page?.dimension),
      );
    } else if (target == 'member' && numeric && int.tryParse(id) != null) {
      unawaited(PageUtils.toDupNamed<void>('/member', parameters: {'mid': id}));
    } else {
      return _RestResult.badRequest('Unsupported target or invalid id');
    }
    return _RestResult.ok({'accepted': true, 'target': target, 'id': id});
  }

  int _boundedInt(String? raw, int fallback, int min, int max) {
    final value = int.tryParse(raw ?? '') ?? fallback;
    if (value < min) return min;
    if (value > max) return max;
    return value;
  }

  Future<_RestResult> _memberFollowings(Map<String, String> q) async {
    final mid = int.tryParse(q['mid'] ?? '');
    if (mid == null || mid <= 0) {
      return _RestResult.badRequest('Missing or invalid mid');
    }
    final res = await Request().get(
      Api.followings,
      queryParameters: {
        'vmid': mid,
        'pn': _boundedInt(q['pn'], 1, 1, 100),
        'ps': _boundedInt(q['ps'], 50, 1, 50),
        'order': q['order'] == 'asc' ? 'asc' : 'desc',
        'order_type': q['order_type'] == 'attention' ? 'attention' : '',
      },
    );
    return _wrapBiliResponse(res.data);
  }

  Future<_RestResult> _memberDynamics(Map<String, String> q) async {
    final mid = int.tryParse(q['mid'] ?? '');
    if (mid == null || mid <= 0) {
      return _RestResult.badRequest('Missing or invalid mid');
    }
    final params = await WbiSign.makSign({
      'offset': q['offset'] ?? '',
      'host_mid': mid,
      'timezone_offset': '-480',
      'features': Constants.dynFeatures,
      'platform': 'web',
      'web_location': '333.1387',
      'dm_img_list': '[]',
      'dm_img_str': Utils.base64EncodeRandomString(16, 64),
      'dm_cover_img_str': Utils.base64EncodeRandomString(32, 128),
      'dm_img_inter': '{"ds":[],"wh":[0,0,0],"of":[0,0,0]}',
      'x-bili-device-req-json':
          '{"platform":"web","device":"pc","spmid":"333.1387"}',
    });
    final res = await Request().get(
      Api.memberDynamic,
      queryParameters: params,
      options: Options(
        headers: {
          'user-agent': BrowserUa.pc,
          'origin': 'https://space.bilibili.com',
          'referer': 'https://space.bilibili.com/$mid/dynamic',
        },
      ),
    );
    return _wrapBiliResponse(res.data);
  }

  Future<Map<String, dynamic>> _handleMcpRpc(Map<String, dynamic> rpc) async {
    final id = rpc['id'];
    final method = rpc['method']?.toString() ?? '';
    final rawParams = rpc['params'];
    if (rpc['jsonrpc'] != '2.0' ||
        method.isEmpty ||
        (rawParams != null && rawParams is! Map<String, dynamic>)) {
      return {
        'jsonrpc': '2.0',
        'id': id,
        'error': {'code': -32600, 'message': 'Invalid Request'},
      };
    }
    final Map<String, dynamic> params = rawParams ?? <String, dynamic>{};

    if (method == 'initialize') {
      return {
        'jsonrpc': '2.0',
        'id': id,
        'result': {
          'protocolVersion': '2024-11-05',
          'serverInfo': {'name': 'pilinara-agent-bridge', 'version': '1.0.0'},
          'capabilities': {'tools': {}},
        },
      };
    }

    if (method == 'tools/list') {
      return {
        'jsonrpc': '2.0',
        'id': id,
        'result': {'tools': bridgeMcpTools()},
      };
    }

    if (method == 'tools/call') {
      final toolName = params['name']?.toString() ?? '';
      final rawArgs = params['arguments'];
      if (rawArgs != null && rawArgs is! Map<String, dynamic>) {
        return {
          'jsonrpc': '2.0',
          'id': id,
          'error': {'code': -32602, 'message': 'Invalid params'},
        };
      }
      final Map<String, dynamic> args = rawArgs ?? <String, dynamic>{};
      final res = await _callMcpTool(toolName, args);
      return {
        'jsonrpc': '2.0',
        'id': id,
        'result': {
          'content': [
            {'type': 'text', 'text': jsonEncode(res.body)},
          ],
          'isError': res.statusCode >= 400 || res.body['ok'] == false,
        },
      };
    }

    return {
      'jsonrpc': '2.0',
      'id': id,
      'error': {'code': -32601, 'message': 'Method not found: $method'},
    };
  }

  Future<_RestResult> _callMcpTool(
    String name,
    Map<String, dynamic> args,
  ) async {
    final strArgs = args.map((k, v) => MapEntry(k, v?.toString() ?? ''));
    switch (name) {
      case 'bili_member_followings':
        return _dispatchRest('GET', '/api/v1/member/followings', strArgs, null);
      case 'bili_member_dynamics':
        return _dispatchRest('GET', '/api/v1/member/dynamics', strArgs, null);
      case 'bili_dynamic_reaction':
        return _dispatchRest('GET', '/api/v1/dynamic/reaction', strArgs, null);
      case 'bili_dynamic_detail':
        return _dispatchRest('GET', '/api/v1/dynamic/detail', strArgs, null);
      case 'bili_msg_likes':
        return _dispatchRest('GET', '/api/v1/msg/like', strArgs, null);
      case 'bili_msg_like_detail':
        return _dispatchRest('GET', '/api/v1/msg/like_detail', strArgs, null);
      case 'bili_msg_unread':
        return _dispatchRest('GET', '/api/v1/msg/unread', strArgs, null);
      case 'bili_search':
        return _dispatchRest('GET', '/api/v1/search', strArgs, null);
      case 'bili_video_info':
        return _dispatchRest('GET', '/api/v1/video/info', strArgs, null);
      case 'bili_reply_list':
        return _dispatchRest('GET', '/api/v1/reply/list', strArgs, null);
      case 'bili_dynamic_thumb':
        return _handleDynamicThumb(args);
      case 'bili_open_in_app':
        return _handleNavigate(args);
      default:
        return _RestResult.badRequest('Unknown MCP tool: $name');
    }
  }

  _RestResult _wrapBiliResponse(dynamic raw) {
    if (raw is Map<String, dynamic>) {
      final code = raw['code'] ?? -1;
      return _RestResult(HttpStatus.ok, {
        'ok': code == 0,
        'code': code,
        'message': raw['message'] ?? '',
        'data': raw['data'],
      });
    }
    return _RestResult.ok({'ok': true, 'data': raw});
  }

  Future<Map<String, dynamic>> _readJsonBody(HttpRequest req) async {
    const limit = 64 * 1024;
    const large = _InvalidInput(413, 'JSON exceeds 64 KiB');
    if (req.contentLength > limit) throw large;
    final bytes = BytesBuilder(copy: false);
    try {
      await for (final chunk in req.timeout(const Duration(seconds: 10))) {
        if (bytes.length + chunk.length > limit) throw large;
        bytes.add(chunk);
      }
      final value = jsonDecode(utf8.decode(bytes.takeBytes()));
      if (value is Map<String, dynamic>) return value;
    } on TimeoutException {
      throw const _InvalidInput(408, 'Request timed out');
    } on FormatException {
      throw const _InvalidInput(400, 'Invalid JSON');
    }
    throw const _InvalidInput(400, 'Expected a JSON object');
  }

  Future<void> _sendJson(
    HttpResponse res,
    int status,
    Map<String, dynamic> body,
  ) async {
    res.statusCode = status;
    res.write(jsonEncode(body));
    await res.close();
  }
}

class _RestResult {
  const _RestResult(this.statusCode, this.body);
  final int statusCode;
  final Map<String, dynamic> body;

  factory _RestResult.ok(Map<String, dynamic> data) =>
      _RestResult(HttpStatus.ok, {'ok': true, ...data});

  factory _RestResult.badRequest(String msg) =>
      _RestResult(HttpStatus.badRequest, {'ok': false, 'error': msg});
}

class _InvalidInput implements Exception {
  const _InvalidInput(this.status, this.message);
  final int status;
  final String message;
}
