import 'package:PiliPlus/services/agent_bridge/agent_bridge_controller.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';

class AgentBridgePage extends StatelessWidget {
  const AgentBridgePage({super.key});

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
              subtitle: Text('监听 127.0.0.1:${ctrl.port.value} (REST + MCP)'),
              value: ctrl.isRunning.value,
              onChanged: ctrl.toggleServer,
            ),
            SwitchListTile(
              title: const Text('允许写操作（点赞/互动）'),
              subtitle: const Text('关闭时仅允许只读查询，保护账号安全'),
              value: ctrl.allowWriteActions.value,
              onChanged: ctrl.setAllowWriteActions,
            ),
            const Divider(),
            ListTile(
              title: const Text('Bearer Token'),
              subtitle: SelectableText(ctrl.token.value),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    icon: const Icon(Icons.copy),
                    tooltip: '复制 Token',
                    onPressed: () {
                      Clipboard.setData(ClipboardData(text: ctrl.token.value));
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(content: Text('Bearer Token 已复制到剪贴板')),
                      );
                    },
                  ),
                  IconButton(
                    icon: const Icon(Icons.refresh),
                    tooltip: '重置 Token',
                    onPressed: ctrl.isRunning.value ? null : ctrl.regenerateToken,
                  ),
                ],
              ),
            ),
            ListTile(
              title: const Text('复制 DSH-Go 环境变量配置'),
              subtitle: Text('PILINARA_BRIDGE_TOKEN=${ctrl.token.value}'),
              trailing: const Icon(Icons.terminal),
              onTap: () {
                final envLine =
                    'export PILINARA_BRIDGE_URL="http://127.0.0.1:${ctrl.port.value}"\n'
                    'export PILINARA_BRIDGE_TOKEN="${ctrl.token.value}"';
                Clipboard.setData(ClipboardData(text: envLine));
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('可在 DSH-Go 终端直接粘贴生效')),
                );
              },
            ),
            const Divider(),
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 8),
              child: Text('最近调用日志', style: TextStyle(fontWeight: FontWeight.bold)),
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
