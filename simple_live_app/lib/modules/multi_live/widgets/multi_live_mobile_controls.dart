import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:remixicon/remixicon.dart';
import 'package:simple_live_app/app/controller/app_settings_controller.dart';
import 'package:simple_live_app/app/sites.dart';
import 'package:simple_live_app/modules/live_room/live_room_controller.dart';
import 'package:simple_live_app/modules/live_room/player/player_controls.dart'
    show
        buildFullscreenBottomBar,
        buildFullscreenTopBar,
        buildLockButton,
        showDanmakuSettings,
        showLinesInfo,
        showQualitesInfo;
import 'package:simple_live_app/modules/live_room/player/player_scale_mode_selector.dart';
import 'package:simple_live_app/models/db/follow_user.dart';
import 'package:simple_live_app/services/follow_service.dart';
import 'package:simple_live_app/widgets/danmaku_input_bar.dart';

import '../session/multi_live_room_spec.dart';

import 'multi_live_room_tile.dart' show runMultiLiveAction;
import 'multi_live_view_model.dart';

/// Controls the enlarged room without owning or moving any player.
///
/// 外观与普通直播全屏共用 [buildFullscreenTopBar] / [buildFullscreenBottomBar] /
/// [buildLockButton]。右上角设置只放画面尺寸；弹幕、清晰度和线路继续使用普通直播控件。
class MultiLiveMobileControls extends StatefulWidget {
  const MultiLiveMobileControls(
      {super.key, required this.model, required this.roomId});

  final MultiLiveViewModel model;
  final String roomId;

  @override
  State<MultiLiveMobileControls> createState() =>
      _MultiLiveMobileControlsState();
}

class _MultiLiveMobileControlsState extends State<MultiLiveMobileControls> {
  Route<dynamic>? _panelRoute;
  final _refreshingFollows = false.obs;
  final _followError = RxnString();
  String? _volumeDragRoomId;
  double _volumeDragStartY = 0;
  double _volumeDragStartValue = 100;
  double _volumeDragValue = 100;
  bool _volumeDragging = false;

  MultiLiveTileData? get _room => widget.model.maximizedRoomId == widget.roomId
      ? widget.model.rooms.where((room) => room.id == widget.roomId).firstOrNull
      : null;

  LiveRoomController? get _controller =>
      widget.model.roomControllerFor(widget.roomId);

  @override
  void initState() {
    super.initState();
    widget.model.addListener(_modelChanged);
    _resetControllerState();
  }

  @override
  void didUpdateWidget(MultiLiveMobileControls oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.model, widget.model)) {
      oldWidget.model.removeListener(_modelChanged);
      widget.model.addListener(_modelChanged);
      _dismissPanel();
    }
    if (oldWidget.roomId != widget.roomId ||
        !identical(oldWidget.model, widget.model)) {
      _dismissPanel();
      _resetControllerState();
    }
  }

  /// 进入横屏（或切换到另一路）时从干净状态开始：控件隐藏、未锁定。
  void _resetControllerState() {
    final controller = _controller;
    if (controller == null) return;
    controller.hideControlsTimer?.cancel();
    controller.showControlsState.value = false;
    controller.lockControlsState.value = false;
  }

  void _modelChanged() {
    if (_room == null) _dismissPanel();
  }

  void _dismissPanel() {
    final route = _panelRoute;
    _panelRoute = null;
    if (route == null) return;
    // Remove only our own panel, after the current rebuild/navigation finishes.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (route.isActive) route.navigator?.removeRoute(route);
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  /// 面板打开期间不让控件层自动隐藏。
  void _pauseAutoHide() => _controller?.hideControlsTimer?.cancel();

  void _resumeAutoHide() {
    final controller = _controller;
    if (controller == null || !controller.showControlsState.value) return;
    if (_panelRoute != null) return;
    controller.resetHideControlsTimer();
  }

  /// 点击控件上的按钮后重新计时，避免操作过程中控件自己消失。
  void _keepControls() {
    final controller = _controller;
    if (controller == null || !controller.showControlsState.value) return;
    if (_panelRoute != null) return;
    controller.resetHideControlsTimer();
  }

  /// 右侧滑出的侧边栏；沿用自有路由，便于房间关闭或切换时精确收起。
  Future<T?> _showSidePanel<T>(WidgetBuilder builder) async {
    if (_panelRoute != null || _room == null) return null;
    _pauseAutoHide();
    final navigator = Navigator.of(context);
    final route = DialogRoute<T>(
      context: context,
      builder: (context) => Theme(
          data: ThemeData.dark(useMaterial3: true),
          child: TweenAnimationBuilder<Offset>(
              duration: const Duration(milliseconds: 200),
              curve: Curves.easeOut,
              tween: Tween<Offset>(begin: const Offset(1, 0), end: Offset.zero),
              builder: (context, offset, child) =>
                  FractionalTranslation(translation: offset, child: child),
              child: builder(context))),
      barrierColor: Colors.black54,
      barrierDismissible: true,
      barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
    );
    _panelRoute = route;
    try {
      return await navigator.push(route);
    } finally {
      if (identical(_panelRoute, route)) _panelRoute = null;
      if (mounted) _resumeAutoHide();
    }
  }

  Widget _panelHeader(BuildContext context, FollowService follows,
          {required bool disabled, required bool refreshing}) =>
      Padding(
        padding: const EdgeInsets.only(left: 16, right: 8),
        child: Row(children: [
          const Expanded(
              child:
                  Text('关注中开播', maxLines: 1, overflow: TextOverflow.ellipsis)),
          TextButton.icon(
              key: const ValueKey('mobile-fullscreen-follow-refresh'),
              onPressed: disabled ? null : () => _refreshFollows(follows),
              icon: refreshing
                  ? const SizedBox.square(
                      key: ValueKey('mobile-fullscreen-follow-refreshing'),
                      dimension: 18,
                      child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.refresh, size: 18),
              label: const Text('刷新')),
          IconButton(
              tooltip: '关闭面板',
              icon: const Icon(Icons.close),
              onPressed: () => Navigator.of(context).pop()),
        ]),
      );

  Future<void> _refreshFollows(FollowService follows) async {
    if (widget.model.busy ||
        follows.updating.value ||
        _refreshingFollows.value) {
      return;
    }
    _refreshingFollows.value = true;
    _followError.value = null;
    try {
      await follows.loadData();
    } catch (_) {
      if (mounted) _followError.value = '刷新失败，请稍后重试';
    } finally {
      if (mounted) _refreshingFollows.value = false;
    }
  }

  Widget _roomAvatar(FollowUser room) {
    final fallback = CircleAvatar(
      key: ValueKey('mobile-fullscreen-avatar-fallback:${room.id}'),
      radius: 20,
      backgroundColor: Colors.white24,
      child: const Icon(Icons.person_outline, size: 22),
    );
    final url = room.face.trim();
    if (url.isEmpty) return fallback;
    return ClipOval(
      child: Image.network(
        url,
        key: ValueKey('mobile-fullscreen-avatar:${room.id}'),
        width: 40,
        height: 40,
        cacheWidth: 80,
        fit: BoxFit.cover,
        excludeFromSemantics: true,
        errorBuilder: (_, __, ___) => fallback,
      ),
    );
  }

  String? _openedRoomId(MultiLiveRoomSpec spec) {
    for (final room in widget.model.rooms) {
      final controller = widget.model.roomControllerFor(room.id);
      if (controller?.site.id == spec.siteId &&
          (controller?.pRoomId == spec.roomId ||
              controller?.roomId == spec.roomId)) {
        return room.id;
      }
    }
    return null;
  }

  Future<void> _showWindows() async {
    final follows = FollowService.instance;
    _followError.value = null;
    final choice = await _showSidePanel<_WindowChoice>((context) {
      final width = MediaQuery.sizeOf(context).width;
      return Align(
        alignment: Alignment.centerRight,
        child: SizedBox(
          width: width < 360 ? width * .86 : 320,
          height: double.infinity,
          child: Material(
            color: const Color(0xff1c1c1e),
            child: SafeArea(
              left: false,
              child: ListenableBuilder(
                listenable: widget.model,
                builder: (context, _) => Obx(() {
                  final refreshing =
                      follows.updating.value || _refreshingFollows.value;
                  final disabled = widget.model.busy || refreshing;
                  final rooms = follows.liveList.toList();
                  final error = _followError.value;
                  return Column(children: [
                    _panelHeader(context, follows,
                        disabled: disabled, refreshing: refreshing),
                    if (error != null)
                      Padding(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 16, vertical: 4),
                          child: Text(error)),
                    Expanded(
                      child: rooms.isEmpty
                          ? const Center(
                              child: Padding(
                                  padding: EdgeInsets.all(16),
                                  child: Text('暂无正在直播的关注主播',
                                      textAlign: TextAlign.center)))
                          : ListView(
                              padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                              children: [
                                  for (final room in rooms)
                                    _windowTile(context, room,
                                        disabled: disabled),
                                ]),
                    ),
                    // 底部入口固定，不随关注列表滚动。
                    const Divider(height: 1),
                    ListTile(
                        key: const ValueKey('mobile-fullscreen-back-to-split'),
                        leading: const Icon(Icons.grid_view),
                        title: const Text('回到双开布局',
                            maxLines: 1, overflow: TextOverflow.ellipsis),
                        onTap: disabled
                            ? null
                            : () => Navigator.of(context)
                                .pop(const _WindowChoice(null))),
                  ]);
                }),
              ),
            ),
          ),
        ),
      );
    });
    if (!mounted ||
        choice == null ||
        _room == null ||
        widget.model.busy ||
        follows.updating.value ||
        _refreshingFollows.value) {
      return;
    }
    final spec = choice.spec;
    if (spec == null) {
      widget.model.maximizeRoom(null);
    } else {
      final id = _openedRoomId(spec);
      if (id != null) {
        widget.model.selectRoom(id);
        widget.model.maximizeRoom(id);
      } else {
        await _action(() => widget.model.replaceSpec(widget.roomId, spec));
      }
    }
  }

  Widget _windowTile(BuildContext context, FollowUser room,
      {required bool disabled}) {
    final spec = MultiLiveRoomSpec(
        siteId: room.siteId, roomId: room.roomId, streamerName: room.userName);
    final opened = _openedRoomId(spec);
    final site = Sites.allSites[room.siteId]?.name ?? room.siteId;
    return Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Material(
            key: ValueKey('mobile-fullscreen-follow:${room.id}'),
            color: opened == widget.roomId ? Colors.white24 : Colors.white10,
            borderRadius: BorderRadius.circular(12),
            child: InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: disabled
                    ? null
                    : () => Navigator.of(context).pop(_WindowChoice(spec)),
                child: Padding(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                    child: Row(children: [
                      _roomAvatar(room),
                      const SizedBox(width: 10),
                      Expanded(
                          child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                            Text(room.userName,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                    fontSize: 14,
                                    fontWeight: FontWeight.w600,
                                    color: Colors.white)),
                            const SizedBox(height: 2),
                            Text('$site · ${opened != null ? '已打开' : '直播中'}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                    fontSize: 12, color: Colors.white70)),
                          ])),
                      const SizedBox(width: 4),
                      Icon(
                          opened != null
                              ? Icons.check_circle
                              : Icons.chevron_right,
                          size: 18,
                          color: Colors.white70),
                    ])))));
  }

  Future<void> _action(Future<void> Function() action) {
    _keepControls();
    return runMultiLiveAction(context, () async {
      if (_room != null) await action();
    });
  }

  void _press(VoidCallback action) {
    _keepControls();
    action();
  }

  Future<void> _showScaleSettings() async {
    await _showSidePanel<void>((context) {
      final width = MediaQuery.sizeOf(context).width;
      return Align(
        alignment: Alignment.centerRight,
        child: SizedBox(
          width: width < 360 ? width : 360,
          height: double.infinity,
          child: Material(
            color: const Color(0xff1c1c1e),
            child: SafeArea(
              left: false,
              child: Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.only(left: 16, right: 8),
                    child: Row(
                      children: [
                        const Expanded(child: Text('画面设置')),
                        IconButton(
                          tooltip: '关闭设置',
                          onPressed: () => Navigator.of(context).pop(),
                          icon: const Icon(Icons.close),
                        ),
                      ],
                    ),
                  ),
                  const Divider(height: 1),
                  const Expanded(
                    child: PlayerScaleModeSelector(showHeading: true),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    });
  }

  double _normalizedVolume(double value) =>
      value.isFinite ? value.clamp(0, 100).toDouble() : 100;

  void _startVolumeDrag(DragStartDetails details) {
    final room = _room;
    if (room == null || _controller?.lockControlsState.value == true) return;
    _keepControls();
    _volumeDragRoomId = room.id;
    _volumeDragStartY = details.globalPosition.dy;
    _volumeDragStartValue = _normalizedVolume(room.volume);
    setState(() {
      _volumeDragValue = _volumeDragStartValue;
      _volumeDragging = true;
    });
  }

  void _updateVolumeDrag(DragUpdateDetails details) {
    final roomId = _volumeDragRoomId;
    if (roomId == null ||
        roomId != widget.roomId ||
        _controller?.lockControlsState.value == true ||
        !_isRoomOpen(roomId)) {
      return;
    }

    final height = MediaQuery.sizeOf(context).height;
    if (height <= 0) return;
    // Like the standard player: a half-screen vertical travel covers 0–100%.
    final change =
        (_volumeDragStartY - details.globalPosition.dy) / (height * .5) * 100;
    final raw = (_volumeDragStartValue + change).clamp(0, 100).toDouble();
    final value = ((raw / 5).round() * 5).toDouble();
    if (value == _volumeDragValue) return;
    setState(() => _volumeDragValue = value);
    unawaited(_setRoomVolume(roomId, value));
  }

  bool _isRoomOpen(String id) =>
      widget.model.rooms.any((room) => room.id == id);

  Future<void> _setRoomVolume(String id, double value) =>
      runMultiLiveAction(context, () async {
        if (_isRoomOpen(id)) await widget.model.setVolume(id, value);
      });

  void _endVolumeDrag() {
    if (!_volumeDragging) return;
    _volumeDragRoomId = null;
    _volumeDragStartValue = _volumeDragValue;
    setState(() => _volumeDragging = false);
    _keepControls();
  }

  void _exitFullscreen() {
    _keepControls();
    widget.model.maximizeRoom(null);
  }

  /// 多开房间的发送权由工作区管理：先确保放大的是选中房间，再走工作区发送。
  Future<String?> _sendDanmaku(String text) {
    final model = widget.model;
    final id = widget.roomId;
    if (model.selectedRoomId != id) model.selectRoom(id);
    return model.sendDanmaku(id, text,
        isCurrent: () =>
            mounted && model.maximizedRoomId == id && _room != null);
  }

  @override
  void dispose() {
    widget.model.removeListener(_modelChanged);
    _dismissPanel();
    // 控件层不再持有房间控制器时，别让它遗留的自动隐藏定时器继续跑。
    _controller?.hideControlsTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
      listenable: widget.model,
      builder: (context, _) {
        final room = _room;
        final controller = _controller;
        // 没有真实房间控制器时不显示控件层：普通直播的控件与面板都依赖它。
        // 等系统真正切到横屏后再布局完整底栏，避免旋转过渡期按竖屏宽度排版。
        if (room == null ||
            controller == null ||
            MediaQuery.orientationOf(context) != Orientation.landscape) {
          return const SizedBox.shrink();
        }
        final model = widget.model;
        final padding = MediaQuery.paddingOf(context);
        final size = MediaQuery.sizeOf(context);
        final mobile = Platform.isAndroid || Platform.isIOS;
        return Stack(fit: StackFit.expand, children: [
          GestureDetector(
              key: const ValueKey('mobile-fullscreen-touch'),
              behavior: HitTestBehavior.opaque,
              onTap: controller.onTap,
              child: const SizedBox.expand()),
          Obx(() {
            final visible = controller.showControlsState.value &&
                !controller.lockControlsState.value;
            final showDanmakuInput = mobile &&
                AppSettingsController.instance.playerSendDanmaku.value &&
                controller.canSendDanmaku.value;
            return Stack(fit: StackFit.expand, children: [
              if (visible)
                const SizedBox.shrink(
                    key: ValueKey('mobile-fullscreen-controls')),
              buildFullscreenTopBar(
                  padding: padding,
                  visible: visible,
                  onBack: _exitFullscreen,
                  title: Text(room.displayTitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style:
                          const TextStyle(color: Colors.white, fontSize: 16)),
                  actions: [
                    IconButton(
                        key: const ValueKey('mobile-fullscreen-screenshot'),
                        tooltip: '截图',
                        onPressed: () => _press(controller.saveScreenshot),
                        icon: const Icon(Icons.camera_alt_outlined,
                            color: Colors.white, size: 24)),
                    IconButton(
                        key: const ValueKey('mobile-fullscreen-windows'),
                        tooltip: '窗口',
                        onPressed: _showWindows,
                        icon: const Icon(Icons.window, color: Colors.white)),
                    IconButton(
                        key: const ValueKey('mobile-fullscreen-settings'),
                        tooltip: '画面设置',
                        onPressed: () => _action(_showScaleSettings),
                        icon: const Icon(Icons.more_horiz,
                            color: Colors.white, size: 24)),
                  ]),
              buildFullscreenBottomBar(
                  padding: padding,
                  visible: visible,
                  children: [
                    // 隐藏时不布局完整按钮行，避免旋转与大字号下的离屏溢出。
                    if (!visible) const SizedBox(height: 48),
                    if (visible) ...[
                      IconButton(
                          key: const ValueKey('mobile-fullscreen-reload'),
                          tooltip: '刷新本路直播',
                          icon: room.reloading
                              ? const SizedBox.square(
                                  dimension: 20,
                                  child:
                                      CircularProgressIndicator(strokeWidth: 2))
                              : const Icon(Remix.refresh_line,
                                  color: Colors.white),
                          onPressed: model.busy || room.reloading
                              ? null
                              : () => _action(() => model.reloadRoom(room.id))),
                      IconButton(
                          key: const ValueKey('mobile-fullscreen-danmaku'),
                          tooltip: room.danmakuVisible ? '关闭本路弹幕' : '开启本路弹幕',
                          isSelected: room.danmakuVisible,
                          icon: ImageIcon(
                              AssetImage(room.danmakuVisible
                                  ? 'assets/icons/icon_danmaku_close.png'
                                  : 'assets/icons/icon_danmaku_open.png'),
                              size: 24,
                              color: Colors.white),
                          onPressed: model.busy
                              ? null
                              : () =>
                                  _press(() => model.toggleDanmaku(room.id))),
                      IconButton(
                          key: const ValueKey(
                              'mobile-fullscreen-danmaku-setting'),
                          tooltip: '弹幕设置',
                          onPressed: () =>
                              _press(() => showDanmakuSettings(controller)),
                          icon: const ImageIcon(
                              AssetImage(
                                  'assets/icons/icon_danmaku_setting.png'),
                              size: 24,
                              color: Colors.white)),
                      Padding(
                          padding: const EdgeInsets.only(left: 8),
                          child: Obx(() => Text(
                                controller.liveDuration.value,
                                key: const ValueKey(
                                    'mobile-fullscreen-duration'),
                                style: const TextStyle(
                                    fontSize: 14, color: Colors.white),
                              ))),
                      // 输入框只占中间剩下的空间，与普通横屏一致。
                      if (showDanmakuInput)
                        Expanded(
                            child: Padding(
                                padding:
                                    const EdgeInsets.symmetric(horizontal: 12),
                                child: DanmakuInputBar(
                                  key: const ValueKey(
                                      'mobile-fullscreen-danmaku-input'),
                                  controller: controller,
                                  overlay: true,
                                  compact: true,
                                  send: _sendDanmaku,
                                )))
                      else
                        const Spacer(),
                      TextButton(
                          key: const ValueKey('mobile-fullscreen-quality'),
                          onPressed: () =>
                              _press(() => showQualitesInfo(controller)),
                          child: Obx(() => Text(
                                controller.currentQualityInfo.value,
                                style: const TextStyle(
                                    color: Colors.white, fontSize: 15),
                              ))),
                      TextButton(
                          key: const ValueKey('mobile-fullscreen-line'),
                          onPressed: () =>
                              _press(() => showLinesInfo(controller)),
                          child: Obx(() => Text(
                                controller.currentLineInfo.value,
                                style: const TextStyle(
                                    color: Colors.white, fontSize: 15),
                              ))),
                      IconButton(
                          key: const ValueKey('mobile-fullscreen-exit'),
                          tooltip: '退出横屏',
                          onPressed: _exitFullscreen,
                          icon: const Icon(Remix.fullscreen_exit_fill,
                              color: Colors.white)),
                    ],
                  ]),
              Positioned(
                  key: const ValueKey('mobile-fullscreen-volume-gesture'),
                  top: size.height * .25,
                  bottom: size.height * .25,
                  right: 0,
                  width: size.width * .5,
                  child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: controller.onTap,
                      onVerticalDragStart: _startVolumeDrag,
                      onVerticalDragUpdate: _updateVolumeDrag,
                      onVerticalDragEnd: (_) => _endVolumeDrag(),
                      onVerticalDragCancel: _endVolumeDrag,
                      child: const SizedBox.expand())),
              // 右侧锁定
              AnimatedPositioned(
                  top: 0,
                  bottom: 0,
                  right: visible ? padding.right + 12 : -(64 + padding.right),
                  duration: const Duration(milliseconds: 200),
                  child: buildLockButton(controller)),
              // 左侧锁定
              AnimatedPositioned(
                  top: 0,
                  bottom: 0,
                  left: visible ? padding.left + 12 : -(64 + padding.right),
                  duration: const Duration(milliseconds: 200),
                  child: buildLockButton(controller)),
              if (_volumeDragging)
                IgnorePointer(
                    child: Center(
                        child: Container(
                            key: const ValueKey(
                                'mobile-fullscreen-volume-feedback'),
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                                color: Colors.black87,
                                borderRadius: BorderRadius.circular(12)),
                            child: Text('当前房间音量 ${_volumeDragValue.round()}%',
                                style: const TextStyle(
                                    fontSize: 18, color: Colors.white))))),
            ]);
          }),
        ]);
      });
}

class _WindowChoice {
  const _WindowChoice(this.spec);
  final MultiLiveRoomSpec? spec;
}
