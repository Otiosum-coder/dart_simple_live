import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:remixicon/remixicon.dart';
import 'package:simple_live_app/app/app_style.dart';
import 'package:simple_live_app/app/log.dart';
import 'package:simple_live_app/app/utils.dart';
import 'package:simple_live_app/routes/route_path.dart';
import 'package:simple_live_app/services/signalr_service.dart';
import 'package:url_launcher/url_launcher_string.dart';

class MinePage extends StatelessWidget {
  const MinePage({Key? key}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    final divider = Divider(
      indent: 12,
      endIndent: 12,
      color: Colors.grey.withAlpha(25),
    );
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: Get.isDarkMode
          ? SystemUiOverlayStyle.light.copyWith(
              systemNavigationBarColor: Colors.transparent,
            )
          : SystemUiOverlayStyle.dark.copyWith(
              systemNavigationBarColor: Colors.transparent,
            ),
      child: SafeArea(
        child: ListView(
          padding: AppStyle.edgeInsetsA4,
          children: [
            AppStyle.vGap12,
            ListTile(
              leading: Image.asset(
                'assets/images/logo.png',
                width: 56,
                height: 56,
              ),
              title: const Text(
                "Simple Live",
                style: TextStyle(height: 1.0),
              ),
              subtitle: const Text("简简单单看直播"),
              trailing: const Icon(Icons.chevron_right),
              onTap: () {
                Get.dialog(AboutDialog(
                  applicationIcon: Image.asset(
                    'assets/images/logo.png',
                    width: 48,
                    height: 48,
                  ),
                  applicationName: "Simple Live",
                  applicationVersion: "简简单单看直播",
                  applicationLegalese: "Ver ${Utils.packageInfo.version}",
                ));
              },
            ),
            divider,
            _buildCard(
              context,
              children: [
                _MineTile(
                  icon: Remix.history_line,
                  title: "观看记录",
                  onTap: () => Get.toNamed(RoutePath.kHistory),
                ),
              ],
            ),
            divider,
            _MineTile(
              icon: Remix.account_circle_line,
              title: "账号管理",
              onTap: () => Get.toNamed(RoutePath.kSettingsAccount),
            ),
            divider,
            _MineTile(
              icon: Icons.devices,
              title: "数据同步",
              onTap: () => Get.toNamed(RoutePath.kSync),
            ),
            divider,
            _MineTile(
              icon: Remix.link,
              title: "链接解析",
              onTap: () => Get.toNamed(RoutePath.kTools),
            ),
            divider,
            _buildCard(
              context,
              children: [
                _MineTile(
                  icon: Remix.moon_line,
                  title: "外观设置",
                  onTap: () => Get.toNamed(RoutePath.kAppstyleSetting),
                ),
                _MineTile(
                  icon: Remix.home_2_line,
                  title: "主页设置",
                  onTap: () => Get.toNamed(RoutePath.kSettingsIndexed),
                ),
                _MineTile(
                  icon: Remix.play_circle_line,
                  title: "直播设置",
                  onTap: () => Get.toNamed(RoutePath.kSettingsPlay),
                ),
                _MineTile(
                  icon: Remix.text,
                  title: "弹幕设置",
                  onTap: () => Get.toNamed(RoutePath.kSettingsDanmu),
                ),
                _MineTile(
                  icon: Remix.heart_line,
                  title: "关注设置",
                  onTap: () => Get.toNamed(RoutePath.kSettingsFollow),
                ),
                _MineTile(
                  icon: Remix.timer_2_line,
                  title: "定时关闭",
                  onTap: () => Get.toNamed(RoutePath.kSettingsAutoExit),
                ),
                _MineTile(
                  icon: Remix.apps_line,
                  title: "其他设置",
                  onTap: () => Get.toNamed(RoutePath.kSettingsOther),
                ),
                if (kDebugMode)
                  _MineTile(
                    icon: Remix.apps_line,
                    title: "测试",
                    onTap: () async {
                      SignalRService signalRService = SignalRService();
                      await signalRService.connect();
                      //Get.toNamed(RoutePath.kTest);
                      var room = await signalRService.createRoom();
                      Log.logPrint(room);
                    },
                  ),
              ],
            ),
            divider,
            _buildCard(
              context,
              children: [
                const _MineTile(
                  icon: Remix.error_warning_line,
                  title: "免责声明",
                  onTap: Utils.showStatement,
                ),
                _MineTile(
                  icon: Remix.github_line,
                  title: "开源主页",
                  onTap: () {
                    launchUrlString(
                      "https://github.com/Otiosum-coder/dart_simple_live",
                      mode: LaunchMode.externalApplication,
                    );
                  },
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildCard(BuildContext context, {required List<Widget> children}) {
    return Theme(
      data: Theme.of(context).copyWith(
        listTileTheme: ListTileThemeData(
          shape: RoundedRectangleBorder(borderRadius: AppStyle.radius8),
        ),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: children,
      ),
    );
  }
}

class _MineTile extends StatelessWidget {
  final IconData icon;
  final String title;
  final VoidCallback onTap;

  const _MineTile({
    required this.icon,
    required this.title,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return ListTile(
      leading: Icon(icon),
      title: Text(title),
      trailing: const Icon(Icons.chevron_right, color: Colors.grey),
      onTap: onTap,
    );
  }
}
