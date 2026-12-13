import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:PiliPlus/services/agent_bridge/agent_bridge_server.dart';
import 'package:PiliPlus/utils/storage.dart';
import 'package:PiliPlus/utils/storage_key.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:get/get.dart';

class BridgeCallLog {
  BridgeCallLog({
    required this.time,
    required this.method,
    required this.path,
    required this.status,
  });

  final DateTime time;
  final String method;
  final String path;
  final int status;
}

class AgentBridgeController extends GetxController with WidgetsBindingObserver {
  static const _channel = MethodChannel('PiliNara');
  static const _timeout = Duration(seconds: 5);
  final isRunning = false.obs;
  final busy = false.obs;
  final problem = ''.obs;
  final allowWriteActions = false.obs;
  final port = 19876.obs;
  final token = ''.obs;
  final logs = <BridgeCallLog>[].obs;
  AgentBridgeServer? _server;
  bool _restorePending = false;
  bool _closed = false;

  // Called once from main, after the first frame. Only expose a saved token.
  Future<void> restoreWhenVisible() async {
    if (_closed) return;
    WidgetsBinding.instance.addObserver(this);
    await _run(() async {
      final box = GStorage.setting;
      final saved = box.get(SettingBoxKey.agentBridgeToken);
      if (saved is String && RegExp(r'^[a-zA-Z0-9]{32}$').hasMatch(saved)) {
        token.value = saved;
        allowWriteActions.value =
            box.get(SettingBoxKey.agentBridgeAllowWrite) == true;
        _restorePending = box.get(SettingBoxKey.agentBridgeRunning) == true;
      } else {
        await _newPairing();
      }
    }, '无法读取或保存配对信息，请检查存储后重试');
    _restoreIfReady();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _restoreIfReady();
  }

  void _restoreIfReady() {
    if (_closed ||
        !_restorePending ||
        busy.value ||
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed)
      return;
    _restorePending = false;
    unawaited(toggleServer(true));
  }

  Future<void> _run(Future<void> Function() action, String failure) async {
    if (_closed || busy.value) return;
    busy.value = true;
    problem.value = '';
    try {
      await action();
    } on SocketException {
      problem.value = '无法监听本机端口，请检查端口是否已被占用。';
    } on PlatformException {
      problem.value = '系统服务请求失败，请在前台重试。';
    } on MissingPluginException {
      problem.value = 'Android 桥接通道未就绪，请重新打开 App。';
    } on TimeoutException {
      problem.value = '系统服务响应超时，请在前台重试。';
    } catch (_) {
      problem.value = failure;
    } finally {
      busy.value = false;
    }
  }

  Future<void> toggleServer(bool enable) async {
    if (_closed || busy.value) return;
    _restorePending = false;
    await _run(() async {
      if (!enable) {
        try {
          await _stop();
        } finally {
          await GStorage.setting.put(SettingBoxKey.agentBridgeRunning, false);
        }
        return;
      }
      if (isRunning.value) return;
      if (token.value.isEmpty ||
          WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
        problem.value = '请在前台完成配对初始化后重试。';
        return;
      }
      final server = AgentBridgeServer(
        token: token.value,
        port: port.value,
        // A pending start must never grant write access.
        allowWriteActions: false,
        onLog: (method, path, status) {
          if (_closed) return;
          logs.insert(
            0,
            BridgeCallLog(
              time: DateTime.now(),
              method: method,
              path: path,
              status: status,
            ),
          );
          if (logs.length > 50) logs.removeLast();
        },
      );
      var started = false;
      var requested = false;
      try {
        await server.start();
        if (_closed) return;
        if (Platform.isAndroid) {
          requested = true;
          await _channel
              .invokeMethod<void>('startBridgeService', {'port': port.value})
              .timeout(_timeout);
        }
        if (_closed) return;
        await GStorage.setting.put(SettingBoxKey.agentBridgeRunning, true);
        if (_closed) return;
        server.allowWriteActions = allowWriteActions.value;
        _server = server;
        started = true;
        isRunning.value = true;
      } finally {
        if (!started) {
          try {
            await server.stop();
          } finally {
            if (requested) await _stopNative();
          }
        }
      }
    }, enable ? '启动未完成，请检查存储并重试。' : '停止或保存失败，请核对开关并重试，重启后可能恢复。');
  }

  Future<void> _stopNative() async {
    if (Platform.isAndroid) {
      await _channel.invokeMethod<void>('stopBridgeService').timeout(_timeout);
    }
  }

  Future<void> _stop() async {
    final server = _server;
    if (server == null) return;
    server.allowWriteActions = false;
    await server.stop();
    _server = null;
    isRunning.value = false;
    await _stopNative();
  }

  Future<void> setAllowWriteActions(bool value) async {
    await _run(() async {
      if (!value) {
        _server?.allowWriteActions = false;
        allowWriteActions.value = false;
      }
      await GStorage.setting.put(SettingBoxKey.agentBridgeAllowWrite, value);
      if (_closed) return;
      allowWriteActions.value = value;
      _server?.allowWriteActions = value;
    }, '写权限保存失败，重启后可能恢复旧值，请重试。');
  }

  Future<void> regenerateToken() async {
    if (busy.value || isRunning.value) return;
    _restorePending = false;
    await _run(_newPairing, '配对信息保存失败，请检查存储后重试。');
  }

  Future<void> _newPairing() async {
    const chars =
        'abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789';
    final rand = Random.secure();
    final next = List.generate(
      32,
      (_) => chars[rand.nextInt(chars.length)],
    ).join();
    await GStorage.setting.putAll({
      SettingBoxKey.agentBridgeToken: next,
      SettingBoxKey.agentBridgeRunning: false,
      SettingBoxKey.agentBridgeAllowWrite: false,
    });
    token.value = next;
    allowWriteActions.value = false;
  }

  Future<void> resetAllData() async {
    if (busy.value || _closed) throw StateError('Bridge is busy');
    _restorePending = false;
    busy.value = true;
    try {
      await _stop();
      allowWriteActions.value = false;
      token.value = '';
      logs.clear();
      await GStorage.clear();
      await _newPairing();
      problem.value = '';
    } finally {
      busy.value = false;
    }
  }

  @override
  void onClose() {
    _closed = true;
    WidgetsBinding.instance.removeObserver(this);
    unawaited(
      _stop().catchError((Object _) {
        debugPrint('PiliNara bridge cleanup failed');
      }),
    );
    super.onClose();
  }
}
