import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:simple_live_app/app/constant.dart';
import 'package:simple_live_app/app/sites.dart';
import 'package:simple_live_app/services/bilibili_account_service.dart';
import 'package:simple_live_app/services/local_storage_service.dart';
import 'package:simple_live_core/simple_live_core.dart';

const _cookieA = 'DedeUserID=101; SESSDATA=fixture-a; bili_jct=fixture-a';
const _cookieB = 'DedeUserID=202; SESSDATA=fixture-b; bili_jct=fixture-b';

BiliBiliSite get _site =>
    Sites.allSites[Constant.kBiliBili]!.liveSite as BiliBiliSite;

class _MemoryStorage extends LocalStorageService {
  final values = <dynamic, dynamic>{};

  @override
  Future<void> init() async {}

  @override
  T getValue<T>(dynamic key, T defaultValue) =>
      values.containsKey(key) ? values[key] as T : defaultValue;

  @override
  Future<void> setValue<T>(dynamic key, T value) async {
    values[key] = value;
  }
}

class _AccountRequest {
  _AccountRequest(this.cookie);

  final String cookie;
  final response = Completer<dynamic>();
}

class _Harness {
  _Harness({String storedCookie = _cookieA, _MemoryStorage? sharedStorage})
      : storage = sharedStorage ?? _MemoryStorage() {
    storage.values.putIfAbsent(
      LocalStorageService.kBilibiliCookie,
      () => storedCookie,
    );
    Get.put<LocalStorageService>(storage);
    service = Get.put(
      BiliBiliAccountService(
        accountInfoLoader: (cookie) {
          final request = _AccountRequest(cookie);
          requests.add(request);
          return request.response.future;
        },
        onMessage: messages.add,
      ),
    );
  }

  final _MemoryStorage storage;
  final requests = <_AccountRequest>[];
  final messages = <String>[];
  late final BiliBiliAccountService service;
}

Map<String, dynamic> _profile(Object mid, String name) => {
      'code': 0,
      'data': {'mid': mid, 'uname': name},
    };

void _completeOldRequest(_AccountRequest request, String outcome) {
  switch (outcome) {
    case '成功':
      request.response.complete(_profile(101, '旧账号 A'));
      break;
    case '失效':
      request.response.complete({'code': -101, 'message': '模拟登录失效'});
      break;
    case '异常':
      request.response.completeError(StateError('模拟旧资料请求异常'));
      break;
    default:
      throw ArgumentError.value(outcome);
  }
}

void _expectSession(
  _Harness h, {
  required String cookie,
  required int uid,
  String? name,
  bool loggedIn = true,
  BiliBiliAccountStatus status = BiliBiliAccountStatus.valid,
  bool siteEnabled = true,
}) {
  expect(h.service.cookie, cookie);
  expect(h.service.uid, uid);
  expect(h.service.logined.value, loggedIn);
  expect(h.service.status.value, status);
  if (name != null) expect(h.service.name.value, name);
  expect(_site.cookie, siteEnabled ? cookie : '');
  expect(_site.userId, siteEnabled ? uid : 0);
  expect(h.storage.values[LocalStorageService.kBilibiliCookie], cookie);
}

void _expectExpired(_Harness h, {String cookie = _cookieA, int uid = 101}) {
  _expectSession(
    h,
    cookie: cookie,
    uid: uid,
    loggedIn: false,
    status: BiliBiliAccountStatus.expired,
    siteEnabled: false,
  );
  expect(h.service.statusText, '登录已失效，请重新登录');
}

Future<void> _completeInitialProfile(_Harness h) async {
  final loading = h.service.loadUserInfo();
  h.requests.single.response.complete(_profile(101, '账号 A'));
  await loading;
}

_Harness _restartService(_Harness previous) {
  final storage = previous.storage;
  Get.reset();
  Get.testMode = true;
  _site
    ..cookie = ''
    ..userId = 0;
  return _Harness(sharedStorage: storage);
}

Future<void> _rejectCurrentRequest(_Harness h) async {
  final loading = h.service.loadUserInfo();
  h.requests.last.response.complete({'code': -101});
  await loading;
}

List<String> _rejectedDigests(_Harness h) {
  final saved =
      h.storage.values[LocalStorageService.kBilibiliRejectedSessions] ??
          <String>[];
  expect(saved, isA<List>());
  final digests = List<String>.from(saved as List);
  expect(digests, everyElement(matches(RegExp(r'^[0-9a-f]{64}$'))));
  expect(digests.toSet(), hasLength(digests.length));
  return digests;
}

void _expectRejectedChecking(
  _Harness h, {
  String cookie = _cookieA,
  int uid = 101,
}) {
  _expectSession(
    h,
    cookie: cookie,
    uid: uid,
    loggedIn: false,
    status: BiliBiliAccountStatus.checking,
    siteEnabled: false,
  );
  expect(h.service.statusText, '正在验证登录状态');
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

  test('启动资料请求尚未返回，服务与站点已经使用 Cookie UID', () async {
    final h = _Harness();
    final loading = h.service.loadUserInfo();

    expect(h.requests, hasLength(1));
    expect(h.requests.single.cookie, _cookieA);
    _expectSession(
      h,
      cookie: _cookieA,
      uid: 101,
      status: BiliBiliAccountStatus.checking,
    );
    expect(h.service.statusText, '正在验证登录状态');

    h.requests.single.response.complete(_profile(101, '账号 A'));
    await loading;

    _expectSession(h, cookie: _cookieA, uid: 101, name: '账号 A');
    expect(h.service.statusText, '账号 A · 已登录');
    expect(h.messages, isEmpty);
  });

  test('启动资料请求失败仍保留 Cookie UID 与登录态', () async {
    final h = _Harness();
    final loading = h.service.loadUserInfo();

    h.requests.single.response.completeError(StateError('模拟资料接口不可用'));
    await loading;

    _expectSession(
      h,
      cookie: _cookieA,
      uid: 101,
      status: BiliBiliAccountStatus.unavailable,
    );
    expect(h.service.statusText, '暂时无法验证，点击重试');
    expect(h.messages, hasLength(1));
    expect(h.messages.single, contains('失败'));
  });

  for (final outcome in ['成功', '失效', '异常']) {
    test('账号 A 换为 B 后，旧 A 请求$outcome 不影响 B', () async {
      final h = _Harness();
      final oldLoading = h.service.loadUserInfo();
      final oldRequest = h.requests.single;

      h.service.setCookie(_cookieB);
      final currentLoading = h.service.loadUserInfo();
      _expectSession(
        h,
        cookie: _cookieB,
        uid: 202,
        status: BiliBiliAccountStatus.checking,
      );
      expect(h.requests.map((request) => request.cookie), [_cookieA, _cookieB]);

      h.requests.last.response.complete(_profile(202, '账号 B'));
      await currentLoading;
      _completeOldRequest(oldRequest, outcome);
      await oldLoading;

      _expectSession(h, cookie: _cookieB, uid: 202, name: '账号 B');
      expect(h.messages, isEmpty);
    });

    test('退出登录后，旧请求$outcome 不恢复账号或提示旧错误', () async {
      final h = _Harness();
      final loading = h.service.loadUserInfo();
      final oldRequest = h.requests.single;

      h.service.logout();
      _expectSession(
        h,
        cookie: '',
        uid: 0,
        name: '未登录',
        loggedIn: false,
        status: BiliBiliAccountStatus.loggedOut,
      );
      expect(h.service.statusText, '未登录');
      _completeOldRequest(oldRequest, outcome);
      await loading;
      await h.service.loadUserInfo();

      _expectSession(
        h,
        cookie: '',
        uid: 0,
        name: '未登录',
        loggedIn: false,
        status: BiliBiliAccountStatus.loggedOut,
      );
      expect(h.service.statusText, '未登录');
      expect(h.requests, hasLength(1));
      expect(h.messages, isEmpty);
    });

    test('A → B → A 后，第一次 A 的旧请求$outcome 不能影响新 A', () async {
      final h = _Harness();
      final firstLoading = h.service.loadUserInfo();
      final firstRequest = h.requests.single;

      h.service.setCookie(_cookieB);
      final bLoading = h.service.loadUserInfo();
      h.requests.last.response.complete(_profile(202, '账号 B'));
      await bLoading;

      h.service.setCookie(_cookieA);
      final latestLoading = h.service.loadUserInfo();
      expect(
        h.requests.map((request) => request.cookie),
        [_cookieA, _cookieB, _cookieA],
      );
      h.requests.last.response.complete(_profile(101, '新账号 A'));
      await latestLoading;
      _completeOldRequest(firstRequest, outcome);
      await firstLoading;

      _expectSession(h, cookie: _cookieA, uid: 101, name: '新账号 A');
      expect(h.messages, isEmpty);
    });
  }

  for (final storedCookie in [
    _cookieA,
    'SESSDATA=fixture-no-uid; bili_jct=fixture-no-uid',
  ]) {
    final uidSource = storedCookie == _cookieA ? '带 UID' : '未带 UID';
    test('资料字符串 mid 能用于 Cookie $uidSource 的账号', () async {
      final h = _Harness(storedCookie: storedCookie);
      final loading = h.service.loadUserInfo();

      h.requests.single.response.complete(_profile('101', '字符串 UID 账号'));
      await loading;

      _expectSession(h, cookie: storedCookie, uid: 101, name: '字符串 UID 账号');
      expect(h.messages, isEmpty);
    });
  }

  test('资料响应缺少 mid 时保留 Cookie UID，不退回匿名 0', () async {
    final h = _Harness();
    final loading = h.service.loadUserInfo();

    h.requests.single.response.complete({
      'code': 0,
      'data': {'uname': '缺少 mid 的账号'},
    });
    await loading;

    _expectSession(h, cookie: _cookieA, uid: 101, name: '缺少 mid 的账号');
    expect(h.messages, isEmpty);
  });

  test('资料 mid 与 Cookie 冲突只提示，不替换当前 UID 或登录态', () async {
    final h = _Harness();
    final loading = h.service.loadUserInfo();

    h.requests.single.response.complete(_profile(202, '冲突账号 B'));
    await loading;

    _expectSession(
      h,
      cookie: _cookieA,
      uid: 101,
      status: BiliBiliAccountStatus.unavailable,
    );
    expect(h.service.statusText, '暂时无法验证，点击重试');
    expect(h.service.name.value, isNot('冲突账号 B'));
    expect(h.messages, hasLength(1));
    expect(h.messages.single, contains('失败'));
  });

  test('同代次的启动和并发 loadUserInfo 只发出一次请求', () async {
    final h = _Harness();
    final loads = List.generate(3, (_) => h.service.loadUserInfo());

    _expectSession(
      h,
      cookie: _cookieA,
      uid: 101,
      status: BiliBiliAccountStatus.checking,
    );
    expect(h.requests, hasLength(1));
    h.requests.single.response.complete(_profile(101, '账号 A'));
    await Future.wait(loads);

    expect(h.requests, hasLength(1));
    _expectSession(h, cookie: _cookieA, uid: 101, name: '账号 A');
    expect(h.messages, isEmpty);
  });

  test('-101 明确失效时禁用站点凭据，但保留 Cookie 与 UID 供重试', () async {
    final h = _Harness();
    final loading = h.service.loadUserInfo();

    h.requests.single.response.complete({'code': -101});
    await loading;

    _expectExpired(h);
    expect(h.messages, hasLength(1));
    expect(h.messages.single, contains('登录已失效'));
  });

  test('失效账号重试成功后恢复站点凭据与已登录状态', () async {
    final h = _Harness();
    final firstLoading = h.service.loadUserInfo();
    h.requests.single.response.complete({'code': -101});
    await firstLoading;
    _expectExpired(h);
    h.messages.clear();

    final retry = h.service.loadUserInfo();
    expect(h.requests, hasLength(2));
    expect(h.requests.last.cookie, _cookieA);
    _expectSession(
      h,
      cookie: _cookieA,
      uid: 101,
      loggedIn: false,
      status: BiliBiliAccountStatus.checking,
      siteEnabled: false,
    );
    expect(h.service.statusText, '正在验证登录状态');

    h.requests.last.response.complete(_profile(101, '恢复的账号 A'));
    await retry;

    _expectSession(h, cookie: _cookieA, uid: 101, name: '恢复的账号 A');
    expect(h.service.statusText, '恢复的账号 A · 已登录');
    expect(h.messages, isEmpty);
  });

  test('失效后重试遇到网络异常仍显示失效，站点凭据保持禁用', () async {
    final h = _Harness();
    final firstLoading = h.service.loadUserInfo();
    h.requests.single.response.complete({'code': -101});
    await firstLoading;
    _expectExpired(h);
    h.messages.clear();

    final retry = h.service.loadUserInfo();
    expect(h.requests, hasLength(2));
    expect(h.requests.last.cookie, _cookieA);
    _expectSession(
      h,
      cookie: _cookieA,
      uid: 101,
      loggedIn: false,
      status: BiliBiliAccountStatus.checking,
      siteEnabled: false,
    );
    h.requests.last.response.completeError(StateError('模拟重试网络异常'));
    await retry;

    _expectExpired(h);
    expect(h.messages, hasLength(1));
    expect(h.messages.single, contains('失败'));
  });

  for (final code in [-352, -412, 500]) {
    test('已登录账号遇到非失效业务码 $code 时保留会话并允许重试', () async {
      final h = _Harness();
      await _completeInitialProfile(h);
      _expectSession(h, cookie: _cookieA, uid: 101, name: '账号 A');

      final loading = h.service.loadUserInfo();
      expect(h.requests, hasLength(2));
      h.requests.last.response.complete({'code': code});
      await loading;

      _expectSession(
        h,
        cookie: _cookieA,
        uid: 101,
        name: '账号 A',
        status: BiliBiliAccountStatus.unavailable,
      );
      expect(h.service.statusText, '暂时无法验证，点击重试');
      expect(h.messages, hasLength(1));
      expect(h.messages.single, contains('失败'));
    });
  }

  for (final fixture in <String, dynamic>{
    '返回 null': null,
    '返回非 Map 字符串': 'invalid profile response',
    '成功响应缺少 data': {'code': 0},
    'data 为列表': {'code': 0, 'data': <dynamic>[]},
    'data 为字符串': {'code': 0, 'data': 'invalid profile data'},
  }.entries) {
    final label = fixture.key;
    test('畸形资料响应（$label）不当成掉登录或清除凭据', () async {
      final h = _Harness();
      final loading = h.service.loadUserInfo();

      h.requests.single.response.complete(fixture.value);
      await loading;

      _expectSession(
        h,
        cookie: _cookieA,
        uid: 101,
        status: BiliBiliAccountStatus.unavailable,
      );
      expect(h.service.statusText, '暂时无法验证，点击重试');
      expect(h.messages, hasLength(1));
      expect(h.messages.single, contains('失败'));
    });
  }

  for (final fixture in <String, dynamic>{
    '失效': {'code': -101},
    '风控': {'code': -352},
    '畸形': {'code': 0, 'data': null},
    '异常': StateError('模拟静默请求异常'),
  }.entries) {
    final label = fixture.key;
    test('notify:false 的$label检查更新状态但不弹提示', () async {
      final h = _Harness();
      await _completeInitialProfile(h);

      final loading = h.service.loadUserInfo(notify: false);
      expect(h.requests, hasLength(2));
      expect(h.service.status.value, BiliBiliAccountStatus.checking);
      if (fixture.value is StateError) {
        h.requests.last.response.completeError(fixture.value);
      } else {
        h.requests.last.response.complete(fixture.value);
      }
      await loading;

      if (label == '失效') {
        _expectExpired(h);
      } else {
        _expectSession(
          h,
          cookie: _cookieA,
          uid: 101,
          name: '账号 A',
          status: BiliBiliAccountStatus.unavailable,
        );
        expect(h.service.statusText, '暂时无法验证，点击重试');
      }
      expect(h.messages, isEmpty);
    });
  }

  test('空 Cookie 启动及重复检查保持未登录，不请求资料接口', () async {
    final h = _Harness(storedCookie: '');

    await h.service.loadUserInfo();
    await h.service.loadUserInfo(notify: false);

    _expectSession(
      h,
      cookie: '',
      uid: 0,
      name: '未登录',
      loggedIn: false,
      status: BiliBiliAccountStatus.loggedOut,
    );
    expect(h.service.statusText, '未登录');
    expect(h.requests, isEmpty);
    expect(h.messages, isEmpty);
  });

  test('用户主动退出有效账号后清除凭据并显示未登录', () async {
    final h = _Harness();
    await _completeInitialProfile(h);
    _expectSession(h, cookie: _cookieA, uid: 101, name: '账号 A');

    h.service.logout();
    await h.service.loadUserInfo();

    _expectSession(
      h,
      cookie: '',
      uid: 0,
      name: '未登录',
      loggedIn: false,
      status: BiliBiliAccountStatus.loggedOut,
    );
    expect(h.service.statusText, '未登录');
    expect(h.requests, hasLength(1));
    expect(h.messages, isEmpty);
  });

  test('失效账号切换为 B 立即启用新 Cookie 并重新验证', () async {
    final h = _Harness();
    final firstLoading = h.service.loadUserInfo();
    h.requests.single.response.complete({'code': -101});
    await firstLoading;
    _expectExpired(h);
    h.messages.clear();

    h.service.setCookie(_cookieB);
    final loading = h.service.loadUserInfo();
    _expectSession(
      h,
      cookie: _cookieB,
      uid: 202,
      name: '已保存账号',
      status: BiliBiliAccountStatus.checking,
    );
    expect(h.service.statusText, '正在验证登录状态');
    expect(h.requests, hasLength(2));
    expect(h.requests.last.cookie, _cookieB);

    h.requests.last.response.complete(_profile(202, '账号 B'));
    await loading;

    _expectSession(h, cookie: _cookieB, uid: 202, name: '账号 B');
    expect(h.messages, isEmpty);
  });

  for (final outcome in ['成功', '失效', '异常']) {
    test('B 仍在验证时，旧 A 请求$outcome 不改变 checking 或清除新请求', () async {
      final h = _Harness();
      final oldLoading = h.service.loadUserInfo();
      final oldRequest = h.requests.single;
      h.service.setCookie(_cookieB);
      final currentLoading = h.service.loadUserInfo();

      _completeOldRequest(oldRequest, outcome);
      await oldLoading;
      _expectSession(
        h,
        cookie: _cookieB,
        uid: 202,
        name: '已保存账号',
        status: BiliBiliAccountStatus.checking,
      );
      expect(h.service.statusText, '正在验证登录状态');
      expect(h.messages, isEmpty);
      final duplicate = h.service.loadUserInfo();
      expect(h.requests, hasLength(2));

      h.requests.last.response.complete(_profile(202, '账号 B'));
      await Future.wait([currentLoading, duplicate]);
      _expectSession(h, cookie: _cookieB, uid: 202, name: '账号 B');
      expect(h.messages, isEmpty);
    });

    test('B 已确认失效后，旧 A 请求$outcome 不恢复凭据或改写失效状态', () async {
      final h = _Harness();
      final oldLoading = h.service.loadUserInfo();
      final oldRequest = h.requests.single;
      h.service.setCookie(_cookieB);
      final currentLoading = h.service.loadUserInfo();
      h.requests.last.response.complete({'code': -101});
      await currentLoading;
      _expectExpired(h, cookie: _cookieB, uid: 202);
      expect(h.messages, hasLength(1));
      expect(h.messages.single, contains('登录已失效'));

      _completeOldRequest(oldRequest, outcome);
      await oldLoading;

      _expectExpired(h, cookie: _cookieB, uid: 202);
      expect(h.service.name.value, '已保存账号');
      expect(h.messages, hasLength(1));
      expect(h.messages.single, contains('登录已失效'));
    });
  }

  test('同一失效 Cookie 重新粘贴后，等待与网络失败期间始终禁用凭据', () async {
    final h = _Harness();
    await _rejectCurrentRequest(h);
    _expectExpired(h);
    final rejected = _rejectedDigests(h);
    expect(rejected, hasLength(1));

    h.service.setCookie(_cookieA);
    final retry = h.service.loadUserInfo();
    _expectRejectedChecking(h);
    expect(_rejectedDigests(h), rejected);
    h.requests.last.response.completeError(StateError('模拟重新粘贴后的网络失败'));
    await retry;

    _expectExpired(h);
    expect(_rejectedDigests(h), rejected);
  });

  test('同 SESSDATA 的字段重排、空白与其它字段变化不能绕过失效标记', () async {
    final h = _Harness();
    await _rejectCurrentRequest(h);
    _expectExpired(h);
    final rejected = _rejectedDigests(h);
    expect(rejected, hasLength(1));
    const rearranged =
        ' bili_jct=fixture-refreshed ; DedeUserID=101 ; SESSDATA=fixture-a  ; buvid3=fixture-added; ';

    h.service.setCookie(rearranged);
    final retry = h.service.loadUserInfo();
    _expectRejectedChecking(h, cookie: rearranged);
    h.requests.last.response.complete({'code': -412});
    await retry;

    _expectExpired(h, cookie: rearranged);
    expect(_rejectedDigests(h), rejected);
  });

  test('没有 SESSDATA 时，分项空白和字段顺序变化仍识别为同一失效会话', () async {
    const original =
        'DedeUserID=101; bili_jct=fixture-legacy; fixture_token=legacy';
    const rearranged =
        ' fixture_token=legacy ; bili_jct=fixture-legacy;  DedeUserID=101; ';
    final h = _Harness(storedCookie: original);
    await _rejectCurrentRequest(h);
    _expectExpired(h, cookie: original);
    final rejected = _rejectedDigests(h);
    expect(rejected, hasLength(1));

    h.service.setCookie(rearranged);
    final retry = h.service.loadUserInfo();
    _expectRejectedChecking(h, cookie: rearranged);
    h.requests.last.response.completeError(StateError('模拟旧格式 Cookie 验证失败'));
    await retry;

    _expectExpired(h, cookie: rearranged);
    expect(_rejectedDigests(h), rejected);
  });

  for (final fixture in <String, dynamic>{
    '网络异常': StateError('模拟重启后的网络异常'),
    '风控 -352': {'code': -352},
    '风控 -412': {'code': -412},
    '服务错误 500': {'code': 500},
  }.entries) {
    final label = fixture.key;
    test('共享存储模拟重启后，失效会话的$label不启用凭据', () async {
      final first = _Harness();
      await _rejectCurrentRequest(first);
      _expectExpired(first);
      final rejected = _rejectedDigests(first);
      expect(rejected, hasLength(1));

      final restarted = _restartService(first);
      final loading = restarted.service.loadUserInfo();
      expect(restarted.service, isNot(same(first.service)));
      expect(restarted.requests, hasLength(1));
      expect(restarted.requests.single.cookie, _cookieA);
      _expectRejectedChecking(restarted);
      expect(_rejectedDigests(restarted), rejected);
      if (fixture.value is StateError) {
        restarted.requests.single.response.completeError(fixture.value);
      } else {
        restarted.requests.single.response.complete(fixture.value);
      }
      await loading;

      _expectExpired(restarted);
      expect(_rejectedDigests(restarted), rejected);
    });
  }

  test('重启后仅匹配账号的成功资料可恢复凭据，并持久清除失效标记', () async {
    final first = _Harness();
    await _rejectCurrentRequest(first);
    _expectExpired(first);
    expect(_rejectedDigests(first), hasLength(1));

    final restarted = _restartService(first);
    final loading = restarted.service.loadUserInfo();
    _expectRejectedChecking(restarted);
    restarted.requests.single.response.complete(_profile('101', '已恢复账号 A'));
    await loading;

    _expectSession(restarted, cookie: _cookieA, uid: 101, name: '已恢复账号 A');
    expect(_rejectedDigests(restarted), isEmpty);
    expect(
      restarted.storage.values[LocalStorageService.kBilibiliRejectedSessions],
      isEmpty,
    );

    final nextStart = _restartService(restarted);
    final nextLoading = nextStart.service.loadUserInfo();
    _expectSession(
      nextStart,
      cookie: _cookieA,
      uid: 101,
      status: BiliBiliAccountStatus.checking,
    );
    nextStart.requests.single.response.complete(_profile(101, '账号 A'));
    await nextLoading;
    _expectSession(nextStart, cookie: _cookieA, uid: 101, name: '账号 A');
    expect(_rejectedDigests(nextStart), isEmpty);
  });

  for (final fixture in <String, dynamic>{
    'UID 冲突': _profile(202, '冲突账号 B'),
    '缺少资料 data': {'code': 0},
  }.entries) {
    final label = fixture.key;
    test('重启后 code 0 但$label的响应仍不能清除失效标记', () async {
      final first = _Harness();
      await _rejectCurrentRequest(first);
      final rejected = _rejectedDigests(first);
      expect(rejected, hasLength(1));

      final restarted = _restartService(first);
      final loading = restarted.service.loadUserInfo();
      _expectRejectedChecking(restarted);
      restarted.requests.single.response.complete(fixture.value);
      await loading;

      _expectExpired(restarted);
      expect(_rejectedDigests(restarted), rejected);
    });
  }

  for (final fixture in <String, String>{
    '另一账号 B': _cookieB,
    '同 UID 的新会话':
        'DedeUserID=101; SESSDATA=fixture-a-new; bili_jct=fixture-a-new',
  }.entries) {
    final label = fixture.key;
    final nextCookie = fixture.value;
    final nextUid = nextCookie == _cookieB ? 202 : 101;
    test('旧会话的失效摘要不会误拒$label，也不会在换号时被清除', () async {
      final h = _Harness();
      await _rejectCurrentRequest(h);
      _expectExpired(h);
      final rejected = _rejectedDigests(h);
      expect(rejected, hasLength(1));

      h.service.setCookie(nextCookie);
      final loading = h.service.loadUserInfo();
      _expectSession(
        h,
        cookie: nextCookie,
        uid: nextUid,
        status: BiliBiliAccountStatus.checking,
      );
      h.requests.last.response.completeError(StateError('模拟新会话网络失败'));
      await loading;
      _expectSession(
        h,
        cookie: nextCookie,
        uid: nextUid,
        status: BiliBiliAccountStatus.unavailable,
      );
      expect(_rejectedDigests(h), rejected);

      h.service.setCookie(_cookieA);
      final oldSessionCheck = h.service.loadUserInfo();
      _expectRejectedChecking(h);
      h.requests.last.response.complete({'code': -352});
      await oldSessionCheck;
      _expectExpired(h);
      expect(_rejectedDigests(h), rejected);
    });
  }

  test('用户主动退出清除持久拒绝摘要，重启保持空账号且不发请求', () async {
    final h = _Harness();
    await _rejectCurrentRequest(h);
    _expectExpired(h);
    h.service.setCookie(_cookieB);
    await _rejectCurrentRequest(h);
    _expectExpired(h, cookie: _cookieB, uid: 202);
    expect(_rejectedDigests(h), hasLength(2));

    h.service.logout();
    await h.service.loadUserInfo();
    _expectSession(
      h,
      cookie: '',
      uid: 0,
      name: '未登录',
      loggedIn: false,
      status: BiliBiliAccountStatus.loggedOut,
    );
    expect(_rejectedDigests(h), isEmpty);
    expect(
      h.storage.values[LocalStorageService.kBilibiliRejectedSessions],
      isEmpty,
    );

    final restarted = _restartService(h);
    await restarted.service.loadUserInfo();
    _expectSession(
      restarted,
      cookie: '',
      uid: 0,
      name: '未登录',
      loggedIn: false,
      status: BiliBiliAccountStatus.loggedOut,
    );
    expect(restarted.requests, isEmpty);
    expect(_rejectedDigests(restarted), isEmpty);
  });

  test('多个账号分别失效，成功验证 A 只清除 A 的摘要并保留 B 的拒绝', () async {
    final h = _Harness();
    await _rejectCurrentRequest(h);
    _expectExpired(h);
    final aDigest = _rejectedDigests(h).single;

    h.service.setCookie(_cookieB);
    await _rejectCurrentRequest(h);
    _expectExpired(h, cookie: _cookieB, uid: 202);
    final both = _rejectedDigests(h);
    expect(both, hasLength(2));
    expect(both, contains(aDigest));
    final bDigest = both.singleWhere((digest) => digest != aDigest);

    h.service.setCookie(_cookieA);
    final aLoading = h.service.loadUserInfo();
    _expectRejectedChecking(h);
    h.requests.last.response.complete(_profile(101, '恢复的账号 A'));
    await aLoading;
    _expectSession(h, cookie: _cookieA, uid: 101, name: '恢复的账号 A');
    expect(_rejectedDigests(h), [bDigest]);

    h.service.setCookie(_cookieB);
    final bLoading = h.service.loadUserInfo();
    _expectRejectedChecking(h, cookie: _cookieB, uid: 202);
    h.requests.last.response.completeError(StateError('模拟 B 仍无法验证'));
    await bLoading;
    _expectExpired(h, cookie: _cookieB, uid: 202);
    expect(_rejectedDigests(h), [bDigest]);

    final restarted = _restartService(h);
    final recoveredB = restarted.service.loadUserInfo();
    _expectRejectedChecking(restarted, cookie: _cookieB, uid: 202);
    restarted.requests.single.response.complete(_profile(202, '恢复的账号 B'));
    await recoveredB;
    _expectSession(restarted, cookie: _cookieB, uid: 202, name: '恢复的账号 B');
    expect(_rejectedDigests(restarted), isEmpty);
  });

  test('换号后迟到的旧 -101 不写入拒绝摘要，也不妨碍重新使用原会话', () async {
    final h = _Harness();
    final oldLoading = h.service.loadUserInfo();
    final oldRequest = h.requests.single;
    h.service.setCookie(_cookieB);
    final bLoading = h.service.loadUserInfo();
    h.requests.last.response.complete(_profile(202, '账号 B'));
    await bLoading;

    oldRequest.response.complete({'code': -101});
    await oldLoading;
    _expectSession(h, cookie: _cookieB, uid: 202, name: '账号 B');
    expect(_rejectedDigests(h), isEmpty);

    h.service.setCookie(_cookieA);
    final aLoading = h.service.loadUserInfo();
    _expectSession(
      h,
      cookie: _cookieA,
      uid: 101,
      status: BiliBiliAccountStatus.checking,
    );
    h.requests.last.response.complete(_profile(101, '账号 A'));
    await aLoading;
    _expectSession(h, cookie: _cookieA, uid: 101, name: '账号 A');
    expect(_rejectedDigests(h), isEmpty);
  });

  test('A → B → A 的新 A 已失效时，最早 A 的成功不能清除持久拒绝摘要', () async {
    final h = _Harness();
    final oldLoading = h.service.loadUserInfo();
    final oldRequest = h.requests.single;
    h.service.setCookie(_cookieB);
    final bLoading = h.service.loadUserInfo();
    h.requests.last.response.complete(_profile(202, '账号 B'));
    await bLoading;
    h.service.setCookie(_cookieA);
    await _rejectCurrentRequest(h);
    _expectExpired(h);
    final rejected = _rejectedDigests(h);
    expect(rejected, hasLength(1));

    oldRequest.response.complete(_profile(101, '最早的旧账号 A'));
    await oldLoading;
    _expectExpired(h);
    expect(_rejectedDigests(h), rejected);

    final restarted = _restartService(h);
    final loading = restarted.service.loadUserInfo();
    _expectRejectedChecking(restarted);
    restarted.requests.single.response.complete({'code': -352});
    await loading;
    _expectExpired(restarted);
    expect(_rejectedDigests(restarted), rejected);
  });

  test('持久拒绝列表只含唯一的 64 位十六进制摘要，不额外保存原始凭据', () async {
    final h = _Harness();
    await _rejectCurrentRequest(h);
    _expectExpired(h);
    final rejected = _rejectedDigests(h);
    expect(rejected, hasLength(1));
    final saved =
        h.storage.values[LocalStorageService.kBilibiliRejectedSessions];
    expect(saved, isA<List>());
    for (final credential in [_cookieA, 'fixture-a', 'SESSDATA', 'bili_jct']) {
      expect(saved.toString(), isNot(contains(credential)));
    }
    expect(h.storage.values[LocalStorageService.kBilibiliCookie], _cookieA);
  });
}
