import 'package:extended_image/extended_image.dart';
import 'package:flutter/material.dart';

class NetImage extends StatelessWidget {
  final String picUrl;
  final double? width;
  final double? height;
  final BoxFit? fit;
  final double borderRadius;

  /// 图片加载失败时显示的兜底组件（不传则显示破图图标）
  final Widget? failedWidget;

  /// 文字兜底可按内容布局，避免被图片的固定宽高裁切。
  final bool constrainFailedWidget;

  /// 附加请求头（部分平台封面/分类图需要 Referer、UA）
  final Map<String, String>? headers;
  const NetImage(this.picUrl,
      {this.width,
      this.height,
      this.fit = BoxFit.cover,
      this.borderRadius = 0,
      this.failedWidget,
      this.constrainFailedWidget = true,
      this.headers,
      Key? key})
      : super(key: key);

  @override
  Widget build(BuildContext context) {
    if (picUrl.isEmpty) {
      return Image.asset(
        'assets/images/logo.png',
        width: width,
        height: height,
      );
    }
    var pic = picUrl;
    if (pic.startsWith("//")) {
      pic = 'https:$pic';
    }
    // asset:// 前缀 = 本地表情图（抖音表情包等）
    if (pic.startsWith("asset://")) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(borderRadius),
        child: Image.asset(
          pic.substring("asset://".length),
          fit: fit,
          height: height,
          width: width,
          errorBuilder: failedWidget == null
              ? null
              : (_, __, ___) => failedWidget!,
        ),
      );
    }
    return ClipRRect(
      borderRadius: BorderRadius.circular(borderRadius),
      child: ExtendedImage.network(
        pic,
        fit: fit,
        height: height,
        width: width,
        headers: headers,
        shape: BoxShape.rectangle,
        borderRadius: BorderRadius.circular(borderRadius),
        loadStateChanged: (e) {
          if (e.extendedImageLoadState == LoadState.loading) {
            return const Icon(
              Icons.image,
              color: Colors.grey,
              size: 24,
            );
          }
          if (e.extendedImageLoadState == LoadState.failed) {
            if (failedWidget != null && !constrainFailedWidget) {
              e.returnLoadStateChangedWidget = true;
              return failedWidget;
            }
            return failedWidget ??
                const Icon(
                  Icons.broken_image,
                  color: Colors.grey,
                  size: 24,
                );
          }
          return null;
        },
      ),
    );
  }
}
