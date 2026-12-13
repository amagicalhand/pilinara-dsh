// REST and MCP share the same argument descriptions. No Flutter dependency.
class _Endpoint {
  const _Endpoint(
    this.path,
    this.operation,
    this.summary, {
    this.fields = const {},
    this.requiredKeys = const [],
    this.post = false,
    this.public = false,
    this.tool = true,
  });
  final String path, operation, summary;
  final Map<String, Map<String, dynamic>> fields;
  final List<String> requiredKeys;
  final bool post, public, tool;

  Map<String, dynamic> get schema => {
    'type': 'object',
    'properties': fields,
    if (requiredKeys.isNotEmpty) 'required': requiredKeys,
  };

  Map<String, dynamic> get operationSpec => {
    'operationId': operation,
    'summary': summary,
    if (public) 'security': <Object>[],
    if (post)
      'requestBody': {
        'required': true,
        'content': {
          'application/json': {'schema': schema},
        },
      }
    else if (fields.isNotEmpty)
      'parameters': [
        for (final field in fields.entries)
          {
            'name': field.key,
            'in': 'query',
            'required': requiredKeys.contains(field.key),
            'schema': field.value,
          },
      ],
    'responses': {
      '200': {
        'description': 'JSON 响应。业务结果见 ok 和 code，MCP 见 result 或 error。',
        'content': {
          'application/json': {
            'schema': {'type': 'object'},
          },
        },
      },
      '400': {'description': '参数或请求体错误'},
      if (!public) '401': {'description': '需要有效的桥接配对'},
      '403': {'description': '客户端不受支持或写操作已关闭'},
      if (post) ...{
        '408': {'description': '等待请求体超时'},
        '413': {'description': '请求体超过 64 KiB'},
        '415': {'description': '需要 application/json'},
      },
      if (operation == 'bili_open_in_app') ...{
        '409': {'description': 'App 未在前台或路由未就绪'},
        '502': {'description': '未能取得跳转所需数据'},
      },
      '500': {'description': '桥接处理失败'},
    },
  };
}

const _text = {'type': 'string'};
const _id = {'type': 'string', 'minLength': 1};
const _page = {'type': 'integer', 'default': 1};
const _routes = [
  _Endpoint('/health', 'health', '本地服务状态', public: true, tool: false),
  _Endpoint('/openapi.json', 'openapi', '接口描述', public: true, tool: false),
  _Endpoint('/api/v1/auth/status', 'authStatus', '账号与写权限状态', tool: false),
  _Endpoint(
    '/api/v1/member/followings',
    'bili_member_followings',
    '读取指定 UID 的公开关注列表（分页）',
    fields: {
      'mid': _id,
      'pn': _page,
      'ps': {'type': 'integer', 'default': 50, 'minimum': 1, 'maximum': 50},
      'order': {'type': 'string', 'enum': ['desc', 'asc'], 'default': 'desc'},
      'order_type': {'type': 'string', 'enum': ['', 'attention'], 'default': ''},
    },
    requiredKeys: ['mid'],
  ),
  _Endpoint(
    '/api/v1/member/dynamics',
    'bili_member_dynamics',
    '读取指定 UID 的公开动态（offset 翻页）',
    fields: {'mid': _id, 'offset': _text},
    requiredKeys: ['mid'],
  ),
  _Endpoint(
    '/api/v1/dynamic/reaction',
    'bili_dynamic_reaction',
    '查看动态点赞和转发',
    fields: {'id': _id, 'offset': _text},
    requiredKeys: ['id'],
  ),
  _Endpoint(
    '/api/v1/dynamic/detail',
    'bili_dynamic_detail',
    '动态详情',
    fields: {'id': _id},
    requiredKeys: ['id'],
  ),
  _Endpoint('/api/v1/msg/unread', 'bili_msg_unread', '未读通知数'),
  _Endpoint(
    '/api/v1/msg/like',
    'bili_msg_likes',
    '收到的赞',
    fields: {'id': _text, 'like_time': _text},
  ),
  _Endpoint(
    '/api/v1/msg/like_detail',
    'bili_msg_like_detail',
    '单条赞通知详情',
    fields: {
      'card_id': _id,
      'pn': _page,
      'last_mid': {'type': 'integer', 'default': 0},
    },
    requiredKeys: ['card_id'],
  ),
  _Endpoint(
    '/api/v1/search',
    'bili_search',
    '搜索内容',
    fields: {
      'keyword': _id,
      'type': {'type': 'string', 'default': 'video'},
      'page': _page,
    },
    requiredKeys: ['keyword'],
  ),
  _Endpoint(
    '/api/v1/video/info',
    'bili_video_info',
    '视频详情',
    fields: {'bvid': _id},
    requiredKeys: ['bvid'],
  ),
  _Endpoint(
    '/api/v1/reply/list',
    'bili_reply_list',
    '评论列表',
    fields: {
      'oid': _id,
      'type': {'type': 'integer', 'default': 1},
      'mode': {'type': 'integer', 'default': 3},
      'offset': _text,
    },
    requiredKeys: ['oid'],
  ),
  _Endpoint(
    '/api/v1/dynamic/thumb',
    'bili_dynamic_thumb',
    '点赞或取消点赞。需要应用允许写操作和明确确认',
    post: true,
    fields: {
      'dyn_id_str': {'type': 'string', 'pattern': r'^[1-9][0-9]*$'},
      'up': {
        'type': 'integer',
        'enum': [1, 2],
        'default': 1,
        'description': '1 点赞，2 取消',
      },
      'confirm': {
        'type': 'boolean',
        'enum': [true],
      },
    },
    requiredKeys: ['dyn_id_str', 'confirm'],
  ),
  _Endpoint(
    '/api/v1/app/navigate',
    'bili_open_in_app',
    '在前台请求跳转，accepted 仅表示已提交',
    post: true,
    fields: {
      'target': {
        'type': 'string',
        'enum': ['dynamic', 'video', 'member'],
      },
      'id': {
        'type': 'string',
        'minLength': 1,
        'description': '动态 ID、BV 号或用户 ID',
      },
    },
    requiredKeys: ['target', 'id'],
  ),
  _Endpoint(
    '/mcp',
    'mcp',
    'MCP JSON-RPC 2.0',
    post: true,
    tool: false,
    fields: {
      'jsonrpc': {
        'type': 'string',
        'enum': ['2.0'],
      },
      'method': _id,
      'id': {},
      'params': {'type': 'object'},
    },
    requiredKeys: ['jsonrpc', 'method'],
  ),
];

List<Map<String, dynamic>> bridgeMcpTools() => [
  for (final route in _routes)
    if (route.tool)
      {
        'name': route.operation,
        'description': route.summary,
        'inputSchema': route.schema,
      },
];

Map<String, dynamic> bridgeOpenApi(int port) => {
  'openapi': '3.0.3',
  'info': {'title': 'PiliNara Agent Bridge API', 'version': '1.0.1'},
  'servers': [
    {'url': 'http://127.0.0.1:$port'},
  ],
  'components': {
    'securitySchemes': {
      'bridgeBearer': {'type': 'http', 'scheme': 'bearer'},
    },
  },
  'security': [
    {'bridgeBearer': <String>[]},
  ],
  'paths': {
    for (final route in _routes)
      route.path: {(route.post ? 'post' : 'get'): route.operationSpec},
  },
};
