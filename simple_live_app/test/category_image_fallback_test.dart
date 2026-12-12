import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:simple_live_app/modules/category/category_list_view.dart';
import 'package:simple_live_app/widgets/net_image.dart';
import 'package:simple_live_core/simple_live_core.dart';

class _OfflineClient extends Fake implements HttpClient {
  @override
  set autoUncompress(bool value) {}

  @override
  Future<HttpClientRequest> getUrl(Uri url) async => _OfflineRequest();
}

class _OfflineRequest extends Fake implements HttpClientRequest {
  @override
  final HttpHeaders headers = _Headers();

  @override
  Future<HttpClientResponse> close() async => _OfflineResponse();
}

class _Headers extends Fake implements HttpHeaders {
  @override
  void add(String name, Object value, {bool preserveHeaderCase = false}) {}
}

class _OfflineResponse extends Fake implements HttpClientResponse {
  @override
  int get statusCode => HttpStatus.notFound;

  @override
  Future<E> drain<E>([E? futureValue]) async => futureValue as E;
}

Future<void> _offline(Future<void> Function() body) async {
  final previous = debugNetworkImageHttpClientProvider;
  debugNetworkImageHttpClientProvider = () => _OfflineClient();
  try {
    await body();
  } finally {
    debugNetworkImageHttpClientProvider = previous;
  }
}

Future<void> _settleImages(WidgetTester tester) async {
  await tester.runAsync(() async {
    await Future<void>.delayed(Duration.zero);
  });
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  const pathChannel = MethodChannel('plugins.flutter.io/path_provider');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  setUpAll(() async {
    directory = await Directory.systemTemp.createTemp('category-image-test-');
    messenger.setMockMethodCallHandler(
        pathChannel, (_) async => directory.path);
  });
  tearDownAll(() async {
    messenger.setMockMethodCallHandler(pathChannel, null);
    await directory.delete(recursive: true);
  });

  testWidgets('missing local image uses its supplied fallback', (tester) async {
    await tester.pumpWidget(const MaterialApp(
      home: NetImage(
        'asset://assets/missing-category-test.png',
        failedWidget: Text('fallback'),
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.text('fallback'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('failed emoji displays its whole token at normal text size',
      (tester) async {
    await _offline(() async {
      const token = '[抱抱你]';
      const style = TextStyle(fontSize: 16, height: 1);
      await tester.pumpWidget(const MaterialApp(
        home: Scaffold(
          body: Text.rich(TextSpan(children: [
            WidgetSpan(
                child: NetImage(
              'https://category.invalid/emoji.png',
              width: 20,
              height: 20,
              constrainFailedWidget: false,
              failedWidget: Text(token, style: style),
            )),
          ])),
        ),
      ));
      await _settleImages(tester);
      final text = find.text(token);
      expect(text, findsOneWidget);
      final painter = TextPainter(
        text: const TextSpan(text: token, style: style),
        textDirection: TextDirection.ltr,
      )..layout();
      expect(tester.getSize(text).width, greaterThanOrEqualTo(painter.width));
      expect(
          tester.getSize(text).height, lessThanOrEqualTo(painter.height + 1));
      painter.dispose();
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('offline Douyin category uses curated local art', (tester) async {
    await _offline(() async {
      await tester.pumpWidget(MaterialApp(
        home: Builder(builder: (context) {
          return const CategoryListView('douyin').buildSubCategoryIcon(
            context,
            LiveSubCategory(
              id: '1010002,1',
              parentId: '1,1',
              name: 'category',
              pic: 'https://category.invalid/cover.png',
            ),
          );
        }),
      ));
      await _settleImages(tester);
      final images = tester.widgetList<Image>(find.byType(Image));
      final artwork =
          images.map((image) => image.image).whereType<AssetImage>();
      expect(artwork.map((image) => 'asset://${image.assetName}'),
          contains(DouyinGameArtwork.assetUriForCategoryId('1010002,1')));
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('offline category without local art uses a generic icon',
      (tester) async {
    await _offline(() async {
      await tester.pumpWidget(MaterialApp(
        home: Builder(builder: (context) {
          return const CategoryListView('douyin').buildSubCategoryIcon(
            context,
            LiveSubCategory(
              id: 'unknown,1',
              parentId: '1,1',
              name: 'unknown category',
              pic: 'https://category.invalid/unknown.png',
            ),
          );
        }),
      ));
      await _settleImages(tester);
      expect(find.byIcon(Icons.dashboard_customize_rounded), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
