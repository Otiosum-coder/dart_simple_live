import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:get/get.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:simple_live_app/app/controller/app_settings_controller.dart';
import 'package:simple_live_app/app/controller/base_controller.dart';
import 'package:simple_live_app/app/log.dart';
import 'package:path/path.dart' as p;
import 'package:simple_live_app/app/utils.dart';
import 'package:simple_live_app/services/config_replacement_service.dart';
import 'package:simple_live_app/services/local_storage_service.dart';
import 'package:simple_live_app/services/windows_desktop_service.dart';

class OtherSettingsController extends BaseController {
  RxList<LogFileModel> logFiles = <LogFileModel>[].obs;

  var videoOutputDrivers = {
    "gpu": "gpu",
    "gpu-next": "gpu-next",
    "xv": "xv (X11 only)",
    "x11": "x11 (X11 only)",
    "vdpau": "vdpau (X11 only)",
    "direct3d": "direct3d (Windows only)",
    "sdl": "sdl",
    "dmabuf-wayland": "dmabuf-wayland",
    "vaapi": "vaapi",
    "null": "null",
    "libmpv": "libmpv",
    "mediacodec_embed": "mediacodec_embed (Android only)",
  };

  var audioOutputDrivers = {
    "null": "null (No audio output)",
    "pulse": "pulse (Linux, uses PulseAudio)",
    "pipewire": "pipewire (Linux, via Pulse compatibility or native)",
    "alsa": "alsa (Linux only)",
    "oss": "oss (Linux only)",
    "jack": "jack (Linux/macOS, low-latency audio)",
    "directsound": "directsound (Windows only)",
    "wasapi": "wasapi (Windows only)",
    "winmm": "winmm (Windows only, legacy API)",
    "audiounit": "audiounit (iOS only)",
    "coreaudio": "coreaudio (macOS only)",
    "opensles": "opensles (Android only)",
    "audiotrack": "audiotrack (Android only)",
    "aaudio": "aaudio (Android only)",
    "pcm": "pcm (Cross-platform)",
    "sdl": "sdl (Cross-platform, via SDL library)",
    "openal": "openal (Cross-platform, OpenAL backend)",
    "libao": "libao (Cross-platform, uses libao library)",
    "auto": "auto (Not available)"
  };

  var hardwareDecoder = {
    "no": "no",
    "auto": "auto",
    "auto-safe": "auto-safe",
    "yes": "yes",
    "auto-copy": "auto-copy",
    "d3d11va": "d3d11va",
    "d3d11va-copy": "d3d11va-copy",
    "videotoolbox": "videotoolbox",
    "videotoolbox-copy": "videotoolbox-copy",
    "vaapi": "vaapi",
    "vaapi-copy": "vaapi-copy",
    "nvdec": "nvdec",
    "nvdec-copy": "nvdec-copy",
    "drm": "drm",
    "drm-copy": "drm-copy",
    "vulkan": "vulkan",
    "vulkan-copy": "vulkan-copy",
    "dxva2": "dxva2",
    "dxva2-copy": "dxva2-copy",
    "vdpau": "vdpau",
    "vdpau-copy": "vdpau-copy",
    "mediacodec": "mediacodec",
    "mediacodec-copy": "mediacodec-copy",
    "cuda": "cuda",
    "cuda-copy": "cuda-copy",
    "crystalhd": "crystalhd",
    "rkmpp": "rkmpp"
  };

  @override
  void onInit() {
    loadLogFiles();
    super.onInit();
  }

  void setLogEnable(e) {
    AppSettingsController.instance.setLogEnable(e);
    if (e) {
      Log.initWriter();
      Future.delayed(const Duration(milliseconds: 100), () {
        loadLogFiles();
      });
    } else {
      Log.disposeWriter();
    }
  }

  void loadLogFiles() async {
    var supportDir = await getApplicationSupportDirectory();
    var logDir = Directory("${supportDir.path}/log");
    if (!await logDir.exists()) {
      await logDir.create();
    }
    logFiles.clear();
    await logDir.list().forEach((element) {
      var file = element as File;
      var name = p.basename(file.path);
      var time = file.lastModifiedSync();
      var size = file.lengthSync();
      logFiles.add(LogFileModel(name, file.path, time, size));
    });
    //logFiles 名称倒序
    logFiles.sort((a, b) => b.time.compareTo(a.time));
  }

  void cleanLog() async {
    if (AppSettingsController.instance.logEnable.value) {
      SmartDialog.showToast("请先关闭日志记录");
      return;
    }

    var supportDir = await getApplicationSupportDirectory();
    var logDir = Directory("${supportDir.path}/log");
    if (await logDir.exists()) {
      await logDir.delete(recursive: true);
    }
    loadLogFiles();
  }

  void shareLogFile(LogFileModel item) {
    SharePlus.instance.share(ShareParams(
      files: [XFile(item.path)],
    ));
  }

  void saveLogFile(LogFileModel item) async {
    var filePath = await FilePicker.platform.saveFile(
      allowedExtensions: ['log'],
      type: FileType.custom,
      fileName: item.name,
      bytes: Uint8List(0),
    );
    if (filePath != null) {
      var file = File(item.path);
      await file.copy(filePath);
      SmartDialog.showToast("保存成功");
    }
  }

  Future<void> exportConfig() async {
    try {
      // 组装数据
      var data = {
        "type": "simple_live",
        "platform": Platform.operatingSystem,
        "version": 1,
        "time": DateTime.now().millisecondsSinceEpoch,
        "config": WindowsDesktopService.portableConfig(
            LocalStorageService.instance.settingsBox.toMap()),
        "shield": LocalStorageService.instance.shieldBox.toMap(),
      };

      var bytes = Uint8List.fromList(utf8.encode(jsonEncode(data)));

      // FilePicker 直接写入
      var inlineSave = Platform.isAndroid || Platform.isIOS || kIsWeb;

      var path = await FilePicker.platform.saveFile(
        allowedExtensions: ['json'],
        type: FileType.custom,
        fileName: "simple_live_config.json",
        bytes: inlineSave ? bytes : null,
      );

      if (path == null && !kIsWeb) {
        SmartDialog.showToast("保存取消");
        return;
      }

      // 桌面平台需要手动写入
      if (!inlineSave && path != null) {
        await File(path).writeAsBytes(bytes);
      }

      SmartDialog.showToast("保存成功");
    } catch (e) {
      Log.logPrint("导出配置失败");
      SmartDialog.showToast("导出失败，请重试");
    }
  }

  Future<void> importConfig() async {
    try {
      var file = await FilePicker.platform.pickFiles(
        allowedExtensions: ['json'],
        type: FileType.custom,
      );
      if (file == null) {
        return;
      }
      var filePath = file.files.single.path!;
      var data = jsonDecode(await File(filePath).readAsString());
      if (data is! Map || data["type"] != "simple_live") {
        SmartDialog.showToast("不支持的配置文件");
        return;
      }
      // 检查platform
      if (data["platform"] != Platform.operatingSystem &&
          !await Utils.showAlertDialog("导入配置文件平台不匹配,是否继续导入?", title: "平台不匹配")) {
        return;
      }
      // 先验证整份数据，避免格式错误在clear之后才暴露。
      final config = WindowsDesktopService.portableConfig(
          Map<dynamic, dynamic>.from(data['config'] as Map));
      final shield = Map<String, String>.from(data['shield'] as Map);
      await _replaceConfig(config, shield);
      SmartDialog.showToast(Platform.isWindows
          ? '导入成功,重启生效；开机启动登记保持不变'
          : '导入成功,重启生效');
    } on ConfigReplacementException catch (error) {
      Log.logPrint("导入配置未完成");
      await _showConfigReplacementError(error);
    } catch (e) {
      Log.logPrint("导入配置失败");
      SmartDialog.showToast("导入失败，请检查配置文件后重试");
    }
  }

  Future<void> resetDefaultConfig() async {
    final confirmed = await Utils.showAlertDialog(Platform.isWindows
        ? '是否重置所有配置为默认值？同时会移除本应用在这台电脑上的开机启动登记。'
        : '是否重置所有配置为默认值？');
    if (!confirmed) return;
    try {
      if (Platform.isWindows) {
        final desktop = WindowsDesktopService.maybe;
        if (desktop == null || !await desktop.setLaunchAtStartup(false)) {
          SmartDialog.showToast('无法移除开机启动登记，配置尚未重置');
          return;
        }
      }
      await _replaceConfig({}, <String, String>{});
      SmartDialog.showToast('重置成功,重启生效');
    } on ConfigReplacementException catch (error) {
      Log.logPrint('重置配置未完成');
      await _showConfigReplacementError(error);
    } catch (_) {
      Log.logPrint('重置配置失败');
      SmartDialog.showToast('重置失败，请重试');
    }
  }

  Future<void> _showConfigReplacementError(
      ConfigReplacementException error) async {
    if (!error.recoveryRequired) {
      SmartDialog.showToast(error.message);
      return;
    }
    final desktop = WindowsDesktopService.maybe;
    final shouldQuit = await Utils.showAlertDialog(
      '${error.message}\n\n配置修改已暂停。请退出并重新启动应用，启动时会先完成配置恢复。',
      title: '配置需要恢复',
      confirm: desktop == null ? '知道了' : '退出应用',
      cancel: '稍后重启',
    );
    if (shouldQuit && desktop != null) await desktop.requestQuit();
  }

  Future<void> _replaceConfig(
      Map<dynamic, dynamic> config, Map<String, String> shield) async {
    final storage = LocalStorageService.instance;
    Future<void> replace() => storage.configReplacement.replace(config, shield);

    final desktop = WindowsDesktopService.maybe;
    if (desktop == null) {
      await replace();
    } else {
      await desktop.runStorageUpdate(replace);
      desktop.reloadPreferences();
    }
  }
}

class LogFileModel {
  late String name;
  late String path;
  late DateTime time;
  late int size;
  LogFileModel(this.name, this.path, this.time, this.size);
}
