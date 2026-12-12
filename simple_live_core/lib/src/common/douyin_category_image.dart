import 'douyin_game_artwork.dart';

/// Only declared category artwork is eligible; names, IDs and avatars are not URLs.
class DouyinCategoryImage {
  static String? resolve({
    required dynamic remoteData,
    dynamic inheritedData,
    required String categoryId,
    required String categoryName,
  }) {
    return pickRemoteImageUrl(remoteData) ??
        pickRemoteImageUrl(inheritedData) ??
        DouyinGameArtwork.assetUriForCategory(
          categoryId: categoryId,
          categoryName: categoryName,
        );
  }

  static String? pickRemoteImageUrl(dynamic data, {int depth = 0}) {
    if (depth > 6) return null;
    if (data is String) {
      final value = data.trim();
      final normalized = value.startsWith('//') ? 'https:$value' : value;
      final uri = Uri.tryParse(normalized);
      if (uri != null &&
          (uri.scheme == 'https' || uri.scheme == 'http') &&
          uri.host.isNotEmpty &&
          uri.userInfo.isEmpty) {
        return normalized;
      }
      return null;
    }
    if (data is List) {
      for (final item in data) {
        final url = pickRemoteImageUrl(item, depth: depth + 1);
        if (url != null) return url;
      }
    } else if (data is Map) {
      for (final key in const [
        'icon',
        'icons',
        'cover',
        'image',
        'image_url',
        'static_icon',
        'background',
        'url_list',
        'url',
      ]) {
        final url = pickRemoteImageUrl(data[key], depth: depth + 1);
        if (url != null) return url;
      }
    }
    return null;
  }
}
