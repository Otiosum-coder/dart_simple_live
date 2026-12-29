import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:dio/dio.dart' show Options, ResponseType;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:get/get.dart';
import 'package:media_kit/media_kit.dart';
import 'package:canvas_danmaku/canvas_danmaku.dart';
import 'package:share_plus/share_plus.dart';
import 'package:simple_live_app/app/app_style.dart';
import 'package:simple_live_app/app/constant.dart';
import 'package:simple_live_app/app/controller/app_settings_controller.dart';
import 'package:simple_live_app/app/log.dart';
import 'package:simple_live_app/app/sites.dart';
import 'package:simple_live_app/app/utils.dart';
import 'package:simple_live_app/requests/http_client.dart' as app_http;
import 'package:simple_live_app/utils/bounded_chat_buffer.dart';
import 'package:simple_live_app/utils/danmaku_limit.dart';
import 'package:simple_live_app/services/background_playback.dart';
import 'package:simple_live_app/services/background_playback_queue.dart';
import 'package:simple_live_app/services/bilibili_account_service.dart';
import 'package:simple_live_app/services/douyu_account_service.dart';
import 'package:simple_live_app/services/huya_account_service.dart';
import 'package:simple_live_app/models/db/follow_user.dart';
import 'package:simple_live_app/models/db/history.dart';
import 'package:simple_live_app/modules/live_room/player/player_controller.dart';
import 'package:simple_live_app/modules/live_room/player/player_scale_mode_selector.dart';
import 'player/delay/room_playback_delay.dart';
import 'package:simple_live_app/modules/settings/danmu_settings_page.dart';
import 'package:simple_live_app/services/db_service.dart';
import 'package:simple_live_app/services/follow_service.dart';
import 'package:simple_live_app/services/windows_desktop_service.dart';
import 'package:simple_live_app/widgets/desktop_refresh_button.dart';
import 'package:simple_live_app/widgets/follow_user_item.dart';
import 'package:simple_live_app/widgets/follow_management_sheet.dart';
import 'package:simple_live_core/simple_live_core.dart';
import 'package:url_launcher/url_launcher_string.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

const _douyuVoicePlaceholderText = "（语音弹幕）";

/// 画面内 SC 卡片的展示状态
///
/// 关键：**显示到什么时候记在数据层**（[expireAt]），UI 只负责渲染 ——
/// 这样切全屏、转屏、布局重建都不会把 10 秒重新计时。
class OverlaySuperChat {
  final LiveSuperChatMessage message;
  final DateTime expireAt;
  OverlaySuperChat(this.message, this.expireAt);

  /// 剩余秒数（不会小于 0）
  int get remainSeconds {
    var s = expireAt.difference(DateTime.now()).inSeconds;
    return s < 0 ? 0 : s;
  }

  /// 剩余比例，用于进度条
  double get progress =>
      (remainSeconds / LiveRoomController.overlaySuperChatSeconds)
          .clamp(0.0, 1.0);
}

/// 一条已发出、等待「服务端回推 或 本地补发」的弹幕记录。
///
/// 用 token 追踪是否已上屏，替代旧的全局 _lastSentText/_lastSentEchoed 文字比较，
/// 这样即使别人发了相同文字也不会把「自己这条」的补发吞掉。
class _PendingSend {
  _PendingSend(this.text);
  final String text;

  /// 已经上屏（服务端回推 或 本地补发过一次）
  bool shown = false;
}

class LiveRoomController extends PlayerController
    with WidgetsBindingObserver, RoomPlaybackDelay {
  final Site pSite;
  final String pRoomId;
  late LiveDanmaku liveDanmaku;
  @override
  bool get delayHostClosing => isClosed || _roomClosing || playerClosing;
  @override
  bool get delayInBackground => isBackground;
  @override
  Future<void> reopenPlaybackForDelay() => initPlaylist();

  LiveRoomController({
    required this.pSite,
    required this.pRoomId,
    bool embedded = false,
  }) : super(embedded: embedded) {
    _senderActive = !embedded;
    rxSite = pSite.obs;
    rxRoomId = pRoomId.obs;
    liveDanmaku = site.liveSite.getDanmaku();
    if (embedded && liveDanmaku is LiveDanmakuSenderControl) {
      unawaited(
          (liveDanmaku as LiveDanmakuSenderControl).setSenderActive(false));
    }
    canSendDanmaku.value = liveDanmaku.canSendDanmaku;
    // 抖音应该默认是竖屏的
    if (site.id == "douyin") {
      isVertical.value = true;
    }
  }

  late Rx<Site> rxSite;
  Site get site => rxSite.value;
  late Rx<String> rxRoomId;
  String get roomId => rxRoomId.value;

  Rx<LiveRoomDetail?> detail = Rx<LiveRoomDetail?>(null);
  var online = 0.obs;
  var followed = false.obs;

  FollowUser? get followedUser =>
      FollowService.instance.getFollowUser('${site.id}_$roomId');
  bool get isFollowed => followedUser != null;
  bool get isSpecialFollow => followedUser?.isSpecial ?? false;
  var liveStatus = false.obs;
  RxList<LiveSuperChatMessage> superChats = RxList<LiveSuperChatMessage>();

  /// 会话已见 ID 独立于展示窗口，避免被淘汰的留言在刷新或重连后重弹。
  /// 仅存 ID，不落盘；同房刷新保留，换房和关闭时清空。
  final Set<String> _seenSuperChatIds = {};

  /// 已接入 SC 的平台仅在当前房间会话内保留最近 100 条，不落盘。
  static const int superChatHistoryLimit = 100;
  bool get _retainSuperChatHistory =>
      site.id == Constant.kBiliBili ||
      site.id == Constant.kDouyu ||
      site.id == Constant.kHuya;

  /// 当前队列的连接后补取仅适用于斗鱼，与列表保留策略独立。
  bool get _reloadSuperChatQueueOnReady => site.id == Constant.kDouyu;

  @visibleForTesting
  DateTime get superChatNow => DateTime.now();
  bool get _hasExpiringSuperChats =>
      !_retainSuperChatHistory && superChats.isNotEmpty;

  /// 画面内 SC 卡片显示时长（秒，固定）
  static const int overlaySuperChatSeconds = 10;

  /// 画面内 SC 展示列表（过期时间由数据层决定，UI 只渲染）
  RxList<OverlaySuperChat> overlaySuperChats = <OverlaySuperChat>[].obs;

  Timer? _overlayScTimer;

  /// 滚动控制
  final ScrollController scrollController = ScrollController();

  /// 聊天信息
  RxList<LiveMessage> messages = RxList<LiveMessage>();
  late final _chatBuffer = BoundedChatBuffer<LiveMessage>(messages);
  Worker? _autoScrollWorker;

  /// 是否「确认拿不到播放地址」（未开播 / 大航海等付费限定 / 取流失败）
  ///
  /// 只在取流流程结束后才置 true —— 用它控制兜底封面，
  /// 不能直接用 playUrls.isEmpty，否则每次进房加载时都会闪一下封面
  var playUrlEmpty = false.obs;

  /// 清晰度数据
  RxList<LivePlayQuality> qualites = RxList<LivePlayQuality>();

  /// 当前清晰度
  var currentQuality = -1;
  var currentQualityInfo = "".obs;

  /// 线路数据
  RxList<String> playUrls = RxList<String>();

  Map<String, String>? playHeaders;

  /// 当前线路
  var currentLineIndex = -1;
  var currentLineInfo = "".obs;

  /// 退出倒计时
  var countdown = 60.obs;

  Timer? autoExitTimer;

  /// 设置的自动关闭时间（分钟）
  var autoExitMinutes = 60.obs;

  ///是否延迟自动关闭
  var delayAutoExit = false.obs;

  /// 是否启用自动关闭
  var autoExitEnable = false.obs;

  /// 是否禁用自动滚动聊天栏
  /// - 当用户向上滚动聊天栏时，不再自动滚动
  var disableAutoScroll = false.obs;

  /// 是否处于后台
  var isBackground = false;

  /// 直播间加载失败
  var loadError = false.obs;
  Error? error;

  // 开播时长状态变量
  var liveDuration = "00:00:00".obs;
  Timer? _liveDurationTimer;

  @override
  void onInit() {
    if (_roomClosing || isClosed) return;
    WindowsDesktopService.maybe?.registerShutdownHook(this, closeRoom);
    _autoScrollWorker = ever<bool>(disableAutoScroll, (paused) {
      if (!paused) {
        _chatBuffer.resume();
        _scheduleChatScroll();
      }
    });
    WidgetsBinding.instance.addObserver(this);
    if (FollowService.instance.followList.isEmpty) {
      FollowService.instance.loadData();
    }
    if (!embedded) initAutoExit();
    showDanmakuState.value = AppSettingsController.instance.danmuEnable.value;
    followed.value = DBService.instance.getFollowExist("${site.id}_$roomId");
    loadData();

    scrollController.addListener(scrollListener);

    // 后台播放：跟随播放状态同步前台服务，并把真实状态回写原生媒体控件。
    // 开始播放时 App 还在前台，满足 Android 12+ 「禁止从后台启动前台服务」的限制。
    // generation 守卫：房间关闭/重载后旧订阅自动失效，避免脏回调操作已释放的播放器。
    final bgGeneration = ++_bgSubscriptionGeneration;
    _bgPlayingSubscription = player.stream.playing.listen((playing) {
      if (bgGeneration != _bgSubscriptionGeneration) return;
      // 界面据此判断"确实在播"：避免切线路失败时误显示未开播卡片
      playerPlaying.value = playing;
      if (playing) {
        // 只要有一次短时实际播放（约 5 秒）就重置断流退避计数：
        // 主播「关播一下再重推」后能尽快恢复积极重连。
        // 用 5 秒而不用 0 秒，仍能避免「播 1 秒就断」把计数清零 → 高频重连被 CDN 限流。
        if (_lastOpenTime != null &&
            DateTime.now().difference(_lastOpenTime!) >
                const Duration(seconds: 5)) {
          _streamEndReconnects = 0;
        }
        _reconnectToken += 1;
        if (!embedded) {
          unawaited(syncBackgroundPlayback());
          unawaited(BackgroundPlayback.updateState('playing'));
        }
      } else if (!embedded) {
        // 暂停时保留通知（媒体控件仍可点播放），只回写状态，不销毁服务。
        unawaited(BackgroundPlayback.updateState('paused'));
      }
    });

    // 媒体通知/锁屏按钮命令 -> 驱动播放器，实现原生与 Dart 双向同步。
    _bgCommandsSubscription = BackgroundPlayback.commands.listen((command) {
      if (embedded ||
          isClosed ||
          _roomClosing ||
          bgGeneration != _bgSubscriptionGeneration) {
        return;
      }
      switch (command) {
        case 'play':
          unawaited(player.play());
          break;
        case 'pause':
          unawaited(player.pause());
          break;
        case 'stop':
          unawaited(player.stop());
          break;
        case 'previous':
          unawaited(_switchBackgroundRoom(-1));
          break;
        case 'next':
          unawaited(_switchBackgroundRoom(1));
          break;
      }
    });

    super.onInit();
  }

  void scrollListener() {
    if (scrollController.position.userScrollDirection ==
        ScrollDirection.forward) {
      disableAutoScroll.value = true;
    }
  }

  /// 初始化自动关闭倒计时
  void initAutoExit() {
    if (AppSettingsController.instance.autoExitEnable.value) {
      autoExitEnable.value = true;
      autoExitMinutes.value =
          AppSettingsController.instance.autoExitDuration.value;
      setAutoExit();
    } else {
      autoExitMinutes.value =
          AppSettingsController.instance.roomAutoExitDuration.value;
    }
  }

  void setAutoExit() {
    if (embedded || _roomClosing) return;
    if (!autoExitEnable.value) {
      autoExitTimer?.cancel();
      return;
    }
    autoExitTimer?.cancel();
    countdown.value = autoExitMinutes.value * 60;
    autoExitTimer = Timer.periodic(const Duration(seconds: 1), (timer) async {
      countdown.value -= 1;
      if (countdown.value <= 0) {
        timer = Timer(const Duration(seconds: 10), () async {
          await WakelockPlus.disable();
          await _exitApplication();
        });
        autoExitTimer?.cancel();
        var delay = await Utils.showAlertDialog("定时关闭已到时,是否延迟关闭?",
            title: "延迟关闭", confirm: "延迟", cancel: "关闭", selectable: true);
        if (delay) {
          timer.cancel();
          delayAutoExit.value = true;
          showAutoExitSheet();
          setAutoExit();
        } else {
          delayAutoExit.value = false;
          await WakelockPlus.disable();
          await _exitApplication();
        }
      }
    });
  }
  Future<void> _exitApplication() async {
    final desktop = WindowsDesktopService.maybe;
    if (desktop != null) {
      await desktop.requestQuit();
    } else {
      exit(0);
    }
  }

  // 弹窗逻辑

  void refreshRoom() {
    // 同房间刷新保留斗鱼临时记录，浮层展示时间不重新计算。
    if (!_retainSuperChatHistory) superChats.clear();
    liveDanmaku.stop();

    loadData();
  }

  /// 可等待的同房间重载：副作用与 [refreshRoom] 一致，返回 [loadData] 完成信号，
  /// 供多直播间展示进行态、去重并感知失败，而不重建播放器/会话。
  Future<void> reloadRoomData() async {
    if (isClosed || _roomClosing) return;
    if (!_retainSuperChatHistory) superChats.clear();
    liveDanmaku.stop();
    await loadData();
  }

  /// 聊天栏始终滚动到底部
  bool _chatScrollScheduled = false;

  void _scheduleChatScroll() {
    // Embedded chat uses its own reversed list. Hidden/paused chat needs no work.
    if (embedded ||
        _roomClosing ||
        isClosed ||
        disableAutoScroll.value ||
        !scrollController.hasClients ||
        _chatScrollScheduled) {
      return;
    }
    _chatScrollScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _chatScrollScheduled = false;
      if (_roomClosing || isClosed || disableAutoScroll.value) return;
      chatScrollToBottom();
    });
  }

  void chatScrollToBottom() {
    if (scrollController.hasClients) {
      // 如果手动上拉过，就不自动滚动到底部
      if (disableAutoScroll.value) {
        return;
      }
      scrollController.jumpTo(scrollController.position.maxScrollExtent);
    }
  }

  /// 初始化弹幕接收事件
  void initDanmau() {
    final generation = _roomLoadGeneration;
    liveDanmaku.onMessage = (msg) {
      if (!isClosed && generation == _roomLoadGeneration) onWSMessage(msg);
    };
    liveDanmaku.onClose = (msg) {
      if (!isClosed && generation == _roomLoadGeneration) onWSClose(msg);
    };
    liveDanmaku.onReady = () {
      if (!isClosed && generation == _roomLoadGeneration) onWSReady();
    };
  }

  /// 每次发送生成一条 pending 记录，按 token 追踪「是否已上屏」。
  /// 旧实现用全局 _lastSentText/_lastSentEchoed 做文字比较，会被别人同文误伤。
  int _sendTokenSeq = 0;
  final Map<int, _PendingSend> _pendingSends = {};

  /// 接收到WebSocket信息
  void onWSMessage(LiveMessage msg) {
    if (isClosed || _roomClosing) return;
    if (msg.type == LiveMessageType.chat) {
      // 屏蔽直播间专属图片表情弹幕（弹幕设置 → 屏蔽图片表情，默认关闭）
      if (msg.isRoomEmoji &&
          AppSettingsController.instance.danmuBlockRoomEmoji.value) {
        return;
      }
      // 只有「服务端把我自己发的这条推回来」才算已上屏；别人发相同文字绝不影响。
      if (msg.isSelf) {
        for (final p in _pendingSends.values) {
          if (p.text == msg.message) {
            if (p.shown) {
              // 已经上屏过（本地补发或前一次回推），迟到的重复回推直接丢掉，避免重复
              return;
            }
            p.shown = true;
            break;
          }
        }
      }
      // 关键词屏蔽检查
      for (var keyword in AppSettingsController.instance.shieldList) {
        Pattern? pattern;
        if (Utils.isRegexFormat(keyword)) {
          String removedSlash = Utils.removeRegexFormat(keyword);
          try {
            pattern = RegExp(removedSlash);
          } catch (e) {
            // should avoid this during add keyword
            Log.d("弹幕屏蔽规则：正则格式错误");
          }
        } else {
          pattern = keyword;
        }
        if (pattern != null && msg.message.contains(pattern)) {
          return;
        }
      }

      _chatBuffer.add(msg, paused: disableAutoScroll.value);

      _scheduleChatScroll();
      if (!liveStatus.value || isBackground) {
        return;
      }

      // 表情弹幕：把富文本片段一起传下去，悬浮弹幕也能显示表情图（默认开启）
      final contentParts = msg.spans
          ?.map(
            (e) => e.isImage
                ? DanmakuContentPart.image(
                    e.imageUrl!.trim(),
                    scale: e.imageScale ?? 1,
                    ratio: e.imageRatio ?? 1,
                    fallbackText: e.fallbackText,
                  )
                : DanmakuContentPart.text(e.text ?? ""),
          )
          .toList();
      addDanmaku([
        DanmakuContentItem(
          msg.message,
          color: Color.fromARGB(
            255,
            msg.color.r,
            msg.color.g,
            msg.color.b,
          ),
          // 自己发的弹幕：库会自动加描边 + 强制占一条轨道（保证看得见）
          selfSend: msg.isSelf,
          imageUrls: msg.imageUrls,
          parts: (contentParts == null || contentParts.isEmpty)
              ? null
              : contentParts,
        ),
      ]);
    } else if (msg.type == LiveMessageType.online) {
      online.value = msg.data;
    } else if (msg.type == LiveMessageType.superChat) {
      final sc = msg.data as LiveSuperChatMessage;
      if (_addSuperChat(sc)) addOverlaySuperChat(sc);
    }
  }

  /// 全屏下的弹幕输入条是否显示（按回车或点控制条按钮唤起）
  var showDanmakuInput = false.obs;

  /// 进入/退出全屏（含系统 F11/ESC）时收起全屏输入框，避免输入框残留/焦点错乱
  @override
  void onFullScreenStateReset() {
    showDanmakuInput.value = false;
  }

  /// 正在输入弹幕（打字时控制条不要自动隐藏）
  bool danmakuTyping = false;

  /// 弹幕输入草稿：横竖屏切换/全屏进出时输入框会重建，靠它保留未发送内容
  var danmakuDraft = "".obs;

  /// 后台播放用的播放状态订阅
  StreamSubscription<bool>? _bgPlayingSubscription;

  /// 后台播放命令（媒体控件）订阅
  StreamSubscription<String>? _bgCommandsSubscription;

  /// 后台播放订阅/回写 generation：房间关闭或重载时自增，令旧回调失效
  int _bgSubscriptionGeneration = 0;

  /// 头像/图标异步读取结束后，只允许最新房间的元数据进入系统通知。
  int _bgMetadataGeneration = 0;

  /// 主播头像字节缓存（按 URL 去重，避免每次状态回写都重新拉图）
  Uint8List? _lastAvatarBytes;
  String? _lastAvatarUrl;

  /// 平台图标字节缓存（按平台 id 去重；资源来自 Site.logo）
  Uint8List? _lastPlatformIconBytes;
  String? _lastPlatformIconKey;

  /// 媒体控件上一台/下一台切换中，避免连点造成并发 resetRoom
  bool _backgroundRoomSwitching = false;

  /// 是否只播放声音
  bool _embeddedAudioOnly = false;
  bool get audioOnly => embedded
      ? _embeddedAudioOnly
      : AppSettingsController.instance.playerAudioOnly.value;
  bool _senderActive = true;
  int _senderLeaseGeneration = 0;
  Future<void> setSenderActive(bool active) async {
    _senderActive = active && !isClosed && !_roomClosing;
    _senderLeaseGeneration++;
    final sender = liveDanmaku;
    if (sender is LiveDanmakuSenderControl) {
      await (sender as LiveDanmakuSenderControl).setSenderActive(_senderActive);
    }
  }

  /// 按「允许后台播放」开关同步前台服务
  ///
  /// 关闭开关时立刻停服务（通知随之消失）；打开开关时如果正在播放就马上起服务。
  Future<void> syncBackgroundPlayback() async {
    if (isClosed || _roomClosing || embedded) return;
    final metadataGeneration = ++_bgMetadataGeneration;
    final roomGeneration = _roomLoadGeneration;
    if (!AppSettingsController.instance.playerBackgroundPlay.value) {
      await BackgroundPlayback.stop();
      return;
    }
    final room = detail.value;
    // 详情未到时不启动服务：此时开播时间未知，会显示 00:00/00:00。
    // loadData() 完成后再调用一次，保证第一次发布就带正确的开播时间。
    if (room == null) return;
    final user = room.userName;
    final title = room.title;
    final source = site.name;
    final startedAtMillis = (room.status && !room.isRecord)
        ? (int.tryParse(room.showTime ?? '') ?? 0) * 1000
        : 0;
    bool isCurrent() =>
        !isClosed &&
        !_roomClosing &&
        metadataGeneration == _bgMetadataGeneration &&
        roomGeneration == _roomLoadGeneration &&
        identical(room, detail.value) &&
        AppSettingsController.instance.playerBackgroundPlay.value;

    final avatarUrl = room.userAvatar;
    Uint8List? avatarBytes;
    if (avatarUrl.isNotEmpty) {
      if (avatarUrl == _lastAvatarUrl) {
        avatarBytes = _lastAvatarBytes;
      } else {
        avatarBytes = await _fetchImageBytes(avatarUrl);
        if (!isCurrent()) return;
        if (avatarBytes != null) {
          _lastAvatarUrl = avatarUrl;
          _lastAvatarBytes = avatarBytes;
        }
      }
    }
    final platformIconBytes = await _loadPlatformIconBytes();
    if (!isCurrent()) return;
    await BackgroundPlayback.start(
      title.isEmpty ? "正在后台播放" : title,
      artist: user,
      source: source,
      startedAtMillis: startedAtMillis,
      avatarBytes: avatarBytes,
      platformIconBytes: platformIconBytes,
    );
    // start 已携带完整元数据；不重复解码封面，也不让旧请求在切台后再次回写。
  }

  /// 读取当前平台的图标字节，供原生合成通知艺术图（失败返回 null，仅用头像）。
  Future<Uint8List?> _loadPlatformIconBytes() async {
    final key = site.id;
    if (_lastPlatformIconKey == key) return _lastPlatformIconBytes;
    try {
      final data = await rootBundle.load(site.logo);
      _lastPlatformIconKey = key;
      _lastPlatformIconBytes = data.buffer.asUint8List();
      return _lastPlatformIconBytes;
    } catch (e) {
      Log.logPrint('读取平台图标失败：$e');
      return null;
    }
  }

  /// 媒体通知「上一台/下一台」：在关注列表中正在直播的房间之间循环切换。
  Future<void> _switchBackgroundRoom(int step) async {
    if (isClosed || _roomClosing || embedded || _backgroundRoomSwitching) {
      return;
    }
    _backgroundRoomSwitching = true;
    try {
      final candidates = <({Site site, String roomId})>[];
      final seen = <String>{};
      for (final follow in FollowService.instance.liveList) {
        if (follow.liveStatus.value != 2) continue;
        final targetSite = Sites.allSites[follow.siteId];
        if (targetSite == null) continue;
        final key = '${follow.siteId}_${follow.roomId}';
        if (!seen.add(key)) continue;
        candidates.add((site: targetSite, roomId: follow.roomId));
      }
      final currentIndex = candidates.indexWhere(
        (item) => item.site.id == site.id && item.roomId == roomId,
      );
      final next = BackgroundPlaybackQueue.nextIndex(
        length: candidates.length,
        currentIndex: currentIndex,
        step: step,
      );
      if (next == null) return;
      final target = candidates[next];
      await resetRoom(target.site, target.roomId);
    } catch (e) {
      Log.logPrint('切换后台播放房间失败：$e');
    } finally {
      _backgroundRoomSwitching = false;
    }
  }

  /// 拉取主播头像字节，供原生解码成通知大图标（失败返回 null，回退无图）
  Future<Uint8List?> _fetchImageBytes(String url) async {
    try {
      final response = await app_http.HttpClient.instance.dio.get<List<int>>(
        url,
        options: Options(responseType: ResponseType.bytes),
      );
      final data = response.data;
      if (data == null || data.isEmpty) return null;
      return Uint8List.fromList(data);
    } catch (e) {
      Log.logPrint('获取主播头像失败：$e');
      return null;
    }
  }

  /// 加大 mpv 缓冲与网络超时，减少「卡一下就切线路」
  Future<void> applyNetworkBuffering() async {
    if (isClosed || _roomClosing) return;
    var platform = player.platform;
    if (platform is NativePlayer) {
      // 注意：不要设 cache / cache-secs —— Windows 版 mpv 会反复报
      // 「lavf: Failed to create file cache.」反而更不稳，实测去掉更好
      var options = {
        'demuxer-readahead-secs': '20',
        'demuxer-max-bytes': '64MiB',
        'demuxer-max-back-bytes': '32MiB',
        if (embedded) 'cache-on-disk': 'no',
        if (embedded) 'demuxer-seekable-cache': 'yes',
        'network-timeout': '30',
      };
      for (var entry in options.entries) {
        if (isClosed || _roomClosing) return;
        try {
          // 加超时：mpv 处于异常状态时 setProperty 可能一直不返回
          await platform
              .setProperty(entry.key, entry.value)
              .timeout(const Duration(seconds: 2));
        } catch (e) {
          Log.logPrint('设置 mpv 参数 ${entry.key} 失败：$e');
        }
      }
    }
  }

  /// 「只播放声音」：用 mpv 的 vid 属性关掉/恢复视频解码
  ///
  /// 只关解码、不动音频管线，所以画面消失但声音不断；
  /// 直播流一般没有独立音轨，清晰度会在 getPlayQualites() 里降到最低。
  Future<void> applyAudioOnly() async {
    if (isClosed || _roomClosing) return;
    var platform = player.platform;
    if (platform is NativePlayer) {
      try {
        await platform.setProperty('vid', audioOnly ? 'no' : 'auto');
      } catch (e) {
        Log.logPrint('切换只播放声音失败：$e');
      }
    }
    // 音频线路联动：开启时真正切到音频线路，关闭时回到视频线路
    if (audioLineIndex != null) {
      if (audioOnly && currentLineIndex != audioLineIndex) {
        changePlayLine(audioLineIndex!);
      } else if (!audioOnly && currentLineIndex == audioLineIndex) {
        changePlayLine(0);
      }
    }
  }

  /// 当前房间是否支持发送弹幕（由平台的弹幕实现决定）
  ///
  /// 必须是 Observable：房间加载 / 切换后能力可能变化，
  /// 若直接读 [liveDanmaku].canSendDanmaku，UI 不会自动刷新，
  /// 就会出现「要进出一次全屏才显示输入框」的问题。
  var canSendDanmaku = false.obs;

  /// 上次发送弹幕的时间（本地节流，避免撞平台风控）
  DateTime? _lastSendTime;

  /// 正在「静默抢回会话」自动重试（防止递归）
  bool _autoRecoveringSession = false;

  /// 正在发送的条数（并发上限 2，超出的静默忽略）
  int _sendingCount = 0;

  /// 斗鱼 dmjwt 快过期（或 [force] 时强制）先静默刷新登录态
  ///
  /// 成功返回 null；刷新失败会直接退出登录并返回提示文案。
  Future<String?> _refreshDouyuTokenIfNeeded({bool force = false}) async {
    if (site.id != Constant.kDouyu) {
      return null;
    }
    var service = DouyuAccountService.instance;
    if (!service.logined.value) {
      return null;
    }
    if (!force && !service.needRefreshToken) {
      return null;
    }
    Log.i("斗鱼 dmjwt 即将过期，静默刷新登录态");
    var ok = await service.refreshToken();
    if (ok) {
      var danmaku = liveDanmaku;
      if (danmaku is DouyuDanmaku) {
        danmaku.updateCookie(service.cookie);
      }
      return null;
    }
    Log.i("斗鱼 dmjwt 刷新失败，自动退出登录");
    service.logout();
    return "斗鱼登录已过期，请重新登录斗鱼";
  }

  /// 斗鱼「结果不确定」类错误：内容没被明确拒绝就按成功处理
  ///
  /// 356（服务端限流/对该条不置可否）和 8 秒没等到回执都属于这类，
  /// 官方客户端同样是发出去就不再管。
  bool _isSilentSuccess(String error) {
    if (site.id != Constant.kDouyu) {
      return false;
    }
    return error.contains("res=356") || error.contains("发送超时");
  }

  /// 发送弹幕：成功返回 null，失败返回可展示的原因
  Future<String?> sendDanmaku(String text) async {
    final senderGeneration = _senderLeaseGeneration;
    bool canContinue() =>
        !isClosed &&
        !_roomClosing &&
        _senderActive &&
        senderGeneration == _senderLeaseGeneration;
    if (!canContinue()) return "发送房间已切换或关闭";
    var message = text.trim();
    if (message.isEmpty) {
      return "弹幕内容不能为空";
    }
    // 兜底：超出平台字数上限就截断后发送，而不是整条被服务端拒绝
    var limit = danmakuMaxLength(site.id);
    var truncated = truncateDanmaku(message, limit);
    if (truncated != message) {
      Log.i("发送弹幕：超出上限（$limit 字），已截断");
      message = truncated;
    }
    if (!AppSettingsController.instance.playerSendDanmaku.value) {
      return "请先在「设置 - 播放设置」里打开「允许发送弹幕」";
    }
    if (!liveDanmaku.canSendDanmaku) {
      return "当前平台暂不支持发送弹幕";
    }
    var loginTip = _loginCheck();
    if (loginTip != null) {
      return loginTip;
    }
    var last = _lastSendTime;
    if (last != null && DateTime.now().difference(last).inSeconds < 2) {
      return "发送太快了，请稍后再试";
    }
    // 并发上限 2 条，再多就明确提示（绝不静默丢弃还当成功）
    if (_sendingCount >= 2) {
      Log.i("发送弹幕：已有 2 条在发送中，本次拒绝");
      return "发送太频繁，请稍候再试";
    }
    var tokenTip = await _refreshDouyuTokenIfNeeded();
    if (!canContinue()) return "发送房间已切换或关闭";
    if (tokenTip != null) {
      return tokenTip;
    }
    final huyaSessionGeneration = site.id == Constant.kHuya
        ? HuyaAccountService.instance.sessionGeneration
        : null;
    if (site.id == Constant.kHuya && liveDanmaku is HuyaDanmaku) {
      (liveDanmaku as HuyaDanmaku)
          .updateCookie(HuyaAccountService.instance.cookie);
    }
    // 先建 pending 记录（广播可能比回执先到，靠它判断“这条是否已上屏”）
    final pending = _PendingSend(message);
    final token = ++_sendTokenSeq;
    _pendingSends[token] = pending;
    _sendingCount++;
    String? error;
    try {
      error = await liveDanmaku.sendDanmaku(message);
      if (error != null) {
        Log.i(
            "发送弹幕[${site.id}][sendId=$token]首次失败：${LogSanitizer.text(error)}");
      }
      // 被其它设备顶掉登录态时：不弹任何提示，直接静默重连抢回会话再发一次
      if (canContinue() &&
          site.id == Constant.kDouyu &&
          error != null &&
          _isSessionLostError(error) &&
          !_autoRecoveringSession) {
        Log.i("发送失败（会话被接管），静默重新抢会话后自动重试");
        _autoRecoveringSession = true;
        try {
          await Future.delayed(const Duration(milliseconds: 300));
          if (!canContinue()) {
            _pendingSends.remove(token);
            return "发送房间已切换或关闭";
          }
          error = await liveDanmaku.sendDanmaku(message);
          Log.i("静默重试结果：${error == null ? "成功" : LogSanitizer.text(error)}");
        } finally {
          _autoRecoveringSession = false;
        }
        if (canContinue() && error != null && _isSessionLostError(error)) {
          // 还是不行：顺手强制刷新一次登录态（失败会自动退出登录），
          // 这样用户重新登录后下一条就能正常发
          var tip = await _refreshDouyuTokenIfNeeded(force: true);
          if (tip != null) {
            return tip;
          }
          // 刷新成功：用新 token 再发一次
          await Future.delayed(const Duration(milliseconds: 300));
          if (!canContinue()) {
            _pendingSends.remove(token);
            return "发送房间已切换或关闭";
          }
          error = await liveDanmaku.sendDanmaku(message);
          Log.i(
              "刷新登录态后重试结果：${error == null ? "成功" : LogSanitizer.text(error)}");
        }
      }
      // 只处理核心库明确识别的登录失效，普通业务异常不翻转账号状态。
      if (canContinue() &&
          error != null &&
          site.id == Constant.kHuya &&
          error.contains("登录已失效")) {
        final account = HuyaAccountService.instance;
        final generation = huyaSessionGeneration!;
        final recovered = generation == account.sessionGeneration &&
            await account.recoverSession();
        if (!canContinue()) {
          _pendingSends.remove(token);
          return "发送房间已切换或关闭";
        }
        if (generation != account.sessionGeneration) {
          error = "虎牙账号已更新，请重试发送";
        } else if (recovered) {
          if (liveDanmaku is HuyaDanmaku) {
            (liveDanmaku as HuyaDanmaku).updateCookie(account.cookie);
          }
          error = "虎牙登录状态已恢复，请重试发送";
        } else if (account.logined.value) {
          error = "虎牙登录状态暂无法确认，请稍后重试";
        } else {
          error = "虎牙登录已失效，请重新登录";
        }
      }
      // 斗鱼：356 / 超时属于「结果不确定」，按成功静默处理
      if (error != null && _isSilentSuccess(error)) {
        Log.i("发送结果不确定（${LogSanitizer.text(error)}），按成功静默处理");
        error = null;
      }
    } catch (e) {
      Log.i("发送弹幕[sendId=$token]异常：${LogSanitizer.text(e)}");
      error = "发送失败：$e";
    } finally {
      _sendingCount--;
    }
    if (!canContinue()) {
      _pendingSends.remove(token);
      return "发送房间已切换或关闭";
    }
    Log.i(
        "发送弹幕[${site.id}][sendId=$token]结果：${error == null ? "成功" : LogSanitizer.text(error)}");
    if (error == null) {
      _lastSendTime = DateTime.now();
      // 本地补发：1.2 秒内若没等到服务端把我这条推回来，就自己补一条上屏。
      // 按 token 判断、每条最多补一次，绝不受别人同文影响。
      Future.delayed(const Duration(milliseconds: 1200), () {
        if (!_pendingSends.containsKey(token)) {
          return;
        }
        if (!pending.shown) {
          Log.i("弹幕发送[sendId=$token] 服务端未回推，本地补发");
          onWSMessage(
            LiveMessage(
              type: LiveMessageType.chat,
              userName: _selfName(),
              message: message,
              color: LiveMessageColor.white,
              // 本地回显也要标成“自己发的”，否则滚动弹幕没有描边样式
              isSelf: true,
            ),
          );
          // onWSMessage 命中 pending 后会置 shown，这里兜底再置一次
          pending.shown = true;
        }
        // 再保留一段时间用于压掉迟到的服务端回推，然后回收
        Future.delayed(const Duration(seconds: 8), () {
          _pendingSends.remove(token);
        });
      });
    } else {
      // 发送失败：立即回收 pending，避免影响后续
      _pendingSends.remove(token);
    }
    return error;
  }

  /// 是否属于「登录态被顶/失效」类错误（这类才值得静默抢会话重试）
  bool _isSessionLostError(String error) {
    return error.contains("被接管") ||
        error.contains("已过期") ||
        error.contains("4205") ||
        error.contains("4206") ||
        error.contains("登录已在其它设备失效");
  }

  /// 自己发弹幕时用于本地回显的昵称
  String _selfName() {
    if (site.id == Constant.kHuya) {
      var nick = HuyaAccountService.instance.nickname;
      return nick.isNotEmpty ? nick : "我";
    }
    if (site.id == Constant.kDouyu) {
      return DouyuAccountService.instance.name.value;
    }
    if (site.id == Constant.kBiliBili) {
      return BiliBiliAccountService.instance.name.value;
    }
    return "我";
  }

  /// 未登录时返回提示，已登录返回 null
  String? _loginCheck() {
    if (site.id == Constant.kBiliBili &&
        !BiliBiliAccountService.instance.logined.value) {
      return "请先登录哔哩哔哩";
    }
    if (site.id == Constant.kDouyu &&
        !DouyuAccountService.instance.logined.value) {
      return "请先登录斗鱼";
    }
    if (site.id == Constant.kHuya &&
        !HuyaAccountService.instance.logined.value) {
      return "请先登录虎牙（发送弹幕需要登录态）";
    }
    return null;
  }

  /// 添加一条系统消息
  void addSysMsg(String msg) {
    _chatBuffer.add(
      LiveMessage(
        type: LiveMessageType.chat,
        userName: "LiveSysMessage",
        message: msg,
        color: LiveMessageColor.white,
      ),
      paused: disableAutoScroll.value,
    );
  }

  /// 接收到WebSocket关闭信息
  void onWSClose(String msg) {
    addSysMsg(msg);
  }

  /// WebSocket准备就绪
  void onWSReady() {
    addSysMsg("弹幕服务器连接正常");
    // 斗鱼的当前队列可补上连接前或断线时仍在展示的高能留言。
    if (_reloadSuperChatQueueOnReady) getSuperChatMessage();
  }

  int _roomLoadGeneration = 0;

  /// 让当前请求和异步播放回写立即失效，但保留发送器/播放器的有序关闭。
  /// 多房间移除时会先调用此方法，再等待发送器租约释放，避免旧详情在等待窗口写回。
  void invalidatePendingLoads() {
    if (isClosed) return;
    _roomLoadGeneration++;
    _bgSubscriptionGeneration++;
    _bgMetadataGeneration++;
    _senderLeaseGeneration++;
    _reconnectToken++;
  }

  /// 加载直播间信息
  Future<void> loadData() async {
    if (isClosed || _roomClosing) return;
    delaySourceChanging();
    final generation = ++_roomLoadGeneration;
    final requestedSite = site;
    final requestedRoomId = roomId;
    try {
      if (!embedded) SmartDialog.showLoading(msg: "");
      loadError.value = false;
      error = null;
      update();
      addSysMsg("正在读取直播间信息");
      var sw = Stopwatch()..start();
      final room =
          await requestedSite.liveSite.getRoomDetail(roomId: requestedRoomId);
      if (isClosed || generation != _roomLoadGeneration) return;
      detail.value = room;
      // 详情（含 showTime）就绪后补一次后台播放元数据同步，避免先以 0 开播时间起服务。
      if (!embedded && playerPlaying.value) {
        unawaited(syncBackgroundPlayback());
      }
      Log.i("房间加载耗时[${site.id}] 详情=${sw.elapsedMilliseconds}ms");
      sw.reset();

      if (site.id == Constant.kDouyin) {
        // 兼容旧 RoomID，保留特别关注和标签后再切换为当前 WebRid。
        final newRoomId = detail.value!.roomId;
        if (newRoomId != roomId) {
          await migrateFollowUserId(roomId, newRoomId);
          if (isClosed || generation != _roomLoadGeneration) return;
          rxRoomId.value = newRoomId;
        }
      }

      // 迁移后把最新状态同步回当前关注项，避免两边数据不一致。
      FollowService.instance.syncRoomStatus(
        siteId: site.id,
        requestedRoomId: roomId,
        detail: detail.value!,
      );

      getSuperChatMessage();

      addHistory();
      // 确认房间关注状态
      followed.value = DBService.instance.getFollowExist("${site.id}_$roomId");
      online.value = detail.value!.online;
      liveStatus.value = detail.value!.status || detail.value!.isRecord;
      // 换房间/重新加载时先复位，避免上一个直播间的大航海封面残留
      playUrlEmpty.value = false;
      if (liveStatus.value) {
        getPlayQualites();
      }
      if (detail.value!.isRecord) {
        addSysMsg("当前主播未开播，正在轮播录像");
      }
      addSysMsg("开始连接弹幕服务器");
      initDanmau();
      if (liveDanmaku is LiveDanmakuSenderControl) {
        await (liveDanmaku as LiveDanmakuSenderControl)
            .setSenderActive(_senderActive);
        if (isClosed || generation != _roomLoadGeneration) return;
      }
      liveDanmaku.start(detail.value?.danmakuData);
      Log.i("房间加载耗时[${site.id}] 弹幕连接=${sw.elapsedMilliseconds}ms");
      // 平台能力可能要到 start() 之后才明确，同步一次让输入框即时出现
      canSendDanmaku.value = liveDanmaku.canSendDanmaku;
      startLiveDurationTimer(); // 启动开播时长定时器
    } catch (e) {
      Log.logPrint(e);
      //SmartDialog.showToast(e.toString());
      if (isClosed || generation != _roomLoadGeneration) return;
      loadError.value = true;
      error = e is Error ? e : StateError(e.toString());
    } finally {
      if (!embedded && !isClosed && generation == _roomLoadGeneration) {
        SmartDialog.dismiss(status: SmartStatus.loading);
      }
    }
  }

  /// 初始化播放器
  void getPlayQualites() async {
    final generation = _roomLoadGeneration;
    final requestedSite = site;
    final requestedDetail = detail.value!;
    qualites.clear();
    currentQuality = -1;

    try {
      var playQualites =
          await requestedSite.liveSite.getPlayQualites(detail: requestedDetail);
      if (isClosed || generation != _roomLoadGeneration) return;

      if (playQualites.isEmpty) {
        SmartDialog.showToast("无法读取播放清晰度");
        return;
      }
      qualites.value = playQualites;
      var qualityLevel = await getQualityLevel();
      if (isClosed || generation != _roomLoadGeneration) return;
      if (audioOnly) {
        // 「只播放声音」：直接取最低清晰度，省电、省流量
        currentQuality = playQualites.length - 1;
      } else if (qualityLevel == 2) {
        //最高
        currentQuality = 0;
      } else if (qualityLevel == 0) {
        //最低
        currentQuality = playQualites.length - 1;
      } else {
        //中间值
        int middle = (playQualites.length / 2).floor();
        currentQuality = middle;
      }

      getPlayUrl();
    } catch (e) {
      if (isClosed || generation != _roomLoadGeneration) return;
      // B站的大航海/付费限定在 getPlayQualites 里抛出（没有 playurl）
      playUrlEmpty.value = e is CoreError && e.statusCode == 403;
      Log.logPrint(e);
      SmartDialog.showToast(e is CoreError ? e.message : "无法读取播放清晰度");
    }
  }

  Future<int> getQualityLevel() async {
    var qualityLevel = AppSettingsController.instance.qualityLevel.value;
    try {
      var connectivityResult = await (Connectivity().checkConnectivity());
      if (connectivityResult.first == ConnectivityResult.mobile) {
        qualityLevel =
            AppSettingsController.instance.qualityLevelCellular.value;
      }
    } catch (e) {
      Log.logPrint(e);
    }
    return qualityLevel;
  }

  Future<void> getPlayUrl() async {
    if (detail.value == null || qualites.isEmpty || currentQuality < 0) {
      return;
    }
    playUrlEmpty.value = false;
    currentQualityInfo.value = qualites[currentQuality].quality;
    // 关键：先拿到结果再覆盖状态。
    // 以前是「先 playUrls.clear() + 清空线路名」，取流一旦失败就直接 return，
    // 界面会变成「没有线路」且播放彻底停住 —— 也就是用户看到的"突然没线路了"。
    final generation = _roomLoadGeneration;
    final previousLines = playUrls.toList();
    try {
      var playUrl = await site.liveSite.getPlayUrls(
          detail: detail.value!, quality: qualites[currentQuality]);
      if (isClosed || generation != _roomLoadGeneration) return;
      if (playUrl.urls.isEmpty) {
        SmartDialog.showToast("无法读取播放地址");
        await replayWithPrevious(previousLines);
        return;
      }
      playUrls.value = playUrl.urls;
      playHeaders = playUrl.headers;
      audioLineIndex = playUrl.audioLineIndex;
    } catch (e) {
      if (isClosed || generation != _roomLoadGeneration) return;
      // 只有大航海/付费限定（403）才盖兜底封面
      playUrlEmpty.value = e is CoreError && e.statusCode == 403;
      Log.logPrint(e);
      SmartDialog.showToast(e is CoreError ? e.message : "无法读取播放地址");
      // 取流失败也不要让播放死掉：退回上一次拿到的地址继续播
      await replayWithPrevious(previousLines);
      return;
    }
    // 保留用户当前选择的线路；只有下标失效（首次加载 / 线路列表变了）时才自动选：
    // 「只播放声音」开启且平台有音频线路 → 优先音频线路
    if (currentLineIndex < 0 || currentLineIndex >= playUrls.length) {
      currentLineIndex =
          (audioOnly && audioLineIndex != null) ? audioLineIndex! : 0;
    }
    currentLineInfo.value = lineLabel(currentLineIndex);
    //重置错误次数
    mediaErrorRetryCount = 0;
    await initPlaylist();
  }

  /// 取流失败时的兜底：用上一次的地址继续播，避免播放直接死掉
  Future<void> replayWithPrevious(List<String> previousLines) async {
    if (playUrls.isEmpty && previousLines.isNotEmpty) {
      playUrls.value = previousLines;
    }
    if (playUrls.isEmpty) {
      currentLineInfo.value = "";
      return;
    }
    if (currentLineIndex < 0 || currentLineIndex >= playUrls.length) {
      currentLineIndex = 0;
    }
    currentLineInfo.value = lineLabel(currentLineIndex);
    await initPlaylist();
  }

  /// [fromUser] = 用户在界面上主动点的线路（内部自动跳线路时传 false）
  void changePlayLine(int index, {bool fromUser = false}) {
    // 模式跟着线路走：选音频线路 → 开「只播放声音」；选视频线路 → 关
    if (isClosed || _roomClosing) return;
    if (fromUser && audioLineIndex != null) {
      if (embedded) {
        _embeddedAudioOnly = index == audioLineIndex;
      } else {
        AppSettingsController.instance
            .setPlayerAudioOnly(index == audioLineIndex);
      }
    }
    currentLineIndex = index;
    //重置错误次数
    mediaErrorRetryCount = 0;
    setPlayer();
  }

  Future<void>? _playlistFuture;
  int _playlistRevision = 0;

  Future<void> initPlaylist() {
    if (isClosed || _roomClosing || playerClosing) return Future<void>.value();
    _playlistRevision++;
    delaySourceChanging();
    return _playlistFuture ??= runPlayerOperation(() async {
      await drainPlaybackDelay();
      try {
        var revision = -1;
        while (!isClosed &&
            !_roomClosing &&
            !playerClosing &&
            revision != _playlistRevision) {
          revision = _playlistRevision;
          await _initPlaylist(revision);
        }
      } finally {
        _playlistFuture = null;
      }
    });
  }

  Future<void> _initPlaylist(int revision) async {
    if (isClosed || _roomClosing) return;
    currentLineInfo.value = lineLabel(currentLineIndex);
    errorMsg.value = "";

    // 只把「当前线路」放进播放列表。
    // 以前把全部线路塞进 Playlist，mpv 在流结束/出错时会自动播放下一条 ——
    // 表现就是「没人操作却一直在切线路」（日志里每隔几秒换一个 CDN）。
    if (playUrls.isEmpty ||
        currentLineIndex < 0 ||
        currentLineIndex >= playUrls.length) {
      return;
    }
    var currentUrl = playUrls[currentLineIndex];
    if (AppSettingsController.instance.playerForceHttps.value) {
      currentUrl = currentUrl.replaceAll("http://", "https://");
    }
    final generation = _roomLoadGeneration;
    final mediaList = [Media(currentUrl, httpHeaders: playHeaders)];

    // 初始化播放器并设置 ao 参数
    await initializePlayer();
    bool isCurrent() =>
        !isClosed &&
        !_roomClosing &&
        !playerClosing &&
        generation == _roomLoadGeneration &&
        revision == _playlistRevision;
    if (!isCurrent()) return;

    // 加大 mpv 缓冲与网络超时：桌面端网络一抖就会卡顿 → 被判定线路失效 → 一直切线路，
    // 这里给足缓冲（在 open 之前设置才生效），不影响起播速度
    await applyNetworkBuffering();
    if (!isCurrent()) return;

    // 加超时：播放器异常/代理挂住时 open 可能一直不返回，导致界面卡死在"没有线路"
    var openWatch = Stopwatch()..start();
    firstFrameWatch = openWatch;
    Log.i("起播开始：${currentUrl.split("?").first}");
    final opening = runPlayerOperation(() => player.open(Playlist(mediaList)));
    try {
      await opening.timeout(const Duration(seconds: 12));
      Log.i("起播耗时：open=${openWatch.elapsedMilliseconds}ms");
    } catch (e) {
      if (isCurrent()) {
        Log.logPrint(e);
        SmartDialog.showToast("起播超时，正在重试");
      }
      // A timeout does not cancel a native call. Keep replacement and disposal
      // behind that call rather than opening the same player concurrently.
      await opening.catchError((Object _) {});
    }

    if (!isCurrent()) return;
    // 每次重新拉流后都要重新应用「只播放声音」（切线路/清晰度会重置）
    await applyAudioOnly();
    if (!isCurrent()) return;
    delaySourceReady();
    _lastOpenTime = retryClockNow;
    // 起播成功后（重新）启动画面卡死看门狗
    if (!embedded) _startStallWatchdog();
    // 起播成功说明已在播放，停掉关播开播轮询（若之前因关播在等）
    _stopLiveWaitPoll();
  }

  /// 用当前线路重新起播（播放列表里只有当前线路一条，所以直接重建播放列表）
  Future<void> setPlayer() async {
    await initPlaylist();
  }

  /// 直播流被正常断开后的重连计数（与 mediaError 的失败计数分开）
  int _streamEndReconnects = 0;

  /// 重连看门狗令牌：播放恢复或发起新重连时自增，让旧的看门狗失效
  int _reconnectToken = 0;

  /// 最近一次起播时间：用于判断"刚连上就被重置"（说明这条 CDN 不通，应立刻换线）
  DateTime? _lastOpenTime;

  /// 线路切换熔断记录：1 分钟内切换超过 6 次就停下来等网络恢复，
  /// 否则会出现「切线路→起播→立刻被重置→再切」的自激循环（实测每秒切好几次）
  final List<DateTime> _lineSwitchTimes = [];

  bool allowLineSwitch() {
    var now = retryClockNow;
    _lineSwitchTimes.removeWhere((t) => now.difference(t).inSeconds > 60);
    return _lineSwitchTimes.length < 6;
  }

  void recordLineSwitch() => _lineSwitchTimes.add(retryClockNow);

  /// 重连互斥：防止 mediaEnd / mediaError / 看门狗 并发重复打开播放器
  bool _replaying = false;

  /// 画面卡死看门狗。
  ///
  /// 主播「关播一下再重推」时，mpv 既不触发 completed 也不立刻 error，
  /// 只静默停在缓冲 → mediaEnd / mediaError 都不跑 → 不会自动重连。
  /// 这里每 _stallCheckInterval 检查一次，若「本该在播」却持续
  /// _stallTimeout 没有实际播放，就主动触发一次重连（复用取流重连逻辑）。
  Timer? _stallWatchdog;
  DateTime? _stallSince; // 「本该在播但实际没在播」的起始时间
  bool _stallReplaying = false; // 看门狗触发重连中，避免重复触发

  static const Duration _stallCheckInterval = Duration(seconds: 3);
  static const Duration _stallTimeout = Duration(seconds: 12);

  /// 判断当前是否「用户仍在看这个房间、需监控画面」：未关闭、未在切线路重连、非 embedded。
  /// 注意：这里**不再**要求 detail.status==true。主播关播时平台会返回 status=false，
  /// 若仍以它为条件，看门狗会在关播期间永远跳过 → 关播再开播救不回来。
  /// 是否「真的关了播」改由看门狗在触发时主动 getRoomDetail 复核判断（见 _triggerStallReconnect）。
  bool get _shouldBePlaying =>
      !isClosed &&
      !_roomClosing &&
      !playerClosing &&
      !_replaying &&
      !_stallReplaying;

  void _startStallWatchdog() {
    _stallWatchdog?.cancel();
    _stallSince = null;
    _stallWatchdog = Timer.periodic(_stallCheckInterval, (_) {
      if (isClosed || _roomClosing || playerClosing) {
        _stopStallWatchdog();
        return;
      }
      if (!_shouldBePlaying) {
        _stallSince = null;
        return;
      }
      if (playerPlaying.value) {
        _stallSince = null;
        return;
      }
      final now = DateTime.now();
      _stallSince ??= now;
      if (now.difference(_stallSince!) < _stallTimeout) return;
      Log.d("画面卡死看门狗：持续 ${_stallTimeout.inSeconds}s 未实际播放，复核直播状态");
      _stallSince = null;
      _triggerStallReconnect();
    });
  }

  void _stopStallWatchdog() {
    _stallWatchdog?.cancel();
    _stallWatchdog = null;
    _stallSince = null;
  }

  /// 看门狗触发的处置：先主动复核一次直播状态。
  /// - 若平台判定主播已关播（status=false）：画面本来就不该有，进入「开播轮询」等待主播重新开播；
  /// - 若仍在播但画面卡死：复用取流重连流程（换新地址重新起播）；
  ///   仍失败则交给 mediaEnd 内既有的 20 秒切线路看门狗处理。
  Future<void> _triggerStallReconnect() async {
    if (isClosed || _roomClosing || _stallReplaying) return;
    _stallReplaying = true;
    final generation = _roomLoadGeneration;
    try {
      // 先复核直播状态：主播「关播一下再重推」时，播放器静默缓冲但平台已返回 status=false，
      // 此时立刻重连只会拿到空地址/报错，应改为轮询等待其真正重新开播。
      bool liveNow = _isDetailLive();
      try {
        final room = await site.liveSite.getRoomDetail(roomId: roomId);
        if (isClosed || generation != _roomLoadGeneration) return;
        detail.value = room;
        liveNow = room.status;
      } catch (e) {
        Log.logPrint("看门狗复核直播状态失败：$e");
      }
      if (isClosed || generation != _roomLoadGeneration) return;
      if (!liveNow) {
        Log.d("画面卡死看门狗：平台显示主播已关播，进入开播轮询");
        _startLiveWaitPoll();
        return;
      }
      await player.pause();
      if (isClosed || generation != _roomLoadGeneration) return;
      await refreshUrlAndReplay();
    } catch (e) {
      Log.logPrint("看门狗重连异常：$e");
    } finally {
      _stallReplaying = false;
      _stallSince = null;
    }
  }

  /// detail 里记录的当前是否直播中（无 detail 时保守按 true，交给重连流程判断）
  bool _isDetailLive() => detail.value?.status ?? true;

  /// 关播后的开播轮询：主播临时关播再重推很常见，这里每隔 _liveWaitPollInterval
  /// 拉一次房间详情，一旦 status 变回 true 就立刻重新取流起播。最多轮询
  /// _liveWaitPollMax 次（约 10 分钟）后放弃，避免无限打扰；用户仍可手动刷新。
  Timer? _liveWaitPoll;
  static const Duration _liveWaitPollInterval = Duration(seconds: 18);
  static const int _liveWaitPollMax = 34;
  int _liveWaitPollCount = 0;

  void _startLiveWaitPoll() {
    if (embedded) return;
    if (_liveWaitPoll != null) return; // 已在轮询
    _liveWaitPollCount = 0;
    Log.d("开始开播轮询：每 ${_liveWaitPollInterval.inSeconds}s 检查一次，最多 $_liveWaitPollMax 次");
    _liveWaitPoll = Timer.periodic(_liveWaitPollInterval, (_) => _liveWaitPollTick());
  }

  void _stopLiveWaitPoll() {
    _liveWaitPoll?.cancel();
    _liveWaitPoll = null;
    _liveWaitPollCount = 0;
  }

  Future<void> _liveWaitPollTick() async {
    if (isClosed || _roomClosing) {
      _stopLiveWaitPoll();
      return;
    }
    _liveWaitPollCount += 1;
    if (_liveWaitPollCount > _liveWaitPollMax) {
      Log.d("开播轮询达到上限，停止（可手动刷新）");
      _stopLiveWaitPoll();
      return;
    }
    // 用户已切到别的房间/画质等触发重载：本次轮询作废
    final generation = _roomLoadGeneration;
    try {
      final room = await site.liveSite.getRoomDetail(roomId: roomId);
      if (isClosed || _roomClosing || generation != _roomLoadGeneration) return;
      detail.value = room;
      if (!room.status) return; // 还没开播，继续等
      Log.d("开播轮询：主播已重新开播，立即恢复播放");
      _stopLiveWaitPoll();
      await refreshUrlAndReplay();
    } catch (e) {
      Log.logPrint("开播轮询异常：$e");
    }
  }

  @override
  void mediaEnd() async {
    if (isClosed || _roomClosing) return;
    final generation = _roomLoadGeneration;
    super.mediaEnd();
    // 直播流被 CDN 正常断开（斗鱼大约每 300MB 断一次）或播放地址已过期。
    // 网页播放器每次都会重新向平台要一个「新地址」再连，这里照做：
    // 复用旧地址会因为 wsAuth 失效只拿到几十 KB，最后被误判成「线路坏了」而切线路。
    final delays = [0, 1, 2, 3, 5, 8, 15];
    var attempt = _streamEndReconnects;
    if (attempt >= delays.length) {
      attempt = delays.length - 1;
    }
    _streamEndReconnects += 1;
    Log.d("播放结束，${delays[attempt]}s 后重新取流并重连（第 $_streamEndReconnects 次）");
    await Future.delayed(Duration(seconds: delays[attempt]));
    if (isClosed || generation != _roomLoadGeneration) return;
    await refreshUrlAndReplay();

    // 看门狗：20 秒后仍未恢复播放，说明重连卡住/失败 → 换下一条线路或再试一次，
    // 避免停在"没有线路"的死状态。播放恢复/发起新重连时令牌变化，它自动失效。
    // 注意：要和重连互斥、熔断器保持一致，否则会和正在进行的重连打架。
    final token = ++_reconnectToken;
    Future.delayed(const Duration(seconds: 20), () {
      if (isClosed ||
          generation != _roomLoadGeneration ||
          token != _reconnectToken ||
          playerPlaying.value ||
          _replaying) {
        return;
      }
      if (!allowLineSwitch()) {
        Log.d("看门狗：1 分钟内切线路过多，暂停切换，20 秒后再试当前线路");
        Future.delayed(const Duration(seconds: 20), () => setPlayer());
        return;
      }
      Log.d("重连后 20 秒仍未播放，尝试切换线路");
      if (playUrls.length > 1 && currentLineIndex < playUrls.length - 1) {
        recordLineSwitch();
        changePlayLine(currentLineIndex + 1);
      } else {
        setPlayer();
      }
    });
  }

  /// 重新向平台请求播放地址，并用**当前线路**重连
  Future<void> refreshUrlAndReplay() async {
    if (isClosed || _roomClosing) return;
    // 互斥：避免多个失败回调并发取流/打开播放器，导致自己取消自己
    if (_replaying) {
      Log.d("上一次重连还没结束，跳过本次");
      return;
    }
    _replaying = true;
    try {
      if (detail.value == null || qualites.isEmpty || currentQuality < 0) {
        await setPlayer();
        return;
      }
      try {
        // getPlayUrl() 内部会重新请求取流接口并调用 initPlaylist()，
        // 同时保留当前线路（只有下标失效时才自动选）
        await getPlayUrl();
      } catch (e) {
        Log.logPrint(e);
        await setPlayer();
      }
    } finally {
      _replaying = false;
    }
  }

  /// 播放器当前是否真的在播放
  var playerPlaying = false.obs;

  /// 音频线路在 playUrls 里的下标（null = 当前平台没有音频线路）
  int? audioLineIndex;

  /// 线路名称：音频线路单独标注（带耳机）
  String lineLabel(int index) =>
      index == audioLineIndex ? "🎧 音频线路" : "线路${index + 1}";

  @protected
  DateTime get retryClockNow => DateTime.now();

  @protected
  Future<void> waitForMediaRetry(Duration duration) =>
      Future<void>.delayed(duration);

  int mediaErrorRetryCount = 0;
  int _lineSwitchCooldownSequence = 0;
  int? _lineSwitchCooldownOwner;
  int? _lineSwitchCooldownGeneration;

  bool _hasLineSwitchCooldownFor(int generation) =>
      _lineSwitchCooldownOwner != null &&
      _lineSwitchCooldownGeneration == generation;

  void _releaseLineSwitchCooldown(int owner) {
    if (_lineSwitchCooldownOwner != owner) return;
    _lineSwitchCooldownOwner = null;
    _lineSwitchCooldownGeneration = null;
  }

  Future<void> _retryAfterLineSwitchCooldown(int generation) async {
    final owner = ++_lineSwitchCooldownSequence;
    _lineSwitchCooldownOwner = owner;
    _lineSwitchCooldownGeneration = generation;
    try {
      await waitForMediaRetry(const Duration(seconds: 10));
      if (isClosed || _roomClosing || generation != _roomLoadGeneration) {
        return;
      }
      // Let a new media error own a fresh wait while setPlayer starts; the
      // finally path only clears this invocation's token, never its successor.
      _releaseLineSwitchCooldown(owner);
      await setPlayer();
    } finally {
      _releaseLineSwitchCooldown(owner);
    }
  }

  @override
  void mediaError(String error) async {
    if (isClosed || _roomClosing) return;
    final generation = _roomLoadGeneration;
    // Coalesce every same-generation error before mediaEnd or the other retry
    // branches can change counters, schedule another retry, or show a toast.
    if (_hasLineSwitchCooldownFor(generation)) return;
    super.mediaEnd();

    // 刚起播 3 秒内就被重置：大概率这条 CDN 在当前网络下不可用，
    // 不再对它重试（每秒一次的高频重连还会被 CDN 当成异常流量），直接换下一条线路
    final justOpened = _lastOpenTime != null &&
        retryClockNow.difference(_lastOpenTime!) < const Duration(seconds: 3);
    if (justOpened) {
      mediaErrorRetryCount = 0;
      if (!allowLineSwitch()) {
        // 熔断：短时间内已切太多次，停止切线路，等网络恢复后再试
        Log.d("1 分钟内切换线路过于频繁，暂停切换，10 秒后重试当前线路");
        errorMsg.value = "网络不稳定，正在等待恢复…";
        SmartDialog.showToast("网络不稳定，正在等待恢复");
        await _retryAfterLineSwitchCooldown(generation);
        return;
      }
      Log.d("起播后 3 秒内即被重置，直接切换线路");
      recordLineSwitch();
      if (playUrls.length - 1 <= currentLineIndex) {
        errorMsg.value = "播放失败";
        SmartDialog.showToast("播放失败:$error");
      } else {
        changePlayLine(currentLineIndex + 1);
      }
      return;
    }

    if (mediaErrorRetryCount < 4) {
      Log.d("播放失败，尝试第${mediaErrorRetryCount + 1}次刷新");
      // 重连间隔从 2 秒起（1 秒一次的高频重连容易被 CDN 限流）
      await waitForMediaRetry(
          Duration(seconds: (mediaErrorRetryCount + 1) * 2));
      if (isClosed || _roomClosing || generation != _roomLoadGeneration) return;
      mediaErrorRetryCount += 1;
      // 重试时也重新取一次地址（旧 token 可能已失效）
      await refreshUrlAndReplay();
      return;
    }

    // 重试与新地址都失败：重置计数，作为最后手段切到下一条线路
    mediaErrorRetryCount = 0;
    if (playUrls.length - 1 <= currentLineIndex) {
      errorMsg.value = "播放失败";
      SmartDialog.showToast("播放失败:$error");
    } else {
      changePlayLine(currentLineIndex + 1);
    }
  }

  /// 列表允许已到期的房间增量，浮层仍单独按 endTime 判断。
  bool _addSuperChat(LiveSuperChatMessage sc) {
    if (isClosed || _roomClosing) return false;
    if (!_retainSuperChatHistory && !sc.endTime.isAfter(superChatNow)) {
      return false;
    }
    removeSuperChats();
    if (sc.id.isNotEmpty) {
      final existingIndex = superChats.indexWhere((item) => item.id == sc.id);
      if (existingIndex >= 0) {
        final existing = superChats[existingIndex];
        if (site.id == "douyu" &&
            existing.message == _douyuVoicePlaceholderText &&
            sc.message.trim().isNotEmpty &&
            sc.message != _douyuVoicePlaceholderText) {
          final upgraded = LiveSuperChatMessage(
            id: sc.id,
            userName: sc.userName,
            face: sc.face,
            message: sc.message,
            price: sc.price,
            priceLabel: sc.priceLabel,
            startTime: existing.startTime,
            endTime: existing.endTime,
            backgroundColor: sc.backgroundColor,
            backgroundBottomColor: sc.backgroundBottomColor,
          );
          superChats[existingIndex] = upgraded;
          final overlayIndex =
              overlaySuperChats.indexWhere((item) => item.message.id == sc.id);
          if (overlayIndex >= 0) {
            final overlay = overlaySuperChats[overlayIndex];
            overlaySuperChats[overlayIndex] =
                OverlaySuperChat(upgraded, overlay.expireAt);
          }
        }
        return false;
      }
      if (!_seenSuperChatIds.add(sc.id)) return false;
    }
    superChats.add(sc);
    if (_retainSuperChatHistory) {
      if (superChats.length > superChatHistoryLimit) {
        superChats.removeRange(0, superChats.length - superChatHistoryLimit);
      }
    } else {
      _startOverlayScTimer();
    }
    return true;
  }

  /// 添加一条画面内 SC（已到期的不会加入）
  void addOverlaySuperChat(LiveSuperChatMessage sc, {int? maxSeconds}) {
    if (overlaySuperChats.any((e) => e.message == sc)) {
      return;
    }
    final now = superChatNow;
    final seconds = maxSeconds ?? overlaySuperChatSeconds;
    if (seconds <= 0 || !sc.endTime.isAfter(now)) {
      return;
    }
    final displayEnd = now.add(Duration(seconds: seconds));
    final expireAt = sc.endTime.isBefore(displayEnd) ? sc.endTime : displayEnd;
    overlaySuperChats.add(OverlaySuperChat(sc, expireAt));
    // 不做条数裁剪：每条 SC 10 秒后自己过期，并发条数天然有上限；
    // 渲染层放不下时会从顶部渐隐，不会再被硬裁掉
    _startOverlayScTimer();
  }

  /// 浮层按时过期，已接入 SC 平台的临时记录不维持清理定时器。
  void _startOverlayScTimer() {
    if (_overlayScTimer != null) {
      return;
    }
    _overlayScTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      final now = superChatNow;
      overlaySuperChats.removeWhere((e) => !e.expireAt.isAfter(now));
      removeSuperChats();
      if (overlaySuperChats.isEmpty && !_hasExpiringSuperChats) {
        _overlayScTimer?.cancel();
        _overlayScTimer = null;
      }
    });
  }

  /// 清空画面内 SC
  void clearOverlaySuperChats() {
    overlaySuperChats.clear();
    if (!_hasExpiringSuperChats) {
      _overlayScTimer?.cancel();
      _overlayScTimer = null;
    }
  }

  int? _superChatLoadGeneration;
  int? _superChatReloadGeneration;

  /// 读取SC
  void getSuperChatMessage() async {
    final generation = _roomLoadGeneration;
    final requestedRoomId = detail.value?.roomId;
    if (isClosed || _roomClosing || requestedRoomId == null) return;
    if (_superChatLoadGeneration == generation) {
      _superChatReloadGeneration = generation;
      return;
    }
    final requestedSite = site;
    _superChatLoadGeneration = generation;
    _superChatReloadGeneration = null;
    try {
      final sc = await requestedSite.liveSite
          .getSuperChatMessage(roomId: requestedRoomId);
      if (isClosed || _roomClosing || generation != _roomLoadGeneration) return;
      // 当前队列与实时消息合并去重；有效卡片只按剩余时间展示浮层。
      for (var item in sc) {
        if (_addSuperChat(item)) addOverlaySuperChat(item);
      }
    } catch (e) {
      if (isClosed || generation != _roomLoadGeneration) return;
      // 高能留言队列补取仅为尽力而为：接口常返回“系统繁忙”等业务错误，
      // 属可恢复降级，只记日志、不打扰用户；实时 SC 走弹幕 WebSocket，不受影响。
      Log.logPrint(e);
    } finally {
      // 旧房间请求结束时不能清掉新房间的加载标记。
      if (_superChatLoadGeneration == generation) {
        _superChatLoadGeneration = null;
        final reload = _superChatReloadGeneration == generation;
        _superChatReloadGeneration = null;
        if (reload &&
            !isClosed &&
            !_roomClosing &&
            generation == _roomLoadGeneration) {
          getSuperChatMessage();
        }
      }
    }
  }

  /// 已接入 SC 平台的记录到期后留在本次房间列表，由卡片显示「已结束」。
  void removeSuperChats() {
    if (_retainSuperChatHistory) return;
    final now = superChatNow;
    if (superChats.any((sc) => !sc.endTime.isAfter(now))) {
      superChats.removeWhere((sc) => !sc.endTime.isAfter(now));
    }
  }

  /// 添加历史记录
  void addHistory() {
    if (detail.value == null) {
      return;
    }
    var id = "${site.id}_$roomId";
    var history = DBService.instance.getHistory(id);
    if (history != null) {
      history.updateTime = DateTime.now();
    }
    history ??= History(
      id: id,
      roomId: roomId,
      siteId: site.id,
      userName: detail.value?.userName ?? "",
      face: detail.value?.userAvatar ?? "",
      updateTime: DateTime.now(),
    );

    DBService.instance.addOrUpdateHistory(history);
  }

  final Set<Future<void>> _followMigrations = {};

  /// 迁移整体交由关注服务接纳，避免退出截断后半段标签和删除写入。
  Future<void> migrateFollowUserId(
    String oldRoomId,
    String newRoomId,
  ) {
    if (_roomClosing || isClosed) return Future<void>.value();
    final task = FollowService.instance.migrateFollowUserId(
      siteId: site.id,
      oldRoomId: oldRoomId,
      newRoomId: newRoomId,
      userName: detail.value?.userName ?? '',
      userAvatar: detail.value?.userAvatar ?? '',
    );
    _followMigrations.add(task);
    return task.whenComplete(() => _followMigrations.remove(task));
  }

  /// 直播间所有布局的关注按钮都打开共用管理菜单。
  Future<void> showFollowManagement() async {
    final room = detail.value;
    if (room == null) return;
    final item = followedUser ??
        FollowUser(
          id: '${site.id}_$roomId',
          roomId: roomId,
          siteId: site.id,
          userName: room.userName,
          face: room.userAvatar,
          addTime: DateTime.now(),
        );
    if (!isFollowed) {
      item.liveStatus.value = room.status && !room.isRecord ? 2 : 1;
      item.liveStartTime = room.status && !room.isRecord ? room.showTime : null;
      item.lastLiveTime = room.lastLiveTime;
    }
    await FollowManagementSheet.show(item);
    followed.value = isFollowed;
  }

  void share() {
    if (detail.value == null) {
      return;
    }
    SharePlus.instance.share(ShareParams(uri: Uri.parse(detail.value!.url)));
  }

  void copyUrl() {
    if (detail.value == null) {
      return;
    }
    Utils.copyToClipboard(detail.value!.url);
    SmartDialog.showToast("已复制直播间链接");
  }

  /// 复制新生成的直播流
  void copyPlayUrl() async {
    // 未开播不复制
    if (!liveStatus.value) {
      return;
    }
    var playUrl = await site.liveSite
        .getPlayUrls(detail: detail.value!, quality: qualites[currentQuality]);
    if (playUrl.urls.isEmpty) {
      SmartDialog.showToast("无法读取播放地址");
      return;
    }
    Utils.copyToClipboard(playUrl.urls.first);
    SmartDialog.showToast("已复制播放直链");
  }

  /// 底部打开播放器设置
  void showDanmuSettingsSheet() {
    if (embedded || _roomClosing) return;
    Utils.showBottomSheet(
      title: "弹幕设置",
      child: ListView(
        padding: AppStyle.edgeInsetsA12,
        children: [
          DanmuSettingsView(
            danmakuController: danmakuController,
            // 哔哩哔哩、斗鱼、虎牙都有图片表情弹幕，都需要这个开关
            showRoomEmojiBlock: site.id == Constant.kBiliBili ||
                site.id == Constant.kDouyu ||
                site.id == Constant.kHuya,
            onTapDanmuShield: () {
              Get.back();
              showDanmuShield();
            },
          ),
        ],
      ),
    );
  }

  void showVolumeSlider(BuildContext targetContext) {
    if (embedded || _roomClosing) return;
    SmartDialog.showAttach(
      targetContext: targetContext,
      alignment: Alignment.topCenter,
      displayTime: const Duration(seconds: 3),
      maskColor: const Color(0x00000000),
      builder: (context) {
        return Container(
          decoration: BoxDecoration(
            borderRadius: AppStyle.radius12,
            color: Theme.of(context).cardColor,
          ),
          padding: AppStyle.edgeInsetsA4,
          child: Obx(
            () => SizedBox(
              width: 200,
              child: Slider(
                min: 0,
                max: 100,
                value: AppSettingsController.instance.playerVolume.value,
                onChanged: (newValue) {
                  player.setVolume(newValue);
                  AppSettingsController.instance.setPlayerVolume(newValue);
                },
              ),
            ),
          ),
        );
      },
    );
  }

  void showQualitySheet() {
    Utils.showBottomSheet(
      title: "切换清晰度",
      child: RadioGroup(
        groupValue: currentQuality,
        onChanged: (e) {
          Get.back();
          currentQuality = e ?? 0;
          getPlayUrl();
        },
        child: ListView.builder(
          itemCount: qualites.length,
          itemBuilder: (_, i) {
            var item = qualites[i];
            return RadioListTile(
              value: i,
              title: Text(item.quality),
            );
          },
        ),
      ),
    );
  }

  void showPlayUrlsSheet() {
    Utils.showBottomSheet(
      title: "切换线路",
      child: RadioGroup(
        groupValue: currentLineIndex,
        onChanged: (e) {
          Get.back();
          //currentLineIndex = i;
          //setPlayer();
          changePlayLine(e ?? 0, fromUser: true);
        },
        child: ListView.builder(
          itemCount: playUrls.length,
          itemBuilder: (_, i) {
            return RadioListTile(
              value: i,
              title: Text(lineLabel(i)),
              secondary: Text(
                i == audioLineIndex
                    ? "音频"
                    : (playUrls[i].contains(".flv") ? "FLV" : "HLS"),
              ),
            );
          },
        ),
      ),
    );
  }

  void showPlayerSettingsSheet() {
    if (embedded || _roomClosing) return;
    Utils.showBottomSheet(
      title: "画面尺寸",
      child: PlayerScaleModeSelector(
        onChanged: (_) => updateScaleMode(),
      ),
    );
  }

  void showDanmuShield() {
    TextEditingController keywordController = TextEditingController();

    void addKeyword() {
      if (keywordController.text.isEmpty) {
        SmartDialog.showToast("请输入关键词");
        return;
      }

      AppSettingsController.instance
          .addShieldList(keywordController.text.trim());
      keywordController.text = "";
    }

    Utils.showBottomSheet(
      title: "关键词屏蔽",
      child: ListView(
        padding: AppStyle.edgeInsetsA12,
        children: [
          TextField(
            controller: keywordController,
            decoration: InputDecoration(
              contentPadding: AppStyle.edgeInsetsH12,
              border: const OutlineInputBorder(),
              hintText: "请输入关键词",
              suffixIcon: TextButton.icon(
                onPressed: addKeyword,
                icon: const Icon(Icons.add),
                label: const Text("添加"),
              ),
            ),
            onSubmitted: (e) {
              addKeyword();
            },
          ),
          AppStyle.vGap12,
          Obx(
            () => Text(
              "已添加${AppSettingsController.instance.shieldList.length}个关键词（点击移除）",
              style: Get.textTheme.titleSmall,
            ),
          ),
          AppStyle.vGap12,
          Obx(
            () => Wrap(
              runSpacing: 12,
              spacing: 12,
              children: AppSettingsController.instance.shieldList
                  .map(
                    (item) => InkWell(
                      borderRadius: AppStyle.radius24,
                      onTap: () {
                        AppSettingsController.instance.removeShieldList(item);
                      },
                      child: Container(
                        decoration: BoxDecoration(
                          border: Border.all(color: Colors.grey),
                          borderRadius: AppStyle.radius24,
                        ),
                        padding: AppStyle.edgeInsetsH12.copyWith(
                          top: 4,
                          bottom: 4,
                        ),
                        child: Text(
                          item,
                          style: Get.textTheme.bodyMedium,
                        ),
                      ),
                    ),
                  )
                  .toList(),
            ),
          ),
        ],
      ),
    );
  }

  void showFollowUserSheet() {
    Utils.showBottomSheet(
      title: "关注列表",
      child: Obx(
        () => Stack(
          children: [
            RefreshIndicator(
              onRefresh: FollowService.instance.loadData,
              child: ListView.builder(
                itemCount: FollowService.instance.liveList.length,
                itemBuilder: (_, i) {
                  var item = FollowService.instance.liveList[i];
                  return Obx(
                    () => FollowUserItem(
                      item: item,
                      showManageAction: false,
                      playing: rxSite.value.id == item.siteId &&
                          rxRoomId.value == item.roomId,
                      onTap: () {
                        Get.back();
                        resetRoom(
                          Sites.allSites[item.siteId]!,
                          item.roomId,
                        );
                      },
                    ),
                  );
                },
              ),
            ),
            if (Platform.isLinux || Platform.isWindows || Platform.isMacOS)
              Positioned(
                right: 12,
                bottom: 12,
                child: Obx(
                  () => DesktopRefreshButton(
                    refreshing: FollowService.instance.updating.value,
                    onPressed: FollowService.instance.loadData,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  void showAutoExitSheet() {
    if (AppSettingsController.instance.autoExitEnable.value &&
        !delayAutoExit.value) {
      SmartDialog.showToast("已设置了全局定时关闭");
      return;
    }
    Utils.showBottomSheet(
      title: "定时关闭",
      child: ListView(
        children: [
          Obx(
            () => SwitchListTile(
              title: Text(
                "启用定时关闭",
                style: Get.textTheme.titleMedium,
              ),
              value: autoExitEnable.value,
              onChanged: (e) {
                autoExitEnable.value = e;

                setAutoExit();
                //controller.setAutoExitEnable(e);
              },
            ),
          ),
          Obx(
            () => ListTile(
              enabled: autoExitEnable.value,
              title: Text(
                "自动关闭时间：${autoExitMinutes.value ~/ 60}小时${autoExitMinutes.value % 60}分钟",
                style: Get.textTheme.titleMedium,
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () async {
                var value = await showTimePicker(
                  context: Get.context!,
                  initialTime: TimeOfDay(
                    hour: autoExitMinutes.value ~/ 60,
                    minute: autoExitMinutes.value % 60,
                  ),
                  initialEntryMode: TimePickerEntryMode.inputOnly,
                  builder: (_, child) {
                    return MediaQuery(
                      data: Get.mediaQuery.copyWith(
                        alwaysUse24HourFormat: true,
                      ),
                      child: child!,
                    );
                  },
                );
                if (value == null || (value.hour == 0 && value.minute == 0)) {
                  return;
                }
                var duration =
                    Duration(hours: value.hour, minutes: value.minute);
                autoExitMinutes.value = duration.inMinutes;
                AppSettingsController.instance
                    .setRoomAutoExitDuration(autoExitMinutes.value);
                //setAutoExitDuration(duration.inMinutes);
                setAutoExit();
              },
            ),
          ),
        ],
      ),
    );
  }

  void openNaviteAPP() async {
    var naviteUrl = "";
    var webUrl = "";
    if (site.id == Constant.kBiliBili) {
      naviteUrl = "bilibili://live/${detail.value?.roomId}";
      webUrl = "https://live.bilibili.com/${detail.value?.roomId}";
    } else if (site.id == Constant.kDouyin) {
      var args = detail.value?.danmakuData as DouyinDanmakuArgs;
      naviteUrl = "snssdk1128://webcast_room?room_id=${args.roomId}";
      webUrl = "https://live.douyin.com/${args.webRid}";
    } else if (site.id == Constant.kHuya) {
      var args = detail.value?.danmakuData as HuyaDanmakuArgs;
      naviteUrl =
          "yykiwi://homepage/index.html?banneraction=https%3A%2F%2Fdiy-front.cdn.huya.com%2Fzt%2Ffrontpage%2Fcc%2Fupdate.html%3Fhyaction%3Dlive%26channelid%3D${args.subSid}%26subid%3D${args.subSid}%26liveuid%3D${args.subSid}%26screentype%3D1%26sourcetype%3D0%26fromapp%3Dhuya_wap%252Fclick%252Fopen_app_guide%26&fromapp=huya_wap/click/open_app_guide";
      webUrl = "https://www.huya.com/${detail.value?.roomId}";
    } else if (site.id == Constant.kDouyu) {
      naviteUrl =
          "douyulink://?type=90001&schemeUrl=douyuapp%3A%2F%2Froom%3FliveType%3D0%26rid%3D${detail.value?.roomId}";
      webUrl = "https://www.douyu.com/${detail.value?.roomId}";
    }
    try {
      await launchUrlString(naviteUrl, mode: LaunchMode.externalApplication);
    } catch (e) {
      Log.logPrint(e);
      SmartDialog.showToast("无法打开APP，将使用浏览器打开");
      await launchUrlString(webUrl, mode: LaunchMode.externalApplication);
    }
  }

  Future<void> resetRoom(Site site, String roomId) async {
    if (isClosed || _roomClosing) return;
    if (this.site == site && this.roomId == roomId) {
      return;
    }

    delaySourceChanging();
    final generation = ++_roomLoadGeneration;
    rxSite.value = site;
    rxRoomId.value = roomId;
    detail.value = null;
    qualites.clear();
    playUrls.clear();
    currentQuality = -1;
    currentLineIndex = -1;
    currentQualityInfo.value = "";
    currentLineInfo.value = "";
    audioLineIndex = null;
    _reconnectToken++;
    _stopStallWatchdog();
    _stopLiveWaitPoll();
    _liveDurationTimer?.cancel();
    onFullScreenStateReset();

    // 清除全部消息
    liveDanmaku.stop();
    _chatBuffer.clear();
    _pendingSends.clear();
    _seenSuperChatIds.clear();
    superChats.clear();
    clearOverlaySuperChats();
    danmakuController?.clear();

    // 重新设置LiveDanmaku
    liveDanmaku = site.liveSite.getDanmaku();
    await setSenderActive(_senderActive);
    if (isClosed || generation != _roomLoadGeneration) return;
    canSendDanmaku.value = liveDanmaku.canSendDanmaku;

    // 停止播放
    await player.stop();

    // 刷新信息
    if (!isClosed && generation == _roomLoadGeneration) await loadData();
  }

  void copyErrorDetail() {
    Utils.copyToClipboard('''直播平台：${rxSite.value.name}
房间号：${rxRoomId.value}
错误信息：
${error?.toString()}
----------------
${error?.stackTrace}''');
    SmartDialog.showToast("已复制错误信息");
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);

    if (state == AppLifecycleState.paused || state == AppLifecycleState.hidden) {
      Log.d("进入后台");
      //进入后台，关闭弹幕
      danmakuController?.clear();
      isBackground = true;
      updateDelayBackground();
    } else
    //返回前台
    if (state == AppLifecycleState.resumed) {
      Log.d("返回前台");
      isBackground = false;
      updateDelayBackground();
    }
  }

  // 用于启动开播时长计算和更新的函数
  void startLiveDurationTimer() {
    // 未开播或缺少开播时间时，无法得知真实已播时长，显示为未知而非 00:00:00。
    if (!(detail.value?.status ?? false) || detail.value?.showTime == null) {
      liveDuration.value = "--:--:--";
      _liveDurationTimer?.cancel();
      return;
    }

    try {
      final startTimeStamp = int.parse(detail.value!.showTime!);
      String formatDuration() {
        final currentTimeStamp = DateTime.now().millisecondsSinceEpoch ~/ 1000;
        final durationInSeconds = currentTimeStamp - startTimeStamp;
        final hours = durationInSeconds ~/ 3600;
        final minutes = (durationInSeconds % 3600) ~/ 60;
        final seconds = durationInSeconds % 60;
        return '${hours.toString().padLeft(2, '0')}:${minutes.toString().padLeft(2, '0')}:${seconds.toString().padLeft(2, '0')}';
      }

      // 取消之前的定时器
      _liveDurationTimer?.cancel();
      // 立即写入一次，避免首秒前停留在旧值/占位值。
      liveDuration.value = formatDuration();
      // 创建新的定时器，每秒更新一次
      _liveDurationTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
        liveDuration.value = formatDuration();
      });
    } catch (e) {
      liveDuration.value = "--:--:--"; // 错误时显示 --:--:--
    }
  }

  bool _roomClosing = false;
  Future<void>? _roomCloseFuture;
  final Set<String> _roomCleanupDone = {};

  @override
  bool get closePlayerOnDelete => false;

  Future<void> closeRoom() {
    if (_roomCloseFuture != null) return _roomCloseFuture!;
    final completion = Completer<void>();
    _roomCloseFuture = completion.future;
    if (!_roomClosing) {
      _roomClosing = true;
      _roomLoadGeneration++;
      _bgSubscriptionGeneration++;
      _bgMetadataGeneration++;
      _senderLeaseGeneration++;
      _senderActive = false;
      _reconnectToken++;
    }
    _closeRoom().then(completion.complete,
        onError: (Object error, StackTrace stack) {
      _roomCloseFuture = null;
      completion.completeError(error, stack);
    });
    return completion.future;
  }

  Future<void> _closeRoom() async {
    Object? failure;
    StackTrace? failureStack;
    Future<void> attempt(String step, FutureOr<void> Function() cleanup) async {
      if (_roomCleanupDone.contains(step)) return;
      try {
        await cleanup();
        _roomCleanupDone.add(step);
      } catch (error, stack) {
        failure ??= error;
        failureStack ??= stack;
      }
    }

    await attempt('lifecycle', () {
      if (!isClosed) onDelete();
    });
    await attempt('playbackDelay', closePlaybackDelay);
    await attempt('autoScrollWorker', () => _autoScrollWorker?.dispose());
    await attempt('buffers', () {
      _chatBuffer.clear();
      _pendingSends.clear();
    });
    await attempt('observer', () => WidgetsBinding.instance.removeObserver(this));
    await attempt('scroll', () {
      scrollController.removeListener(scrollListener);
      scrollController.dispose();
    });
    await attempt('timers', () {
      autoExitTimer?.cancel();
      _liveDurationTimer?.cancel();
      _stopStallWatchdog();
      _stopLiveWaitPoll();
    });
    await attempt('superChats', () {
      _seenSuperChatIds.clear();
      superChats.clear();
      clearOverlaySuperChats();
    });
    await attempt('backgroundPlayback', () {
      if (!embedded) BackgroundPlayback.stop();
    });
    await Future.wait<void>([
      attempt('backgroundPlaying', () async {
        await _bgPlayingSubscription?.cancel();
      }),
      attempt('backgroundCommands', () async {
        await _bgCommandsSubscription?.cancel();
      }),
      attempt('sender', () => setSenderActive(false)),
      attempt('danmaku', liveDanmaku.stop),
      attempt('migrations', () async {
        await Future.wait(_followMigrations.toList());
      }),
      attempt('player', closePlayer),
    ]);
    if (_roomCleanupDone.contains('player')) danmakuController = null;
    if (failure != null) Error.throwWithStackTrace(failure!, failureStack!);
    WindowsDesktopService.maybe?.unregisterShutdownHook(this);
  }

  @override
  void onClose() {
    unawaited(closeRoom().catchError((Object error, StackTrace stack) {
      Log.logPrint('关闭直播间失败: $error');
    }));
    super.onClose();
  }
}
