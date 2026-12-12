import 'package:get/get.dart';
import 'package:hive/hive.dart';
import 'package:simple_live_app/app/log.dart';
import 'package:simple_live_app/services/config_replacement_service.dart';

class LocalStorageService extends GetxService {
  static LocalStorageService get instance => Get.find<LocalStorageService>();

  /// 首次运行
  static const String kFirstRun = "FirstRun";

  /// 缩放模式
  static const String kPlayerScaleMode = "ScaleMode";

  /// 网站排序
  static const String kSiteSort = "SiteSort";

  /// 首页排序
  static const String kHomeSort = "HomeSort";

  /// 显示模式
  /// * [0] 跟随系统
  /// * [1] 浅色模式
  /// * [2] 深色模式
  static const String kThemeMode = "ThemeMode";

  /// DEBUG模式
  static const String kDebugModeKey = "DebugMode";

  /// 弹幕大小
  static const String kDanmuSize = "DanmuSize";

  /// 弹幕速度
  static const String kDanmuSpeed = "DanmuSpeed";

  /// 弹幕区域
  static const String kDanmuArea = "DanmuArea";

  /// 弹幕透明度
  static const String kDanmuOpacity = "DanmuOpacity";

  /// 弹幕描边大小
  static const String kDanmuStrokeWidth = "DanmuStrokeWidth";

  /// 弹幕-屏蔽滚动
  static const String kDanmuHideScroll = "DanmuHideScroll";

  /// 弹幕-屏蔽底部
  static const String kDanmuHideBottom = "DanmuHideBottom";

  /// 弹幕-屏蔽顶部
  static const String kDanmuHideTop = "DanmuHideTop";

  /// 弹幕-顶部边距
  static const String kDanmuTopMargin = "DanmuTopMargin";

  /// 弹幕-底部边距
  static const String kDanmuBottomMargin = "DanmuBottomMargin";

  /// 弹幕开启
  static const String kDanmuEnable = "DanmuEnable";

  /// 屏蔽直播间专属图片表情弹幕（仅 B站 生效，全局，默认关闭）
  static const String kDanmuBlockRoomEmoji = "DanmuBlockRoomEmoji";

  /// 弹幕字重
  static const String kDanmuFontWeight = "DanmuFontWeight";

  /// 硬件解码
  static const String kHardwareDecode = "HardwareDecode";

  /// 聊天区文字大小
  static const String kChatTextSize = "ChatTextSize";

  /// 聊天区间隔
  static const String kChatTextGap = "ChatTextGap";

  /// 聊天区-气泡样式
  static const String kChatBubbleStyle = "ChatBubbleStyle";

  /// 播放清晰度，0=低，1=中，2=高
  static const String kQualityLevel = "QualityLevel";

  /// 蜂窝网络下播放清晰度，0=低，1=中，2=高
  static const String kQualityLevelCellular = "QualityLevelCellular";

  /// 开启定时关闭
  static const String kAutoExitEnable = "AutoExitEnable";

  /// 定时关闭时间（分钟）
  static const String kAutoExitDuration = "AutoExitDuration";

  /// 房间内定时关闭时间（分钟）
  /// 需要一个不同的 key，因为用户在房间内设置的倒计时和全局的可能不同。
  static const String kRoomAutoExitDuration = "RoomAutoExitDuration";

  /// 播放器兼容模式
  static const String kPlayerCompatMode = "PlayerCompatMode";

  /// 播放器后台自动暂停
  static const String kPlayerAutoPause = "PlayerAutoPause";

  /// 播放器缓冲区大小
  static const String kPlayerBufferSize = "PlayerBufferSize";

  /// 播放器强制使用HTTPS
  static const String kPlayerForceHttps = "PlayerForceHttps";

  /// 自动全屏
  static const String kAutoFullScreen = "AutoFullScreen";

  /// 显示SC
  static const String kPlayerShowSuperChat = "PlayerShowSuperChat";

  /// 允许发送弹幕（默认关闭，避免误发）
  static const String kPlayerSendDanmaku = "PlayerSendDanmaku";

  /// 允许后台播放（Android 用前台服务保活，默认关闭）
  static const String kPlayerBackgroundPlay = "PlayerBackgroundPlay";

  /// 只播放声音（关闭视频解码，默认关闭）
  static const String kPlayerAudioOnly = "PlayerAudioOnly";

  /// 播放器音量
  static const String kPlayerVolume = "PlayerVolume";

  /// 小窗隐藏弹幕
  static const String kPIPHideDanmu = "PIPHideDanmu";

  /// 哔哩哔哩cookie
  static const String kBilibiliCookie = "BilibiliCookie";

  /// 抖音cookie
  /// 已确认失效的哔哩哔哩会话摘要，不保存凭据原文
  static const String kBilibiliRejectedSessions = "BilibiliRejectedSessions";

  static const String kDouyinCookie = "DouyinCookie";

  /// 斗鱼cookie（登录后用于解除未登录的画质限制）
  static const String kDouyuCookie = "DouyuCookie";

  /// 虎牙cookie（登录后用于发送弹幕等需要登录态的操作）
  static const String kHuyaCookie = "HuyaCookie";

  /// 虎牙展示昵称（Cookie 里只有账号名 username）
  static const String kHuyaNickname = "HuyaNickname";

  /// 抖音登录cookie（含 sessionid，与「自定义 ttwid」分开存）
  static const String kDouyinLoginCookie = "DouyinLoginCookie";

  /// 抖音登录cookie 的备份（退出登录后仍可复制到别的设备用）
  static const String kDouyinLoginCookieBackup = "DouyinLoginCookieBackup";

  ///主题色
  static const String kStyleColor = "kStyleColor";

  ///动态取色
  static const String kIsDynamic = "kIsDynamic";

  /// 提示哔哩哔哩登录
  static const String kBilibiliLoginTip = "BilibiliLoginTip";

  /// 提示斗鱼登录（未登录时原画/蓝光4M 会被限制）
  static const String kDouyuLoginTip = "DouyuLoginTip";

  /// B站关注列表状态缓存（持久化，冷启动即可显示上次直播时间）
  static const String kBiliFollowingCache = "BiliFollowingCache";

  /// 日志记录
  static const String kLogEnable = "LogEnable";

  /// 开启自定义播放器视频输出
  static const String kCustomPlayerOutput = "CustomPlayerOutput";

  /// 视频输出驱动
  static const String kVideoOutputDriver = "VideoOutputDriver";

  /// 视频硬件解码器
  static const String kVideoHardwareDecoder = "VideoHardwareDecoder";

  /// 音频输出驱动
  static const String kAudioOutputDriver = "AudioOutputDriver";

  /// 开启自动更新关注
  static const String kAutoUpdateFollowEnable = "AutoUpdateFollowEnable";

  /// 特别关注统一开播提醒
  static const String kSpecialFollowNotifyEnable = 'SpecialFollowNotifyEnable';

  /// 定时自动更新关注间隔（分钟）
  static const String kUpdateFollowDuration = "AutoUpdateFollowDuration";

  /// 开启多线程更新关注
  static const String kUpdateFollowThreadCount = "UpdateFollowThreadCount";

  /// WebDAV_服务器地址
  static const String kWebDAVUri = "WebDAVUri";

  /// WebDAV_登录账号
  static const String kWebDAVUser = "WebDAVUser";

  /// WebDAV_登录密码
  static const String kWebDAVPassword = "kWebDAVPassword";

  /// WebDAV_最后一次上传时间
  static const String kWebDAVLastUploadTime = "kWebDAVLastUploadTime";

  /// WebDAV_最后一次备份时间
  static const String kWebDAVLastRecoverTime = "kWebDAVLastRecoverTime";

  late Box settingsBox;
  late Box<String> shieldBox;
  late ConfigReplacementService configReplacement;

  Future init() async {
    // 先恢复，再公开配置盒；恢复失败不能让后续账号读取默认空配置。
    final settings = await Hive.openBox<dynamic>('LocalStorage');
    Box<String>? shield;
    Box<dynamic>? recovery;
    try {
      shield = await Hive.openBox<String>('DanmuShield');
      recovery = await Hive.openBox<dynamic>(
          ConfigReplacementService.recoveryBoxName);
      final replacement = ConfigReplacementService(
        settingsBox: settings,
        shieldBox: shield,
        recoveryBox: recovery,
      );
      await replacement.recoverIfNeeded();
      settingsBox = replacement.guardedSettingsBox;
      shieldBox = replacement.guardedShieldBox;
      configReplacement = replacement;
    } catch (_) {
      // 只释放本次打开的资源，保留磁盘上的恢复材料供下次重试。
      await Future.wait([
        settings.close(),
        if (shield != null) shield.close(),
        if (recovery != null) recovery.close(),
      ].map((operation) => operation.catchError((Object _) {})));
      rethrow;
    }
  }

  T getValue<T>(dynamic key, T defaultValue) {
    try {
      var value = settingsBox.get(key, defaultValue: defaultValue) as T;
      Log.d("Get LocalStorage");
      return value;
    } catch (e) {
      Log.logPrint(e);
      return defaultValue;
    }
  }

  Future setValue<T>(dynamic key, T value) async {
    Log.d("Set LocalStorage");
    return await settingsBox.put(key, value);
  }

  Future removeValue<T>(dynamic key) async {
    Log.d("Remove LocalStorage");
    return await settingsBox.delete(key);
  }
}
