import 'package:flutter/material.dart';
import 'package:simple_live_app/modules/live_room/player/delay/playback_delay_controller.dart';

/// 仅展示逐路延迟状态；请求由房间入口负责执行和重新校准。
class MultiLiveDelaySettings extends StatefulWidget {
  const MultiLiveDelaySettings({
    super.key,
    required this.roomName,
    required this.listenable,
    required this.readState,
    required this.onChanged,
  });

  final String roomName;
  final Listenable listenable;
  final PlaybackDelayState Function() readState;
  final Future<void> Function(Duration) onChanged;

  @override
  State<MultiLiveDelaySettings> createState() => _MultiLiveDelaySettingsState();
}

class _MultiLiveDelaySettingsState extends State<MultiLiveDelaySettings> {
  double? _dragSeconds;
  Duration? _pendingTarget;
  String? _error;
  int _request = 0;

  static double _seconds(Duration value) =>
      value.inMilliseconds / Duration.millisecondsPerSecond;

  static Duration _target(double seconds) =>
      Duration(milliseconds: (seconds.clamp(0, 30) * 2).round() * 500);

  String _label(Duration value) => _seconds(value).toStringAsFixed(1);

  @override
  void initState() {
    super.initState();
    widget.listenable.addListener(_clearUnavailableDrag);
  }

  void _clearUnavailableDrag() {
    if (mounted && !widget.readState().ready && _dragSeconds != null) {
      setState(() => _dragSeconds = null);
    }
  }

  @override
  void didUpdateWidget(covariant MultiLiveDelaySettings oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.listenable, widget.listenable)) {
      oldWidget.listenable.removeListener(_clearUnavailableDrag);
      widget.listenable.addListener(_clearUnavailableDrag);
      _request++;
      _dragSeconds = null;
      _pendingTarget = null;
      _error = null;
    }
  }

  Future<void> _apply(Duration target) async {
    if (!widget.readState().ready) return;
    final request = ++_request;
    setState(() {
      _dragSeconds = null;
      _pendingTarget = target;
      _error = null;
    });
    try {
      await widget.onChanged(target);
    } catch (_) {
      if (mounted && request == _request) {
        setState(() => _error = '调节失败，请重试或恢复实时');
      }
    } finally {
      if (mounted && request == _request) {
        setState(() => _pendingTarget = null);
      }
    }
  }

  @override
  void dispose() {
    widget.listenable.removeListener(_clearUnavailableDrag);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
        animation: widget.listenable,
        builder: (context, _) {
          final state = widget.readState();
          final target =
              _target(_dragSeconds ?? _seconds(_pendingTarget ?? state.target));
          final seconds = _seconds(target);
          final busy = state.busy || _pendingTarget != null;
          final theme = Theme.of(context);
          return Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('本路额外延迟', style: theme.textTheme.titleMedium),
                const SizedBox(height: 4),
                Text(widget.roomName,
                    key: const ValueKey('multi-live-delay-room'),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall),
                const SizedBox(height: 8),
                Text('目标延迟：${_label(target)} 秒',
                    key: const ValueKey('multi-live-delay-target')),
                Text(
                    state.needsCalibration
                        ? '已应用：待校准'
                        : '已应用：${_label(state.applied)} 秒',
                    key: const ValueKey('multi-live-delay-applied'),
                    style: theme.textTheme.bodySmall),
                Semantics(
                  label: '本路额外延迟',
                  child: Slider(
                    key: const ValueKey('multi-live-delay-slider'),
                    value: seconds,
                    min: 0,
                    max: 30,
                    divisions: 60,
                    label: '${_label(target)} 秒',
                    semanticFormatterCallback: (value) =>
                        '${value.toStringAsFixed(1)} 秒额外延迟',
                    onChangeStart: state.ready
                        ? (value) => setState(() => _dragSeconds = value)
                        : null,
                    onChanged: state.ready
                        ? (value) => setState(() => _dragSeconds = value)
                        : null,
                    onChangeEnd:
                        state.ready ? (value) => _apply(_target(value)) : null,
                  ),
                ),
                Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  spacing: 8,
                  runSpacing: 4,
                  children: [
                    Text('0 秒', style: theme.textTheme.bodySmall),
                    Text('步长 0.5 秒', style: theme.textTheme.bodySmall),
                    Text('30 秒', style: theme.textTheme.bodySmall),
                  ],
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  children: [
                    OutlinedButton(
                      key: const ValueKey('multi-live-delay-decrease'),
                      onPressed: state.ready && seconds > 0
                          ? () => _apply(_target(seconds - .5))
                          : null,
                      child: const Text('−0.5 秒'),
                    ),
                    OutlinedButton(
                      key: const ValueKey('multi-live-delay-increase'),
                      onPressed: state.ready && seconds < 30
                          ? () => _apply(_target(seconds + .5))
                          : null,
                      child: const Text('+0.5 秒'),
                    ),
                    TextButton(
                      key: const ValueKey('multi-live-delay-restore'),
                      onPressed:
                          state.ready ? () => _apply(Duration.zero) : null,
                      child: const Text('恢复实时'),
                    ),
                    if (state.needsCalibration && state.target > Duration.zero)
                      TextButton(
                        key: const ValueKey('multi-live-delay-reapply'),
                        onPressed: state.ready
                            ? () => _apply(_target(_seconds(state.target)))
                            : null,
                        child: const Text('重新应用'),
                      ),
                  ],
                ),
                if (busy)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 4),
                    child: LinearProgressIndicator(
                        key: ValueKey('multi-live-delay-progress')),
                  ),
                if (state.message.isNotEmpty)
                  Semantics(
                    liveRegion: true,
                    child: Text(state.message,
                        key: const ValueKey('multi-live-delay-status'),
                        style: theme.textTheme.bodySmall),
                  ),
                if (_error != null)
                  Semantics(
                    liveRegion: true,
                    child: Text(_error!,
                        key: const ValueKey('multi-live-delay-error'),
                        style: theme.textTheme.bodySmall
                            ?.copyWith(color: theme.colorScheme.error)),
                  ),
                const SizedBox(height: 4),
                Text('画面、声音、滚动弹幕一起延后；聊天与发送保持实时',
                    style: theme.textTheme.bodySmall),
              ],
            ),
          );
        },
      );
}
