import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:simple_live_app/app/app_style.dart';
import 'package:simple_live_app/services/windows_desktop_service.dart';
import 'package:simple_live_app/widgets/settings/settings_card.dart';

class WindowsDesktopSettingsCard extends StatelessWidget {
  const WindowsDesktopSettingsCard({required this.service, super.key});
  final WindowsDesktopService service;

  @override
  Widget build(BuildContext context) => Obx(() {
        final busy = service.quitting.value;
        final preferenceBusy = busy || service.savingPreferences.value;
        final startupBusy = busy || service.startupBusy.value;
        final readable = service.startupReadable.value;
        final state = service.startup.value;
        return SettingsCard(
          child: Column(
            children: [
              SwitchListTile(
                title: const Text('关闭窗口时最小化到托盘'),
                subtitle: Text(service.trayReady.value
                    ? '保留播放和开播提醒，可从托盘恢复窗口'
                    : '托盘暂不可用，关闭窗口将退出应用'),
                value: service.closeToTray.value && service.trayReady.value,
                onChanged: preferenceBusy || !service.trayReady.value
                    ? null
                    : service.setCloseToTray,
              ),
              AppStyle.divider,
              SwitchListTile(
                title: const Text('开机启动'),
                subtitle: Text(!readable
                    ? '开机启动状态查询失败，请刷新后重试'
                    : state.needsRepair
                        ? '启动位置已变化，请修复或关闭登记'
                        : '按本机登记显示；如被Windows禁用，请到系统启动应用中启用'),
                value: service.launchAtStartup.value,
                onChanged: startupBusy || !readable
                    ? null
                    : service.setLaunchAtStartup,
                secondary: IconButton(
                  tooltip: '刷新开机启动状态',
                  onPressed: startupBusy ? null : service.refreshStartup,
                  icon: const Icon(Icons.refresh),
                ),
              ),
              if (readable && state.needsRepair)
                Align(
                  alignment: Alignment.centerRight,
                  child: TextButton(
                    onPressed: startupBusy
                        ? null
                        : () => service.setLaunchAtStartup(true, repairPath: true),
                    child: const Text('修复启动位置'),
                  ),
                ),
              AppStyle.divider,
              SwitchListTile(
                title: const Text('开机启动时隐藏到托盘'),
                subtitle: const Text('仅通过开机启动打开时生效，手动打开会显示窗口'),
                value: service.hideOnAutoStart.value,
                onChanged: preferenceBusy || !readable || !service.launchAtStartup.value
                    ? null
                    : service.setHideOnAutoStart,
              ),
              AppStyle.divider,
              ListTile(
                title: Text(busy ? '正在退出，请稍候…' : '退出应用'),
                subtitle: const Text('停止播放、弹幕和后台同步后退出'),
                trailing: const Icon(Icons.exit_to_app),
                onTap: busy ? null : service.requestQuit,
              ),
              if (service.lastError.value.isNotEmpty)
                Padding(
                  padding: AppStyle.edgeInsetsA12,
                  child: Text(service.lastError.value,
                      style: TextStyle(color: Theme.of(context).colorScheme.error)),
                ),
            ],
          ),
        );
      });
}
