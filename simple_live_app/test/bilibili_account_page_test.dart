import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:simple_live_app/app/app_style.dart';
import 'package:simple_live_app/app/constant.dart';
import 'package:simple_live_app/app/sites.dart';
import 'package:simple_live_app/modules/mine/account/account_controller.dart';
import 'package:simple_live_app/modules/mine/account/account_page.dart';
import 'package:simple_live_app/services/bilibili_account_service.dart';
import 'package:simple_live_app/services/douyin_account_service.dart';
import 'package:simple_live_app/services/douyu_account_service.dart';
import 'package:simple_live_app/services/huya_account_service.dart';
import 'package:simple_live_app/services/local_storage_service.dart';
import 'package:simple_live_core/simple_live_core.dart';

const _savedCookie =
    'DedeUserID=101; SESSDATA=widget-fixture; bili_jct=fixture';
const _checking = '正在验证登录状态';
const _expired = '登录已失效，请重新登录';
const _unavailable = '暂时无法验证，点击重试';
const _retry = '重新验证登录状态';
const _openAccount = '打开账号管理';

BiliBiliSite get _site =>
    Sites.allSites[Constant.kBiliBili]!.liveSite as BiliBiliSite;

class _MemoryStorage extends LocalStorageService {
  final values = <dynamic, dynamic>{};

  @override
  T getValue<T>(dynamic key, T defaultValue) =>
      values.containsKey(key) ? values[key] as T : defaultValue;

  @override
  Future<void> setValue<T>(dynamic key, T value) async {
    values[key] = value;
  }
}

// Only unrelated platforms skip startup; their real observable fields are kept.
class _IdleDouyuService extends DouyuAccountService {
  @override
  // 测试隔离：跳过斗鱼网络初始化，仅保留真实可观察字段。
  // ignore: must_call_super
  void onInit() {}
}

class _IdleHuyaService extends HuyaAccountService {
  @override
  // 测试隔离：跳过虎牙网络初始化，仅保留真实可观察字段。
  // ignore: must_call_super
  void onInit() {}
}

class _IdleDouyinService extends DouyinAccountService {
  @override
  // 测试隔离：跳过抖音网络初始化，仅保留真实可观察字段。
  // ignore: must_call_super
  void onInit() {}
}

class _AccountRequest {
  _AccountRequest(this.cookie);

  final String cookie;
  final response = Completer<dynamic>();
}

Map<String, dynamic> _profile(String name) => {
      'code': 0,
      'data': {'mid': 101, 'uname': name},
    };

Finder get _bilibiliTile => find.ancestor(
      of: find.text('哔哩哔哩'),
      matching: find.byType(ListTile),
    );

Finder _rowText(String text) =>
    find.descendant(of: _bilibiliTile, matching: find.text(text));

Finder _menuText(String text) => find.descendant(
      of: find.byType(BottomSheet),
      matching: find.text(text),
    );

Future<void> _frame(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
  await tester.pump();
}

Future<void> _tap(WidgetTester tester, Finder target) async {
  expect(target.hitTestable(), findsOneWidget);
  await tester.tap(target);
  await _frame(tester);
}

class _Harness {
  _Harness(this.tester, {String storedCookie = _savedCookie}) {
    storage.values[LocalStorageService.kBilibiliCookie] = storedCookie;
    Get.put<LocalStorageService>(storage);
    Get.put<DouyuAccountService>(_IdleDouyuService());
    Get.put<HuyaAccountService>(_IdleHuyaService());
    Get.put<DouyinAccountService>(_IdleDouyinService());
    service = Get.put<BiliBiliAccountService>(BiliBiliAccountService(
      accountInfoLoader: (cookie) {
        final request = _AccountRequest(cookie);
        requests.add(request);
        return request.response.future;
      },
      onMessage: messages.add,
    ));
  }

  final WidgetTester tester;
  final storage = _MemoryStorage();
  final requests = <_AccountRequest>[];
  final messages = <String>[];
  late final BiliBiliAccountService service;

  Future<void> mount({bool completeStartup = true}) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(800, 1000);
    await tester.binding.setSurfaceSize(const Size(800, 1000));
    addTearDown(() async {
      // Revoke pending responses before removing widgets and registrations.
      service.logout();
      for (final request in requests) {
        if (!request.response.isCompleted) {
          request.response.complete(_profile('已取消的请求'));
        }
      }
      unawaited(SmartDialog.dismiss(status: SmartStatus.allToast));
      await _frame(tester);
      await tester.pumpWidget(const SizedBox.shrink());
      await _frame(tester);
      Get.reset();
      await tester.binding.setSurfaceSize(null);
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    if (completeStartup && requests.isNotEmpty) {
      requests.single.response.complete(_profile('启动账号'));
      await tester.pump();
    }
    await tester.pumpWidget(GetMaterialApp(
      theme: AppStyle.lightTheme.copyWith(platform: TargetPlatform.windows),
      navigatorObservers: [FlutterSmartDialog.observer],
      builder: FlutterSmartDialog.init(),
      initialRoute: '/',
      getPages: [
        GetPage(
          name: '/',
          page: () => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () => Get.toNamed<void>('/account'),
                child: const Text(_openAccount),
              ),
            ),
          ),
        ),
        GetPage(
          name: '/account',
          page: () => const AccountPage(),
          binding: BindingsBuilder(
            () => Get.lazyPut<AccountController>(() => AccountController()),
          ),
        ),
      ],
    ));
    await _frame(tester);
  }

  Future<void> open() async {
    await _tap(tester, find.text(_openAccount));
    expect(find.byType(AccountPage), findsOneWidget);
    expect(Get.find<AccountController>(), isA<AccountController>());
  }

  Future<void> finish(dynamic response) async {
    requests.last.response.complete(response);
    await _frame(tester);
  }

  Future<void> fail() async {
    requests.last.response.completeError(StateError('模拟资料接口不可用'));
    await _frame(tester);
  }

  Future<void> menu() async {
    await _tap(tester, find.text('哔哩哔哩'));
    expect(_menuText('哔哩哔哩账号'), findsOneWidget);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    Get.testMode = true;
    _site
      ..cookie = ''
      ..userId = 0;
  });

  tearDown(() {
    Get.reset();
    _site
      ..cookie = ''
      ..userId = 0;
  });

  testWidgets('进入和再次进入真实账号页都会静默刷新并显示验证中的最终结果', (tester) async {
    final h = _Harness(tester);
    await h.mount();
    expect(h.requests, hasLength(1));
    expect(h.service.status.value, BiliBiliAccountStatus.valid);

    await h.open();
    expect(h.requests, hasLength(2));
    expect(h.requests.last.cookie, _savedCookie);
    expect(_rowText(_checking), findsOneWidget);
    expect(
      find.descendant(
        of: _bilibiliTile,
        matching: find.byType(CircularProgressIndicator),
      ),
      findsOneWidget,
    );
    expect(_rowText('启动账号 · 已登录'), findsNothing);
    await h.finish(_profile('页面账号'));
    expect(_rowText('页面账号 · 已登录'), findsOneWidget);
    expect(
      find.descendant(
        of: _bilibiliTile,
        matching: find.byType(CircularProgressIndicator),
      ),
      findsNothing,
    );
    expect(h.messages, isEmpty);

    await _tap(tester, find.byType(BackButton));
    expect(find.byType(AccountPage), findsNothing);
    await h.open();
    expect(h.requests, hasLength(3));
    expect(_rowText(_checking), findsOneWidget);
    await h.finish(_profile('再次验证账号'));
    expect(_rowText('再次验证账号 · 已登录'), findsOneWidget);
    expect(h.messages, isEmpty);
  });

  testWidgets('未登录进入页面不请求，点击账号展示真实登录方式选择', (tester) async {
    final h = _Harness(tester, storedCookie: '');
    await h.mount();
    await h.open();
    expect(_rowText('未登录'), findsOneWidget);
    expect(h.requests, isEmpty);

    await _tap(tester, find.text('哔哩哔哩'));
    expect(_menuText('登录哔哩哔哩'), findsOneWidget);
    expect(_menuText('扫码登录'), findsOneWidget);
    expect(_menuText('Cookie登录'), findsOneWidget);
    expect(_menuText(_retry), findsNothing);
    expect(h.requests, isEmpty);
    expect(h.messages, isEmpty);
  });

  testWidgets('明确失效显示在页面和菜单，保留凭据且仍能点击重新登录', (tester) async {
    final h = _Harness(tester);
    await h.mount();
    await h.open();
    await h.finish({'code': -101});
    expect(_rowText(_expired), findsOneWidget);
    expect(h.service.logined.value, isFalse);
    expect(h.storage.values[LocalStorageService.kBilibiliCookie], _savedCookie);
    expect(_site.cookie, isEmpty);
    expect(_site.userId, 0);

    await h.menu();
    expect(h.requests, hasLength(3));
    expect(_menuText(_checking), findsOneWidget);
    expect(_menuText(_retry).hitTestable(), findsOneWidget);
    await h.finish({'code': -101});
    expect(_menuText(_expired), findsOneWidget);
    expect(_rowText(_expired), findsOneWidget);

    await _tap(tester, _menuText('重新登录'));
    expect(_menuText('登录哔哩哔哩'), findsOneWidget);
    expect(_menuText('扫码登录'), findsOneWidget);
    expect(_menuText('Cookie登录'), findsOneWidget);
    expect(_menuText(_retry), findsNothing);
    expect(h.requests, hasLength(3));
    expect(h.messages, isEmpty);
  });

  testWidgets('网络不可用可在真实菜单连续重试，合并并发请求并恢复有效状态', (tester) async {
    final h = _Harness(tester);
    await h.mount();
    await h.open();
    await h.fail();
    expect(_rowText(_unavailable), findsOneWidget);
    expect(h.service.logined.value, isTrue);
    expect(_site.cookie, _savedCookie);

    await h.menu();
    expect(h.requests, hasLength(3));
    expect(_menuText(_checking), findsOneWidget);
    for (var i = 0; i < 3; i++) {
      await _tap(tester, _menuText(_retry));
    }
    expect(h.requests, hasLength(3));
    await h.fail();
    expect(_menuText(_unavailable), findsOneWidget);
    expect(_rowText(_unavailable), findsOneWidget);

    await _tap(tester, _menuText(_retry));
    expect(h.requests, hasLength(4));
    expect(_menuText(_checking), findsOneWidget);
    expect(_rowText(_checking), findsOneWidget);
    await h.finish(_profile('恢复账号'));
    expect(_menuText('恢复账号 · 已登录'), findsOneWidget);
    expect(_rowText('恢复账号 · 已登录'), findsOneWidget);
    expect(h.service.logined.value, isTrue);
    expect(_site.cookie, _savedCookie);
    expect(_site.userId, 101);
    expect(h.messages, isEmpty);
    expect(tester.takeException(), isNull);
  });

  for (final code in [-412, -500]) {
    testWidgets('账号接口 code=$code 显示暂不可验证，不误标失效或退出登录', (tester) async {
      final h = _Harness(tester);
      await h.mount();
      await h.open();
      await h.finish({'code': code});

      expect(_rowText(_unavailable), findsOneWidget);
      expect(_rowText(_expired), findsNothing);
      expect(h.service.logined.value, isTrue);
      expect(
          h.storage.values[LocalStorageService.kBilibiliCookie], _savedCookie);
      expect(_site.cookie, _savedCookie);
      expect(_site.userId, 101);
      expect(h.messages, isEmpty);
    });
  }

  for (final outcome in ['成功', '失效', '异常']) {
    testWidgets('菜单退出登录后，晚到的$outcome 响应不恢复登录或操作页面', (tester) async {
      final h = _Harness(tester);
      await h.mount();
      await h.open();
      final pending = h.requests.last;
      await h.menu();
      expect(h.requests, hasLength(2));
      await _tap(tester, _menuText('退出登录'));
      expect(find.text('已退出哔哩哔哩账号'), findsOneWidget);
      // Let the real success toast finish before resolving the stale request.
      await tester.pump(const Duration(seconds: 3));
      await _frame(tester);
      expect(find.text('已退出哔哩哔哩账号'), findsNothing);
      expect(find.byType(BottomSheet), findsNothing);
      expect(_rowText('未登录'), findsOneWidget);

      switch (outcome) {
        case '成功':
          pending.response.complete(_profile('退出前的账号'));
          break;
        case '失效':
          pending.response.complete({'code': -101});
          break;
        case '异常':
          pending.response.completeError(StateError('退出后的旧请求异常'));
          break;
      }
      await _frame(tester);
      expect(_rowText('未登录'), findsOneWidget);
      expect(h.service.logined.value, isFalse);
      expect(h.storage.values[LocalStorageService.kBilibiliCookie], isEmpty);
      expect(_site.cookie, isEmpty);
      expect(_site.userId, 0);
      expect(h.messages, isEmpty);
      expect(tester.takeException(), isNull);

      await _tap(tester, find.text('哔哩哔哩'));
      expect(_menuText('登录哔哩哔哩'), findsOneWidget);
      expect(h.requests, hasLength(2));
    });
  }

  for (final outcome in ['失效', '异常']) {
    testWidgets('关闭账号页后晚到的$outcome 响应不弹提示或误导航，再进入可恢复', (tester) async {
      final h = _Harness(tester);
      await h.mount();
      await h.open();
      final controller = Get.find<AccountController>();
      final pending = h.requests.last;
      await _tap(tester, find.byType(BackButton));
      expect(controller.isClosed, isTrue);
      expect(find.byType(AccountPage), findsNothing);
      expect(find.text(_openAccount), findsOneWidget);

      if (outcome == '失效') {
        pending.response.complete({'code': -101});
      } else {
        pending.response.completeError(StateError('关闭页面后的资料请求异常'));
      }
      await _frame(tester);
      expect(find.byType(AccountPage), findsNothing);
      expect(find.byType(BottomSheet), findsNothing);
      expect(find.text(_openAccount), findsOneWidget);
      expect(h.messages, isEmpty);
      expect(tester.takeException(), isNull);

      await h.open();
      expect(h.requests, hasLength(3));
      expect(_rowText(_checking), findsOneWidget);
      await h.finish(_profile('重新进入后的账号'));
      expect(_rowText('重新进入后的账号 · 已登录'), findsOneWidget);
      expect(_site.cookie, _savedCookie);
      expect(h.messages, isEmpty);
    });
  }

  testWidgets('启动请求未完成时进入页面和菜单重试共用同一次请求', (tester) async {
    final h = _Harness(tester);
    await h.mount(completeStartup: false);
    await h.open();
    expect(_rowText(_checking), findsOneWidget);
    await h.menu();
    for (var i = 0; i < 3; i++) {
      await _tap(tester, _menuText(_retry));
    }
    expect(h.requests, hasLength(1));
    await h.finish(_profile('启动验证账号'));
    expect(_rowText('启动验证账号 · 已登录'), findsOneWidget);
    expect(_menuText('启动验证账号 · 已登录'), findsOneWidget);
    expect(h.messages, isEmpty);
  });
}
