import 'package:PiliPlus/services/agent_bridge/agent_bridge_controller.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:get/get.dart';

class AgentBridgePage extends StatelessWidget {
  const AgentBridgePage({super.key});

  // Paste only the prompt into the shell. The secret is entered with echo off.
  static const _pairCommand =
      r'''(set +x; set -e; umask 077; d="${HOME:?}/.dsh"; mkdir -p -- "$d"; read -rsp 'PiliNara Token: ' value; echo; [[ $value =~ ^[A-Za-z0-9]{32}$ ]] || { echo 'Token 格式不正确，未写入'; exit 1; }; f=$(mktemp "$d/.pair.XXXXXXXX"); printf '%s\n' "$value" > "$f"; mv -fT -- "$f" "$d/pilinara-token"; echo '配对文件已更新')''';

  @override
  Widget build(BuildContext context) {
    final ctrl = Get.find<AgentBridgeController>();
    return Scaffold(
      appBar: AppBar(title: const Text('Agent 与 DSH-Go 桥接')),
      body: Obx(
        () => ListView(
          padding: const EdgeInsets.all(16),
          children: [
            SwitchListTile(
              title: const Text('启用本地 Agent 桥接服务'),
              subtitle: Text('监听 127.0.0.1:${ctrl.port.value}，打开 App 时恢复上次设置'),
              value: ctrl.isRunning.value,
              onChanged: ctrl.busy.value || ctrl.token.value.isEmpty
                  ? null
                  : ctrl.toggleServer,
            ),
            if (ctrl.busy.value) const LinearProgressIndicator(),
            if (ctrl.problem.value.isNotEmpty)
              ListTile(title: Text(ctrl.problem.value)),
            SwitchListTile(
              title: const Text('允许账号写操作（点赞/互动）'),
              subtitle: const Text('此选择会保存在本机，重置配对时关闭。'),
              value: ctrl.allowWriteActions.value,
              onChanged: ctrl.busy.value || ctrl.token.value.isEmpty
                  ? null
                  : ctrl.setAllowWriteActions,
            ),
            const Divider(),
            ListTile(
              title: const Text('Bearer Token'),
              subtitle: Text(
                ctrl.token.value.isEmpty ? '尚未完成配对初始化' : '仅在配对时复制，请勿发到聊天中',
              ),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    icon: const Icon(Icons.copy),
                    tooltip: '复制 Token',
                    onPressed: ctrl.busy.value || ctrl.token.value.isEmpty
                        ? null
                        : () async {
                            try {
                              await Clipboard.setData(
                                ClipboardData(text: ctrl.token.value),
                              );
                              SmartDialog.showToast('已复制，请在本机配对提示中粘贴，使用后清空剪贴板');
                            } catch (_) {
                              SmartDialog.showToast('复制失败，请稍后重试');
                            }
                          },
                  ),
                  IconButton(
                    icon: const Icon(Icons.refresh),
                    tooltip: '重置 Token',
                    onPressed: ctrl.busy.value || ctrl.isRunning.value
                        ? null
                        : ctrl.regenerateToken,
                  ),
                ],
              ),
            ),
            ListTile(
              title: const Text('复制 DSH-Go 配对命令'),
              subtitle: const Text(
                '在本机 Bash 终端运行命令，出现提示后再复制并粘贴 Token。重置后需重新配对。',
              ),
              trailing: const Icon(Icons.terminal),
              onTap: () async {
                try {
                  await Clipboard.setData(
                    const ClipboardData(text: _pairCommand),
                  );
                  SmartDialog.showToast('已复制，命令不含 Token，请在本机 Bash 终端运行');
                } catch (_) {
                  SmartDialog.showToast('复制失败，请稍后重试');
                }
              },
            ),
            const Divider(),
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 8),
              child: Text(
                '最近调用日志',
                style: TextStyle(fontWeight: FontWeight.bold),
              ),
            ),
            if (ctrl.logs.isEmpty)
              const Text('暂无调用记录', style: TextStyle(color: Colors.grey))
            else
              ...ctrl.logs.map(
                (l) => ListTile(
                  dense: true,
                  leading: Text('${l.status}'),
                  title: Text('${l.method} ${l.path}'),
                  subtitle: Text(l.time.toIso8601String()),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
