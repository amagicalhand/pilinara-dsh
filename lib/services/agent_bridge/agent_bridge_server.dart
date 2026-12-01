import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:PiliPlus/http/api.dart';
import 'package:PiliPlus/http/init.dart';
import 'package:PiliPlus/utils/accounts.dart';
import 'package:PiliPlus/utils/wbi_sign.dart';
import 'package:get/get.dart';

typedef BridgeLogCallback = void Function(String method, String path, int status);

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
    res.headers.set('Access-Control-Allow-Origin', 'http://127.0.0.1');
    res.headers.set('Access-Control-Allow-Headers', 'Authorization, Content-Type');

    if (req.method == 'OPTIONS') {
      res.statusCode = HttpStatus.noContent;
      await res.close();
      return;
    }

    final path = req.uri.path;
    try {
      if (path == '/health') {
        await _sendJson(res, HttpStatus.ok, {
          'ok': true,
          'service': 'pilinara-agent-bridge',
          'port': port,
          'logged_in': Accounts.main.isLogin,
          'mid': Accounts.main.mid,
          'allow_write_actions': allowWriteActions,
        });
        onLog?.call(req.method, path, HttpStatus.ok);
        return;
      }

      if (path == '/openapi.json') {
        await _sendJson(res, HttpStatus.ok, _buildOpenApiSpec());
        onLog?.call(req.method, path, HttpStatus.ok);
        return;
      }

      final authHeader = req.headers.value(HttpHeaders.authorizationHeader) ?? '';
      if (authHeader != 'Bearer $token') {
        await _sendJson(res, HttpStatus.unauthorized, {
          'ok': false,
          'error': 'Unauthorized: invalid or missing Bearer token',
        });
        onLog?.call(req.method, path, HttpStatus.unauthorized);
        return;
      }

      if (path == '/mcp' && req.method == 'POST') {
        final body = await _readJsonBody(req);
        final rpcResult = await _handleMcpRpc(body);
        await _sendJson(res, HttpStatus.ok, rpcResult);
        onLog?.call(req.method, path, HttpStatus.ok);
        return;
      }

      final result = await _dispatchRest(req.method, path, req.uri.queryParameters, req);
      await _sendJson(res, result.statusCode, result.body);
      onLog?.call(req.method, path, result.statusCode);
    } catch (e) {
      await _sendJson(res, HttpStatus.internalServerError, {
        'ok': false,
        'error': e.toString(),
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
        });

      case 'GET /api/v1/dynamic/reaction':
        final id = q['id'] ?? '';
        if (id.isEmpty) return _RestResult.badRequest('Missing required query param: id');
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
        if (id.isEmpty) return _RestResult.badRequest('Missing required query param: id');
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
        if (cardId.isEmpty) return _RestResult.badRequest('Missing required query param: card_id');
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
        if (keyword.isEmpty) return _RestResult.badRequest('Missing required query param: keyword');
        final signed = await WbiSign.makSign({
          'keyword': keyword,
          'search_type': q['type'] ?? 'video',
          'page': int.tryParse(q['page'] ?? '1') ?? 1,
        });
        final res = await Request().get(Api.searchByType, queryParameters: signed);
        return _wrapBiliResponse(res.data);

      case 'GET /api/v1/video/info':
        final bvid = q['bvid'] ?? '';
        if (bvid.isEmpty) return _RestResult.badRequest('Missing required query param: bvid');
        final res = await Request().get(Api.videoIntro, queryParameters: {'bvid': bvid});
        return _wrapBiliResponse(res.data);

      case 'GET /api/v1/reply/list':
        final oid = q['oid'] ?? '';
        if (oid.isEmpty) return _RestResult.badRequest('Missing required query param: oid');
        final res = await Request().get(
          '${Api.replyList}/main',
          queryParameters: {
            'oid': oid,
            'type': int.tryParse(q['type'] ?? '1') ?? 1,
            'mode': int.tryParse(q['mode'] ?? '3') ?? 3,
            'pagination_str': '{"offset":"${(q['offset'] ?? '').replaceAll('"', '\\"')}"}',
          },
        );
        return _wrapBiliResponse(res.data);

      case 'POST /api/v1/dynamic/thumb':
        final body = req != null ? await _readJsonBody(req) : <String, dynamic>{};
        return _handleDynamicThumb(body);

      case 'POST /api/v1/app/navigate':
        final body = req != null ? await _readJsonBody(req) : <String, dynamic>{};
        return _handleNavigate(body);

      default:
        return const _RestResult(HttpStatus.notFound, {'ok': false, 'error': 'Route not found'});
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
    final dynId = (body['dyn_id_str'] ?? '').toString();
    final up = body['up'] ?? 1;
    if (dynId.isEmpty) return _RestResult.badRequest('Missing dyn_id_str');
    final res = await Request().post(
      Api.thumbDynamic,
      queryParameters: {'csrf': Accounts.main.csrf},
      data: {'dyn_id_str': dynId, 'up': up},
    );
    return _wrapBiliResponse(res.data);
  }

  Future<_RestResult> _handleNavigate(Map<String, dynamic> body) async {
    final target = (body['target'] ?? '').toString();
    final id = (body['id'] ?? '').toString();
    if (target == 'dynamic' && id.isNotEmpty) {
      Get.toNamed('/dynamicDetail', arguments: {'id': id});
      return _RestResult.ok({'navigated': true, 'route': '/dynamicDetail', 'id': id});
    }
    if (target == 'video' && id.isNotEmpty) {
      Get.toNamed('/videoV', arguments: {'bvid': id});
      return _RestResult.ok({'navigated': true, 'route': '/videoV', 'bvid': id});
    }
    if (target == 'member' && id.isNotEmpty) {
      Get.toNamed('/memberDynamics', arguments: {'mid': int.tryParse(id) ?? 0});
      return _RestResult.ok({'navigated': true, 'route': '/memberDynamics', 'mid': id});
    }
    return _RestResult.badRequest('Unsupported navigate target or missing id');
  }

  Future<Map<String, dynamic>> _handleMcpRpc(Map<String, dynamic> rpc) async {
    final id = rpc['id'];
    final method = rpc['method']?.toString() ?? '';
    final params = (rpc['params'] as Map?)?.cast<String, dynamic>() ?? const {};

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
        'result': {'tools': _mcpToolSchemas()},
      };
    }

    if (method == 'tools/call') {
      final toolName = params['name']?.toString() ?? '';
      final args = (params['arguments'] as Map?)?.cast<String, dynamic>() ?? const {};
      final res = await _callMcpTool(toolName, args);
      return {
        'jsonrpc': '2.0',
        'id': id,
        'result': {
          'content': [
            {'type': 'text', 'text': jsonEncode(res.body)},
          ],
          'isError': res.statusCode >= 400,
        },
      };
    }

    return {
      'jsonrpc': '2.0',
      'id': id,
      'error': {'code': -32601, 'message': 'Method not found: $method'},
    };
  }

  Future<_RestResult> _callMcpTool(String name, Map<String, dynamic> args) async {
    final strArgs = args.map((k, v) => MapEntry(k, v?.toString() ?? ''));
    switch (name) {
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

  List<Map<String, dynamic>> _mcpToolSchemas() => [
        {
          'name': 'bili_dynamic_reaction',
          'description': '查询指定动态的点赞与转发用户列表（查看谁给动态点赞了）',
          'inputSchema': {
            'type': 'object',
            'properties': {
              'id': {'type': 'string', 'description': '动态 ID'},
              'offset': {'type': 'string', 'description': '翻页游标'},
            },
            'required': ['id'],
          },
        },
        {
          'name': 'bili_msg_likes',
          'description': '获取当前登录账号收到的赞通知列表',
          'inputSchema': {
            'type': 'object',
            'properties': {
              'id': {'type': 'string'},
              'like_time': {'type': 'string'},
            },
          },
        },
        {
          'name': 'bili_msg_like_detail',
          'description': '获取某条收到赞通知的具体点赞用户列表',
          'inputSchema': {
            'type': 'object',
            'properties': {
              'card_id': {'type': 'string'},
              'pn': {'type': 'integer'},
            },
            'required': ['card_id'],
          },
        },
        {
          'name': 'bili_search',
          'description': '搜索 B 站视频、UP 主或专栏',
          'inputSchema': {
            'type': 'object',
            'properties': {
              'keyword': {'type': 'string'},
              'type': {'type': 'string'},
              'page': {'type': 'integer'},
            },
            'required': ['keyword'],
          },
        },
        {
          'name': 'bili_open_in_app',
          'description': '在手机前台唤起 PiliNara App 并跳转到指定动态、视频或 UP 主主页',
          'inputSchema': {
            'type': 'object',
            'properties': {
              'target': {'type': 'string', 'enum': ['dynamic', 'video', 'member']},
              'id': {'type': 'string'},
            },
            'required': ['target', 'id'],
          },
        },
      ];

  Map<String, dynamic> _buildOpenApiSpec() => {
        'openapi': '3.0.3',
        'info': {'title': 'PiliNara Agent Bridge API', 'version': '1.0.0'},
        'servers': [{'url': 'http://127.0.0.1:$port'}],
        'paths': {
          '/api/v1/dynamic/reaction': {'get': {'summary': '查看谁点赞/转发了动态'}},
          '/api/v1/msg/like': {'get': {'summary': '查看收到的赞通知列表'}},
          '/api/v1/msg/like_detail': {'get': {'summary': '查看单条赞通知的详细点赞用户'}},
          '/api/v1/search': {'get': {'summary': '搜索 B 站内容'}},
          '/api/v1/video/info': {'get': {'summary': '获取视频详情'}},
          '/api/v1/reply/list': {'get': {'summary': '获取评论列表'}},
          '/mcp': {'post': {'summary': 'MCP JSON-RPC 2.0 端点'}},
        },
      };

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
    final text = await utf8.decoder.bind(req).join();
    if (text.trim().isEmpty) return <String, dynamic>{};
    final decoded = jsonDecode(text);
    return decoded is Map<String, dynamic> ? decoded : <String, dynamic>{};
  }

  Future<void> _sendJson(HttpResponse res, int status, Map<String, dynamic> body) async {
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
