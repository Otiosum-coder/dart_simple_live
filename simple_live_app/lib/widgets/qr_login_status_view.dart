import 'package:flutter/material.dart';
import 'package:simple_live_app/app/app_style.dart';

/// Shared presentation for QR login states. Controllers own all login state
/// and callbacks. This widget only renders the supplied state and content.
class QrLoginStatusView extends StatelessWidget {
  const QrLoginStatusView({
    super.key,
    required this.loading,
    required this.failed,
    required this.expired,
    required this.scanned,
    required this.qrBuilder,
    required this.onRetry,
    required this.instruction,
    this.failureText = '二维码加载失败或登录失败',
  });

  final bool loading;
  final bool failed;
  final bool expired;
  final bool scanned;
  final WidgetBuilder qrBuilder;
  final VoidCallback onRetry;
  final String instruction;
  final String failureText;

  Widget _actionState(String message, String action) => Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(message),
          TextButton(onPressed: onRetry, child: Text(action)),
        ],
      );

  Widget _qrState(BuildContext context) => Column(
        children: [
          ClipRRect(
            borderRadius: AppStyle.radius12,
            child: qrBuilder(context),
          ),
          AppStyle.vGap8,
          Visibility(
            visible: scanned,
            child: const Text('已扫描，请在手机上确认登录'),
          ),
        ],
      );

  @override
  Widget build(BuildContext context) {
    final content = loading
        ? const CircularProgressIndicator()
        : failed
            ? _actionState(failureText, '重试')
            : expired
                ? _actionState('二维码已失效', '刷新二维码')
                : _qrState(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Center(child: content),
        Padding(
          padding: AppStyle.edgeInsetsA24,
          child: Text(instruction, textAlign: TextAlign.center),
        ),
      ],
    );
  }
}
