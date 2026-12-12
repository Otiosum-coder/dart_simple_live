import 'dart:async';

import 'package:canvas_danmaku/utils/emoji_image_cache.dart';
import 'utils/emoji_font.dart';
import 'package:canvas_danmaku/utils/utils.dart';
import 'package:flutter/material.dart';
import 'models/danmaku_item.dart';
import 'scroll_danmaku_painter.dart';
import 'special_danmaku_painter.dart';
import 'static_danmaku_painter.dart';
import 'danmaku_controller.dart';
import 'models/danmaku_option.dart';
import '/models/danmaku_content_item.dart';
import 'dart:math';

class DanmakuScreen extends StatefulWidget {
  // 创建Screen后返回控制器
  final Function(DanmakuController) createdController;
  final DanmakuOption option;

  const DanmakuScreen({
    required this.createdController,
    required this.option,
    super.key,
  });

  @override
  State<DanmakuScreen> createState() => _DanmakuScreenState();
}

class _DanmakuScreenState extends State<DanmakuScreen>
    with TickerProviderStateMixin, WidgetsBindingObserver {
  /// 视图宽度
  double _viewWidth = 0;

  /// 弹幕控制器
  late DanmakuController _controller;

  /// 弹幕动画控制器
  late AnimationController _animationController;

  /// 静态弹幕动画控制器
  late AnimationController _staticAnimationController;

  /// 弹幕配置
  DanmakuOption _option = DanmakuOption();

  /// 滚动弹幕
  final List<DanmakuItem> _scrollDanmakuItems = [];

  /// 顶部弹幕
  final List<DanmakuItem> _topDanmakuItems = [];

  /// 底部弹幕
  final List<DanmakuItem> _bottomDanmakuItems = [];

  /// 高级弹幕
  final List<DanmakuItem> _specialDanmakuItems = [];

  /// 弹幕高度
  late double _danmakuHeight;

  /// 弹幕轨道数
  int _trackCount = 0;

  /// 弹幕轨道位置
  final List<double> _trackYPositions = [];

  late final _random = Random();

  /// 内部计时器
  int get _tick => _stopwatch.elapsedMilliseconds;

  final _stopwatch = Stopwatch();

  /// 运行状态
  bool _running = true;
  Timer? _cleanupTimer;

  void _clearItems(List<DanmakuItem> items) {
    for (final item in items) {
      item.dispose();
    }
    items.clear();
  }

  void _removeItems(
      List<DanmakuItem> items, bool Function(DanmakuItem) expired) {
    items.removeWhere((item) {
      if (!expired(item)) return false;
      item.dispose();
      return true;
    });
  }

  final _emojiFrames = ValueNotifier<int>(0);
  late final _emojiImageCache = EmojiImageCache(
    onChanged: () {
      if (mounted) _emojiFrames.value++;
    },
  );

  @override
  void initState() {
    super.initState();
    // 计时器初始化
    _startTick();
    _option = widget.option;
    _controller = DanmakuController(
      onAddDanmaku: addDanmaku,
      onUpdateOption: updateOption,
      onPause: pause,
      onResume: resume,
      onClear: clearDanmakus,
    );
    _controller.option = _option;
    widget.createdController.call(_controller);

    _animationController = AnimationController(
      vsync: this,
      duration: Duration(seconds: _option.duration),
    )..repeat();

    _staticAnimationController = AnimationController(
      vsync: this,
      duration: Duration(seconds: _option.duration),
    );

    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didUpdateWidget(covariant DanmakuScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_isSameOption(oldWidget.option, widget.option)) {
      updateOption(widget.option);
    }
  }

  /// 处理 Android/iOS 应用后台或熄屏导致的动画问题
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) {
      pause();
    } else if (state == AppLifecycleState.resumed) {
      resume();
    }
  }

  @override
  void dispose() {
    _running = false;
    _cleanupTimer?.cancel();
    _cleanupTimer = null;
    _clearItems(_scrollDanmakuItems);
    _clearItems(_topDanmakuItems);
    _clearItems(_bottomDanmakuItems);
    _clearItems(_specialDanmakuItems);
    _controller.running = false;
    WidgetsBinding.instance.removeObserver(this);
    _animationController.dispose();
    _staticAnimationController.dispose();
    _emojiImageCache.dispose();
    _emojiFrames.dispose();
    _stopwatch.stop();
    super.dispose();
  }

  int get _emojiDanmakuCount =>
      _scrollDanmakuItems.length +
      _topDanmakuItems.length +
      _bottomDanmakuItems.length;

  void _syncEmojiImageUrls() {
    _emojiImageCache.retainUrls({
      for (final item in _scrollDanmakuItems)
        ...Utils.imageUrlsForContent(item.content),
      for (final item in _topDanmakuItems)
        ...Utils.imageUrlsForContent(item.content),
      for (final item in _bottomDanmakuItems)
        ...Utils.imageUrlsForContent(item.content),
    });
  }

  /// 添加弹幕
  void addDanmaku(DanmakuContentItem content) {
    if (!_running || !mounted || _trackCount <= 0) return;
    final previousItemCount = _emojiDanmakuCount;
    if (content is SpecialDanmakuContentItem) {
      if (_option.hideSpecial) return;
      final painter = TextPainter(
        text: TextSpan(
          text: content.text,
          style: TextStyle(
            color: content.color,
            fontSize: content.fontSize,
            fontWeight: FontWeight.values[_option.fontWeight],
            fontFamily: _option.fontFamily,
            fontFamilyFallback: emojiFontFallback,
            shadows: content.hasStroke
                ? [
                    Shadow(
                        color: Colors.black.withValues(
                            alpha:
                                content.alphaTween?.begin ?? content.color.a),
                        blurRadius: 2)
                  ]
                : null,
          ),
        ),
        textDirection: TextDirection.ltr,
      );
      try {
        painter.layout();
        _specialDanmakuItems.add(DanmakuItem(
          width: 0,
          height: 0,
          creationTime: _tick,
          content: content,
          painterCache: painter,
        ));
      } catch (_) {
        painter.dispose();
        rethrow;
      }
    } else {
      if ((content.type == DanmakuItemType.scroll && _option.hideScroll) ||
          (content.type == DanmakuItemType.top && _option.hideTop) ||
          (content.type == DanmakuItemType.bottom && _option.hideBottom)) {
        return;
      }
      final contentSize = Utils.measureContent(content, _option.fontSize,
          _option.fontWeight, _option.emojiScale, _option.fontFamily);
      double? track;
      for (var index = 0; index < _trackYPositions.length; index++) {
        final yPosition = _trackYPositions[index];
        if (content.type == DanmakuItemType.scroll) {
          if (_scrollCanAddToTrack(yPosition, contentSize.width)) {
            track = yPosition;
          } else if (index == _trackYPositions.length - 1) {
            if (content.selfSend) {
              track = _trackYPositions.first;
            } else if (_option.massiveMode) {
              track =
                  _trackYPositions[_random.nextInt(_trackYPositions.length)];
            }
          }
        } else if (content.type == DanmakuItemType.top &&
            _topCanAddToTrack(yPosition)) {
          track = yPosition;
        } else if (content.type == DanmakuItemType.bottom &&
            _bottomCanAddToTrack(yPosition)) {
          track = yPosition;
        }
        if (track != null) break;
      }
      // No accepted occurrence means no retained native paragraph allocation.
      if (track == null) return;
      final item = DanmakuItem(
        yPosition: track,
        xPosition: _viewWidth,
        width: contentSize.width,
        height: contentSize.height,
        creationTime: _tick,
        content: content,
      );
      try {
        item.paragraph = Utils.generateParagraph(
            content,
            contentSize.width,
            _option.fontSize,
            _option.fontWeight,
            _option.emojiScale,
            _option.fontFamily);
        if (_option.showStroke) {
          item.strokeParagraph = Utils.generateStrokeParagraph(
              content,
              contentSize.width,
              _option.fontSize,
              _option.fontWeight,
              _option.emojiScale,
              _option.fontFamily);
        }
        switch (content.type) {
          case DanmakuItemType.scroll:
            _scrollDanmakuItems.add(item);
            break;
          case DanmakuItemType.top:
            _topDanmakuItems.add(item);
            break;
          case DanmakuItemType.bottom:
            _bottomDanmakuItems.add(item);
            break;
          case DanmakuItemType.special:
            item.dispose();
            return;
        }
      } catch (_) {
        item.dispose();
        rethrow;
      }
    }
    if (_emojiDanmakuCount != previousItemCount) _syncEmojiImageUrls();
    switch (content.type) {
      case DanmakuItemType.top:
      case DanmakuItemType.bottom:
        setState(() {
          _staticAnimationController.value = 0;
        });
        break;
      case DanmakuItemType.scroll:
      case DanmakuItemType.special:
        if (!_animationController.isAnimating &&
            (_scrollDanmakuItems.isNotEmpty ||
                _specialDanmakuItems.isNotEmpty)) {
          _animationController.repeat();
        }
        break;
    }
  }

  /// 暂停
  void pause() {
    if (!mounted) return;
    if (_running) {
      setState(() {
        _running = false;
        _controller.running = false;
      });
      _emojiImageCache.setPaused(true);
      if (_animationController.isAnimating) {
        _animationController.stop();
      }
      _cleanupTimer?.cancel();
      _cleanupTimer = null;
      if (_stopwatch.isRunning) {
        _stopwatch.stop();
      }
    }
  }

  /// 恢复
  void resume() {
    if (!mounted) return;
    if (!_running) {
      setState(() {
        _running = true;
        _controller.running = true;
      });
      _emojiImageCache.setPaused(false);
      if (!_animationController.isAnimating) {
        _animationController.repeat();
        // 重启计时器
        _startTick();
      }
    }
  }

  /// 更新弹幕设置
  void updateOption(DanmakuOption option) {
    bool needRestart = false;
    bool needClearParagraph = false;
    if (_animationController.isAnimating) {
      _animationController.stop();
      needRestart = true;
    }

    if (option.fontSize != _option.fontSize) {
      needClearParagraph = true;
    }
    if (option.fontWeight != _option.fontWeight ||
        option.fontFamily != _option.fontFamily ||
        option.showStroke != _option.showStroke ||
        option.emojiScale != _option.emojiScale) {
      needClearParagraph = true;
    }
    if (option.duration != _option.duration) {
      _animationController.duration = Duration(seconds: option.duration);
      _staticAnimationController.duration = Duration(seconds: option.duration);
    }

    /// 需要隐藏弹幕时清理已有弹幕
    if (option.hideScroll && !_option.hideScroll) {
      _clearItems(_scrollDanmakuItems);
    }
    if (option.hideTop && !_option.hideTop) {
      _clearItems(_topDanmakuItems);
    }
    if (option.hideBottom && !_option.hideBottom) {
      _clearItems(_bottomDanmakuItems);
    }
    if (option.hideSpecial && !_option.hideSpecial) {
      _clearItems(_specialDanmakuItems);
    }
    _option = option;
    _controller.option = _option;
    _syncEmojiImageUrls();

    /// Release native layouts before generating replacements.
    if (needClearParagraph) {
      for (final items in [
        _scrollDanmakuItems,
        _topDanmakuItems,
        _bottomDanmakuItems
      ]) {
        for (final item in items) {
          item.clearParagraphs();
        }
      }
    }
    if (needRestart) {
      _animationController.repeat();
    }
    setState(() {});
  }

  bool _isSameOption(DanmakuOption a, DanmakuOption b) {
    return a.fontSize == b.fontSize &&
        a.fontWeight == b.fontWeight &&
        a.fontFamily == b.fontFamily &&
        a.area == b.area &&
        a.lineHeight == b.lineHeight &&
        a.emojiScale == b.emojiScale &&
        a.duration == b.duration &&
        a.opacity == b.opacity &&
        a.hideTop == b.hideTop &&
        a.hideBottom == b.hideBottom &&
        a.hideScroll == b.hideScroll &&
        a.hideSpecial == b.hideSpecial &&
        a.showStroke == b.showStroke &&
        a.massiveMode == b.massiveMode &&
        a.safeArea == b.safeArea;
  }

  /// 清空弹幕
  void clearDanmakus() {
    if (!mounted) return;
    setState(() {
      _clearItems(_scrollDanmakuItems);
      _clearItems(_topDanmakuItems);
      _clearItems(_bottomDanmakuItems);
      _clearItems(_specialDanmakuItems);
    });
    _syncEmojiImageUrls();
    _animationController.stop();
  }

  /// 确定滚动弹幕是否可以添加
  bool _scrollCanAddToTrack(double yPosition, double newDanmakuWidth) {
    for (var item in _scrollDanmakuItems) {
      if (item.yPosition == yPosition) {
        final existingEndPosition = item.xPosition + item.width;
        // 首先保证进入屏幕时不发生重叠，其次保证知道移出屏幕前不与速度慢的弹幕(弹幕宽度较小)发生重叠
        if (_viewWidth - existingEndPosition < 0) {
          return false;
        }
        if (item.width < newDanmakuWidth) {
          if ((1 -
                  ((_viewWidth - item.xPosition) / (item.width + _viewWidth))) >
              ((_viewWidth) / (_viewWidth + newDanmakuWidth))) {
            return false;
          }
        }
      }
    }
    return true;
  }

  /// 确定顶部弹幕是否可以添加
  bool _topCanAddToTrack(double yPosition) {
    for (var item in _topDanmakuItems) {
      if (item.yPosition == yPosition) {
        return false;
      }
    }
    return true;
  }

  /// 确定底部弹幕是否可以添加
  bool _bottomCanAddToTrack(double yPosition) {
    for (var item in _bottomDanmakuItems) {
      if (item.yPosition == yPosition) {
        return false;
      }
    }
    return true;
  }

  // 基于Stopwatch的计时器同步
  void _startTick() {
    _stopwatch.start();
    _cleanupTimer ??= Timer.periodic(const Duration(milliseconds: 100), (_) {
      if (!_running || !mounted) return;
      final staticDuration = _option.duration * 1000;
      final previousItemCount = _emojiDanmakuCount;
      // 移除屏幕外滚动弹幕
      _removeItems(
        _scrollDanmakuItems,
        (item) => item.xPosition + item.width < 0,
      );
      // 移除顶部弹幕
      _removeItems(
        _topDanmakuItems,
        (item) => (_tick - item.creationTime) >= staticDuration,
      );
      // 移除底部弹幕
      _removeItems(
        _bottomDanmakuItems,
        (item) => (_tick - item.creationTime) >= staticDuration,
      );
      // 移除高级弹幕
      _removeItems(
        _specialDanmakuItems,
        (item) =>
            (_tick - item.creationTime) >=
            (item.content as SpecialDanmakuContentItem).duration,
      );
      if (_emojiDanmakuCount != previousItemCount) {
        _syncEmojiImageUrls();
      }
      // 暂停动画
      if (_scrollDanmakuItems.isEmpty &&
          _specialDanmakuItems.isEmpty &&
          _animationController.isAnimating) {
        _animationController.stop();
      }

      /// 重绘静态弹幕
      if (mounted) {
        setState(() {
          _staticAnimationController.value = 0;
        });
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    /// 计算弹幕轨道
    final textPainter = TextPainter(
      text: TextSpan(
        text: '弹幕',
        style: TextStyle(
          fontSize: _option.fontSize,
          fontFamily: _option.fontFamily,
        ),
      ),
      textDirection: TextDirection.ltr,
    );
    try {
      textPainter.layout();
      _danmakuHeight = textPainter.height;
    } finally {
      textPainter.dispose();
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        final trackHeight = _danmakuHeight * _option.lineHeight.clamp(1.0, 3.0);

        /// 计算视图宽度
        if (constraints.maxWidth != _viewWidth) {
          _viewWidth = constraints.maxWidth;
        }

        _trackCount =
            (constraints.maxHeight * _option.area / trackHeight).floor();

        /// 为字幕留出余量
        if (_option.safeArea && _option.area == 1.0) {
          _trackCount = _trackCount - 1;
        }
        _trackCount = _trackCount.clamp(0, 9999).toInt();

        _trackYPositions.clear();
        for (int i = 0; i < _trackCount; i++) {
          _trackYPositions.add(i * trackHeight);
        }
        return ClipRect(
          child: IgnorePointer(
            child: Opacity(
              opacity: _option.opacity,
              child: Stack(
                children: [
                  RepaintBoundary(
                    child: AnimatedBuilder(
                      animation: Listenable.merge(
                          [_animationController, _emojiFrames]),
                      builder: (context, child) {
                        return CustomPaint(
                          painter: ScrollDanmakuPainter(
                            _animationController.value,
                            _scrollDanmakuItems,
                            _option.duration,
                            _option.fontSize,
                            _option.fontWeight,
                            _option.fontFamily,
                            _option.showStroke,
                            _danmakuHeight,
                            _running,
                            _tick,
                            _emojiImageCache.images,
                          ),
                          child: Container(),
                        );
                      },
                    ),
                  ),
                  RepaintBoundary(
                    child: AnimatedBuilder(
                      animation: Listenable.merge(
                          [_staticAnimationController, _emojiFrames]),
                      builder: (context, child) {
                        return CustomPaint(
                          painter: StaticDanmakuPainter(
                            _staticAnimationController.value,
                            _topDanmakuItems,
                            _bottomDanmakuItems,
                            _option.duration,
                            _option.fontSize,
                            _option.fontWeight,
                            _option.fontFamily,
                            _option.showStroke,
                            _danmakuHeight,
                            _running,
                            _tick,
                            _emojiImageCache.images,
                          ),
                          child: Container(),
                        );
                      },
                    ),
                  ),
                  RepaintBoundary(
                    child: AnimatedBuilder(
                      animation: _animationController, // 与滚动弹幕共用控制器
                      builder: (context, child) {
                        return CustomPaint(
                          painter: SpecialDanmakuPainter(
                            _animationController.value,
                            _specialDanmakuItems,
                            _option.fontSize,
                            _option.fontWeight,
                            _option.fontFamily,
                            _running,
                            _tick,
                          ),
                          child: Container(),
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
