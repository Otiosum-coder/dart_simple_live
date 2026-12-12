import 'dart:io';

import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/services.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:remixicon/remixicon.dart';
import 'package:simple_live_app/app/app_style.dart';
import 'package:intl/intl.dart';
import 'package:package_info_plus/package_info_plus.dart';

import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:simple_live_app/app/log.dart';
import 'package:simple_live_app/services/windows_desktop_service.dart';
import 'package:window_manager/window_manager.dart';

typedef TextValidate = bool Function(String text);

class Utils {
  static late PackageInfo packageInfo;
  static DateFormat dateFormat = DateFormat("MM-dd HH:mm");
  static DateFormat dateFormatWithYear = DateFormat("yyyy-MM-dd HH:mm");
  static DateFormat timeFormat = DateFormat("HH:mm:ss");

  /// 处理时间
  static String parseTime(DateTime? dt) {
    if (dt == null) {
      return "";
    }

    var dtNow = DateTime.now();
    if (dt.year == dtNow.year &&
        dt.month == dtNow.month &&
        dt.day == dtNow.day) {
      return "${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}";
    }

    if (dt.year == dtNow.year) {
      return dateFormat.format(dt);
    }

    return dateFormatWithYear.format(dt);
  }

  /// 提示弹窗
  /// - `content` 内容
  /// - `title` 弹窗标题
  /// - `confirm` 确认按钮内容，留空为确定
  /// - `cancel` 取消按钮内容，留空为取消
  static Future<bool> showAlertDialog(
    String content, {
    String title = '',
    String confirm = '',
    String cancel = '',
    bool selectable = false,
    List<Widget>? actions,
  }) async {
    var result = await Get.dialog(
      AlertDialog(
        title: Text(title),
        content: Container(
          constraints: const BoxConstraints(
            maxHeight: 400,
          ),
          child: SingleChildScrollView(
            child: Padding(
              padding: AppStyle.edgeInsetsV12,
              child: selectable ? SelectableText(content) : Text(content),
            ),
          ),
        ),
        actions: [
          ...?actions,
          TextButton(
            onPressed: (() => Get.back(result: false)),
            child: Text(cancel.isEmpty ? "取消" : cancel),
          ),
          TextButton(
            onPressed: (() => Get.back(result: true)),
            child: Text(confirm.isEmpty ? "确定" : confirm),
          ),
        ],
      ),
    );
    return result ?? false;
  }

  /// 提示弹窗
  /// - `content` 内容
  /// - `title` 弹窗标题
  /// - `confirm` 确认按钮内容，留空为确定
  static Future<bool> showMessageDialog(String content,
      {String title = '', String confirm = '', bool selectable = false}) async {
    var result = await Get.dialog(
      AlertDialog(
        title: Text(title),
        content: Padding(
          padding: AppStyle.edgeInsetsV12,
          child: selectable ? SelectableText(content) : Text(content),
        ),
        actions: [
          TextButton(
            onPressed: (() => Get.back(result: true)),
            child: Text(confirm.isEmpty ? "确定" : confirm),
          ),
        ],
      ),
    );
    return result ?? false;
  }

  static void showRightDialog({
    required String title,
    Function()? onDismiss,
    required Widget child,
    double width = 320,
    bool useSystem = false,
  }) {
    SmartDialog.show(
      alignment: Alignment.topRight,
      animationBuilder: (controller, child, animationParam) {
        //从右到左
        return SlideTransition(
          position: Tween<Offset>(
            begin: const Offset(1, 0),
            end: Offset.zero,
          ).animate(controller.view),
          child: child,
        );
      },
      useSystem: useSystem,
      maskColor: Colors.transparent,
      animationTime: const Duration(milliseconds: 200),
      builder: (context) => Container(
        width: width + MediaQuery.of(context).padding.right,
        padding: EdgeInsets.only(right: MediaQuery.of(context).padding.right),
        decoration: BoxDecoration(
          color: Get.theme.cardColor,
          borderRadius: const BorderRadius.only(
            topLeft: Radius.circular(4),
            bottomLeft: Radius.circular(4),
          ),
        ),
        child: SafeArea(
          left: false,
          right: false,
          child: MediaQuery(
            data: const MediaQueryData(padding: EdgeInsets.zero),
            child: Column(
              children: [
                ListTile(
                  visualDensity: VisualDensity.compact,
                  contentPadding: EdgeInsets.zero,
                  leading: IconButton(
                    onPressed: () {
                      SmartDialog.dismiss(status: SmartStatus.allCustom).then(
                        (value) => onDismiss?.call(),
                      );
                    },
                    icon: const Icon(Icons.arrow_back),
                  ),
                  title: Text(
                    title,
                    style: Get.textTheme.titleMedium,
                  ),
                ),
                Divider(
                  height: 1,
                  color: Colors.grey.withAlpha(25),
                ),
                Expanded(
                  child: child,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  static void hideRightDialog() {
    SmartDialog.dismiss(status: SmartStatus.allCustom);
  }

  static Future showBottomSheet({
    required String title,
    required Widget child,
    double maxWidth = 600,
    // 传 0~1 之间则是按屏高比例显示的半屏弹层（例如 0.5 = 半屏）
    double? heightFactor,
  }) async {
    var result = await showModalBottomSheet(
      context: Get.context!,
      isScrollControlled: heightFactor != null,
      constraints: BoxConstraints(
        maxWidth: maxWidth,
      ),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.only(
          topLeft: Radius.circular(12),
          topRight: Radius.circular(12),
        ),
      ),
      builder: (_) {
        var header = ListTile(
          contentPadding: const EdgeInsets.only(
            left: 12,
          ),
          title: Text(title),
          trailing: IconButton(
            onPressed: Get.back,
            icon: const Icon(Remix.close_line),
          ),
        );
        // 指定了高度比例：半屏弹层，内容区可滚动但整体固定为该比例屏高
        if (heightFactor != null) {
          return FractionallySizedBox(
            heightFactor: heightFactor,
            child: SafeArea(
              top: false,
              child: Column(
                children: [
                  header,
                  Expanded(child: child),
                ],
              ),
            ),
          );
        }
        // 默认：跟随内容自适应、最高 9/16 屏（保持原行为）
        return Column(
          children: [
            header,
            Expanded(
              child: child,
            ),
          ],
        );
      },
    );
    return result;
  }

  /// 从「Copy as cURL」的整段命令里提取 Cookie。
  ///
  /// 支持 `-b 'xxx'`、`-H 'cookie: xxx'`、`"cookie": "xxx"`，
  /// 如果传入的本身就是 cookie 值则原样返回。
  static String extractCookieFromText(String raw) {
    var text = raw.trim();
    if (text.isEmpty) {
      return text;
    }
    var headerMatch = RegExp(r"-H\s+'cookie:\s*([^']+)'", caseSensitive: false)
        .firstMatch(text);
    if (headerMatch != null) {
      return headerMatch.group(1)!.trim();
    }
    var bMatch = RegExp(r"-b\s+'([^']+)'").firstMatch(text);
    if (bMatch != null) {
      return bMatch.group(1)!.trim();
    }
    var bMatch2 = RegExp(r'-b\s+"([^"]+)"').firstMatch(text);
    if (bMatch2 != null) {
      return bMatch2.group(1)!.trim();
    }
    var jsonMatch =
        RegExp(r'"?cookie"?\s*[:=]\s*"([^"]+)"', caseSensitive: false)
            .firstMatch(text);
    if (jsonMatch != null) {
      return jsonMatch.group(1)!.trim();
    }
    return text;
  }

  /// 文本编辑的弹窗
  /// - `content` 编辑框默认的内容
  /// - `title` 弹窗标题
  /// - `confirm` 确认按钮内容
  /// - `cancel` 取消按钮内容
  static Future<String?> showEditTextDialog(
    String content, {
    String title = '',
    String? hintText,
    String confirm = '',
    String cancel = '',
    TextValidate? validate,
    int maxLines = 1,
  }) async {
    final TextEditingController textEditingController =
        TextEditingController(text: content);
    var multiLine = maxLines > 1;
    var result = await Get.dialog(
      AlertDialog(
        title: Text(title),
        content: SingleChildScrollView(
          child: Padding(
            padding: AppStyle.edgeInsetsT12,
            child: TextField(
              controller: textEditingController,
              decoration: InputDecoration(
                border: const OutlineInputBorder(),
                contentPadding: AppStyle.edgeInsetsA12,
                hintText: hintText ?? title,
              ),
              minLines: multiLine ? 5 : 1,
              maxLines: multiLine ? 8 : 1,
              autofocus: true,
            ),
          ),
        ),
        actions: [
          if (multiLine)
            TextButton(
              onPressed: () => textEditingController.clear(),
              child: const Text("清空"),
            ),
          TextButton(
            onPressed: Get.back,
            child: const Text("取消"),
          ),
          TextButton(
            onPressed: () {
              if (validate != null && !validate(textEditingController.text)) {
                return;
              }

              Get.back(result: textEditingController.text);
            },
            child: const Text("确定"),
          ),
        ],
      ),
    );
    return result;
  }

  static Future<T?> showOptionDialog<T>(
    List<T> contents,
    T value, {
    String title = '',
  }) async {
    var result = await Get.dialog(
      RadioGroup(
        groupValue: value,
        onChanged: (e) {
          Get.back(result: e);
        },
        child: SimpleDialog(
          title: Text(title),
          children: contents
              .map(
                (e) => RadioListTile<T>(
                  title: Text(e.toString()),
                  value: e,
                ),
              )
              .toList(),
        ),
      ),
    );
    return result;
  }

  /// 多段指引用户内容的弹窗
  /// - `content` 内容：可滚动
  /// - `title` 顶部弹窗标题
  /// - `actions` 底部按钮
  static Future<T?> showInformationHelpDialog<T>({
    required List<Widget> content,
    Widget? title,
    List<Widget>? actions,
  }) async {
    var result = await Get.dialog(
      AlertDialog(
        title: title ?? const Text("帮助"),
        scrollable: true,
        content: SingleChildScrollView(child: ListBody(children: content)),
        actions: actions ??
            [
              TextButton(
                onPressed: Get.back,
                child: const Text("确定"),
              ),
            ],
      ),
    );
    return result;
  }

  static Future showStatement() async {
    var text = await rootBundle.loadString("assets/statement.txt");

    var result = await showAlertDialog(
      text,
      selectable: true,
      title: "免责声明",
      confirm: "已阅读并同意",
      cancel: "退出",
    );
    if (!result) {
      if (Platform.isWindows) {
        final desktop = WindowsDesktopService.maybe;
        if (desktop != null) {
          await desktop.requestQuit();
        } else {
          await windowManager.destroy();
        }
      } else {
        exit(0);
      }
    }
  }

  static Future<T?> showMapOptionDialog<T>(
    Map<T, String> contents,
    T value, {
    String title = '',
  }) async {
    var result = await Get.dialog(
      RadioGroup(
        groupValue: value,
        onChanged: (e) {
          Get.back(result: e);
        },
        child: SimpleDialog(
          title: Text(title),
          children: contents.keys
              .map(
                (e) => RadioListTile<T>(
                  title: Text((contents[e] ?? '-').tr),
                  value: e,
                ),
              )
              .toList(),
        ),
      ),
    );
    return result;
  }

  static int parseVersion(String version) {
    var sp = version.split('.');
    var num = "";
    for (var item in sp) {
      num = num + item.padLeft(2, '0');
    }
    return int.parse(num);
  }

  static String onlineToString(int num) {
    if (num >= 10000) {
      return "${(num / 10000.0).toStringAsFixed(1)}万";
    }
    return num.toString();
  }

  /// 检查相册权限
  static Future<bool> checkPhotoPermission() async {
    try {
      if (!Platform.isIOS) {
        return true;
      }
      var status = await Permission.photos.status;
      if (status == PermissionStatus.granted) {
        return true;
      }
      status = await Permission.photos.request();
      if (status.isGranted) {
        return true;
      } else {
        SmartDialog.showToast(
          "请授予相册访问权限",
        );
        return false;
      }
    } catch (e) {
      return false;
    }
  }

  static final DeviceInfoPlugin deviceInfo = DeviceInfoPlugin();

  /// 检查文件权限
  static Future<bool> checkStorgePermission() async {
    try {
      if (!Platform.isAndroid) {
        return true;
      }
      Permission permission = Permission.storage;
      var androidIndo = await deviceInfo.androidInfo;
      if (androidIndo.version.sdkInt >= 33) {
        permission = Permission.manageExternalStorage;
      }

      var status = await permission.status;
      if (status == PermissionStatus.granted) {
        return true;
      }
      status = await permission.request();
      if (status.isGranted) {
        return true;
      } else {
        SmartDialog.showToast(
          "请授予文件访问权限",
        );
        return false;
      }
    } catch (e) {
      return false;
    }
  }

  ///16进制颜色转换
  static Color convertHexColor(String hexColor) {
    hexColor = hexColor.replaceAll("#", "");
    if (hexColor.length == 4) {
      hexColor = "00$hexColor";
    }

    if (hexColor.length == 6) {
      var R = int.parse(hexColor.substring(0, 2), radix: 16);
      var G = int.parse(hexColor.substring(2, 4), radix: 16);
      var B = int.parse(hexColor.substring(4, 6), radix: 16);
      return Color.fromARGB(255, R, G, B);
    }
    if (hexColor.length == 8) {
      var A = int.parse(hexColor.substring(0, 2), radix: 16);
      var R = int.parse(hexColor.substring(2, 4), radix: 16);
      var G = int.parse(hexColor.substring(4, 6), radix: 16);
      var B = int.parse(hexColor.substring(6, 8), radix: 16);

      return Color.fromARGB(A, R, G, B);
    }

    return Colors.white;
  }

  /// 解析颜色字符串，兼容 #RRGGBB / RRGGBB / AARRGGBB / 0x 前缀 / 十进制整数
  ///
  /// 解析不出来返回 null（不要静默变成白色）
  static Color? parseHexColor(String value) {
    var text = value.trim();
    if (text.isEmpty) return null;
    var isDecimal = !text.startsWith("#") &&
        !text.toLowerCase().startsWith("0x") &&
        !RegExp(r'[a-fA-F]').hasMatch(text) &&
        text.length > 6;
    text = text
        .replaceAll("#", "")
        .replaceAll("0x", "")
        .replaceAll("0X", "")
        .trim();
    try {
      if (isDecimal) {
        // B站弹幕协议里颜色是十进制的 RGB 整数
        var v = int.parse(text);
        return Color.fromARGB(255, (v >> 16) & 0xFF, (v >> 8) & 0xFF, v & 0xFF);
      }
      if (text.length == 6) {
        return Color.fromARGB(
            255,
            int.parse(text.substring(0, 2), radix: 16),
            int.parse(text.substring(2, 4), radix: 16),
            int.parse(text.substring(4, 6), radix: 16));
      }
      if (text.length == 8) {
        var v = int.parse(text, radix: 16);
        return Color.fromARGB(
            (v >> 24) & 0xFF, (v >> 16) & 0xFF, (v >> 8) & 0xFF, v & 0xFF);
      }
    } catch (e) {
      return null;
    }
    return null;
  }

  /// B站 SC 金额档位兜底色（接口没给颜色时用）
  static Color superChatTierColor(int price) {
    if (price >= 2000) return const Color(0xFFA0228C); // 紫红
    if (price >= 1000) return const Color(0xFFD64545); // 红
    if (price >= 500) return const Color(0xFFE8722C); // 橙
    if (price >= 100) return const Color(0xFFF0A83C); // 金
    if (price >= 50) return const Color(0xFF00AEEC); // 青
    return const Color(0xFF2A60B2); // 蓝
  }

  /// SC 档位色：优先用接口给的 background_bottom_color
  static Color superChatColor({required String color, required int price}) {
    var parsed = parseHexColor(color);
    if (parsed != null && parsed.a > 0) {
      return parsed;
    }
    return superChatTierColor(price);
  }

  /// 底板混入档位色的比例：金额越大越浓（一眼能分辨档位）
  static double superChatTintAmount(int price) {
    if (price >= 1000) return 0.30;
    if (price >= 500) return 0.26;
    if (price >= 100) return 0.22;
    if (price >= 50) return 0.19;
    return 0.16;
  }

  /// 复制内容到剪贴板
  static void copyToClipboard(String text) async {
    try {
      await Clipboard.setData(ClipboardData(text: text));
      SmartDialog.showToast("已复制到剪贴板");
    } catch (e) {
      Log.logPrint(e);
      SmartDialog.showToast("复制到剪贴板失败: $e");
    }
  }

  /// 获取剪贴板内容
  static Future<String?> getClipboard() async {
    try {
      var content = await Clipboard.getData(Clipboard.kTextPlain);
      if (content == null) {
        SmartDialog.showToast("无法读取剪贴板内容");
        return null;
      }
      return content.text;
    } catch (e) {
      Log.logPrint(e);
      SmartDialog.showToast("读取剪切板内容失败：$e");
    }
    return null;
  }

  static bool isRegexFormat(String keyword) {
    return keyword.startsWith('/') &&
        keyword.endsWith('/') &&
        keyword.length > 2;
  }

  static String removeRegexFormat(String keyword) {
    return keyword.substring(1, keyword.length - 1);
  }

  static String parseFileSize(int size) {
    if (size < 1024) {
      return "$size B";
    }
    if (size < 1024 * 1024) {
      return "${(size / 1024).toStringAsFixed(2)} KB";
    }
    if (size < 1024 * 1024 * 1024) {
      return "${(size / 1024 / 1024).toStringAsFixed(2)} MB";
    }
    return "${(size / 1024 / 1024 / 1024).toStringAsFixed(2)} GB";
  }
}
