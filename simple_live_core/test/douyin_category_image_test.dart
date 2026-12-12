import 'package:simple_live_core/src/common/douyin_category_image.dart';
import 'package:simple_live_core/simple_live_core.dart';
import 'package:test/test.dart';

void main() {
  test('prefers a valid image URL returned for the subcategory', () {
    expect(
      DouyinCategoryImage.resolve(
        remoteData: {
          'icon': {
            'url_list': ['//cdn.example/sub.png'],
          },
        },
        inheritedData: {
          'icon': {
            'url_list': ['https://cdn.example/parent.png'],
          },
        },
        categoryId: '1010002,1',
        categoryName: 'category',
      ),
      'https://cdn.example/sub.png',
    );
  });

  test('falls back to parent remote art before curated local art', () {
    expect(
      DouyinCategoryImage.resolve(
        remoteData: {
          'avatar_thumb': {
            'url_list': ['https://cdn.example/avatar.png'],
          },
        },
        inheritedData: {
          'icon': {
            'url_list': ['https://cdn.example/parent.png'],
          },
        },
        categoryId: '1010002,1',
        categoryName: 'category',
      ),
      'https://cdn.example/parent.png',
    );
  });

  test('uses curated local art when no remote image URL is available', () {
    expect(
      DouyinCategoryImage.resolve(
        remoteData: {'title': 'https://not-an-image.example/title'},
        categoryId: '1010002,1',
        categoryName: 'category',
      ),
      DouyinGameArtwork.assetUriForCategoryId('1010002,1'),
    );
  });

  test('ignores arbitrary nested URLs and returns null without artwork', () {
    expect(
      DouyinCategoryImage.resolve(
        remoteData: {
          'user': {
            'profile': {'url': 'https://cdn.example/avatar.png'},
          },
        },
        categoryId: 'unknown,1',
        categoryName: 'unknown category',
      ),
      isNull,
    );
  });
}
