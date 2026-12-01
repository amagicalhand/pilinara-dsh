import 'dart:math';

import 'package:PiliPlus/services/agent_bridge/agent_bridge_server.dart';
import 'package:flutter/services.dart';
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

class AgentBridgeController extends GetxController {
  static const _channel = MethodChannel('PiliNara');

  final RxBool isRunning = false.obs;
  final RxBool allowWriteActions = false.obs;
  final RxInt port = 19876.obs;
  final RxString token = ''.obs;
  final RxList<BridgeCallLog> logs = <BridgeCallLog>[].obs;

  AgentBridgeServer? _server;

  @override
  void onInit() {
    super.onInit();
    token.value = _generateToken();
  }

  Future<void> toggleServer(bool enable) async {
    if (enable) {
      _server = AgentBridgeServer(
        token: token.value,
        port: port.value,
        allowWriteActions: allowWriteActions.value,
        onLog: (method, path, status) {
          logs.insert(
            0,
            BridgeCallLog(time: DateTime.now(), method: method, path: path, status: status),
          );
          if (logs.length > 50) logs.removeLast();
        },
      );
      await _server!.start();
      try {
        await _channel.invokeMethod('startBridgeService', {'port': port.value});
      } catch (_) {}
      isRunning.value = true;
    } else {
      await _server?.stop();
      _server = null;
      try {
        await _channel.invokeMethod('stopBridgeService');
      } catch (_) {}
      isRunning.value = false;
    }
  }

  void setAllowWriteActions(bool value) {
    allowWriteActions.value = value;
    _server?.allowWriteActions = value;
  }

  void regenerateToken() {
    token.value = _generateToken();
  }

  String _generateToken() {
    const chars = 'abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789';
    final rand = Random.secure();
    return List.generate(32, (_) => chars[rand.nextInt(chars.length)]).join();
  }

  @override
  void onClose() {
    _server?.stop();
    super.onClose();
  }
}
