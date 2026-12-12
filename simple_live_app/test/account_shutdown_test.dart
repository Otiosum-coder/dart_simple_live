import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart' hide Response;
import 'package:simple_live_app/app/constant.dart';
import 'package:simple_live_app/app/sites.dart';
import 'package:simple_live_app/services/account_shutdown_barrier.dart';
import 'package:simple_live_app/services/bilibili_account_service.dart';
import 'package:simple_live_app/services/config_write_guard.dart';
import 'package:simple_live_app/services/douyu_account_service.dart';
import 'package:simple_live_app/services/huya_account_service.dart';
import 'package:simple_live_app/services/huya_cookie_harvester.dart';
import 'package:simple_live_app/services/local_storage_service.dart';
import 'package:simple_live_core/simple_live_core.dart';
import 'package:simple_live_core/src/common/http_client.dart' as core_http;

const _biliA = 'DedeUserID=101; SESSDATA=shutdown-fixture-a';
const _biliB = 'DedeUserID=202; SESSDATA=shutdown-fixture-b';
const _huyaCookie = 'udb_uid=101; fixture=old';
const _douyuCookie = 'acf_uid=303; dy_did=shutdown-fixture; LTP0=fixture-ltp';

BiliBiliSite get _biliSite =>
    Sites.allSites[Constant.kBiliBili]!.liveSite as BiliBiliSite;
DouyuSite get _douyuSite =>
    Sites.allSites[Constant.kDouyu]!.liveSite as DouyuSite;

// 只排空已经排队的微任务；业务等待由明确的HTTP/存储门闩控制。
Future<void> _settle() => Future<void>(() {});

class _Storage extends LocalStorageService {
  final values = <dynamic, dynamic>{};
  final writes = <MapEntry<dynamic, dynamic>>[];
  Future<void> Function(dynamic key, dynamic value)? beforeWrite;
  bool closed = false;

  @override
  Future<void> init() async {}

  @override
  T getValue<T>(dynamic key, T defaultValue) {
    if (closed) throw StateError('storage closed');
    return values.containsKey(key) ? values[key] as T : defaultValue;
  }

  @override
  Future<void> setValue<T>(dynamic key, T value) async {
    if (closed) throw StateError('storage closed');
    writes.add(MapEntry(key, value));
    await beforeWrite?.call(key, value);
    if (closed) throw StateError('write after storage closed');
    values[key] = value;
  }
}

class _Adapter implements HttpClientAdapter {
  _Adapter(this.reply);
  final Future<ResponseBody> Function(RequestOptions) reply;

  @override
  Future<ResponseBody> fetch(RequestOptions options,
          Stream<Uint8List>? requestStream, Future<void>? cancelFuture) =>
      reply(options);

  @override
  void close({bool force = false}) {}
}

ResponseBody _huyaJson(bool loggedIn,
        {String nick = 'HTTP昵称', List<String> cookies = const []}) =>
    ResponseBody.fromString(
        jsonEncode({
          'isLogined': loggedIn,
          if (loggedIn) 'uid': 101,
          if (loggedIn) 'userNick': nick,
        }),
        200,
        headers: {
          Headers.contentTypeHeader: ['application/json'],
          if (cookies.isNotEmpty) 'set-cookie': cookies,
        });

class _HuyaHarness {
  _HuyaHarness({bool automaticChecks = false}) {
    dio.httpClientAdapter = _Adapter((options) {
      requests++;
      return reply(options);
    });
    service = HuyaAccountService(
      dio: dio,
      now: () => now,
      automaticChecks: automaticChecks,
      cookieHarvester: (jar) {
        harvests++;
        return harvest(jar);
      },
      readStorage: (key, fallback) => values[key] ?? fallback,
      writeStorage: (key, value) async {
        writes.add(MapEntry(key, value));
        await beforeWrite?.call(key, value);
        values[key] = value;
      },
      onCookieChanged: (_) {},
      onSessionLog: (_) {},
      onExpired: () {},
    );
    addTearDown(() => dio.close(force: true));
  }

  final dio = Dio();
  final now = DateTime.utc(2026, 1, 1);
  final values = <String, Object?>{};
  final writes = <MapEntry<String, Object?>>[];
  int requests = 0;
  int harvests = 0;
  late final HuyaAccountService service;
  Future<ResponseBody> Function(RequestOptions) reply =
      (_) async => _huyaJson(true);
  Future<HuyaCookieJar?> Function(HuyaCookieJar) harvest = (_) async => null;
  Future<void> Function(String key, Object? value)? beforeWrite;
}

Map<String, dynamic> _profile(int uid) => {
      'code': 0,
      'data': {'mid': uid, 'uname': '测试账号'},
    };

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Storage storage;

  setUp(() {
    Get.testMode = true;
    storage = _Storage();
    Get.put<LocalStorageService>(storage);
  });

  tearDown(() {
    Get.reset();
    _biliSite
      ..cookie = ''
      ..userId = 0;
    _douyuSite
      ..cookie = ''
      ..deviceId = ''
      ..onCookieExpired = null;
  });

  test('Bili退出仍等待被setCookie替换的旧HTTP及void入口的延迟保存', () async {
    final responses = <Completer<dynamic>>[];
    final service = BiliBiliAccountService(
      accountInfoLoader: (_) {
        final response = Completer<dynamic>();
        responses.add(response);
        return response.future;
      },
      onMessage: (_) {},
    )..cookie = _biliA;
    final old = service.loadUserInfo(notify: false);
    final saveStarted = Completer<void>();
    final save = Completer<void>();
    storage.beforeWrite = (key, _) {
      expect(key, LocalStorageService.kBilibiliCookie);
      saveStarted.complete();
      return save.future;
    };
    service.setCookie(_biliB);
    final current = service.loadUserInfo(notify: false);
    await saveStarted.future;
    expect(responses, hasLength(2));
    final status = service.status.value;
    final shutdown = service.prepareForShutdown();
    expect(identical(shutdown, service.prepareForShutdown()), isTrue);
    expect(service.status.value, status);
    expect(service.cookie, _biliB);
    var done = false;
    unawaited(shutdown.then<void>((_) { done = true; }));
    await service.loadUserInfo();
    service.setCookie(_biliA);
    service.logout();
    expect(responses, hasLength(2));
    expect(service.cookie, _biliB);
    responses[1].complete(_profile(202));
    await current;
    await _settle();
    expect(done, isFalse);
    save.complete();
    await _settle();
    expect(done, isFalse, reason: '旧请求虽不再拥有账号，仍必须被等待');
    responses[0].complete(_profile(101));
    await old;
    await shutdown;
    expect(service.uid, 202);
    expect(service.logined.value, isTrue);
    expect(storage.values[LocalStorageService.kBilibiliCookie], _biliB);
    storage.closed = true;
    service.onInit();
    await service.loadUserInfo();
    expect(responses, hasLength(2));
  });

  test('Bili退出后已接受失效HTTP仍保存结论并等待后续写入', () async {
    final response = Completer<dynamic>();
    final service = BiliBiliAccountService(
      accountInfoLoader: (_) => response.future,
      onMessage: (_) {},
    )
      ..cookie = _biliA
      ..uid = 101;
    service.logined.value = true;
    final accepted = service.loadUserInfo(notify: false);
    final saveStarted = Completer<void>();
    final save = Completer<void>();
    storage.beforeWrite = (key, _) {
      expect(key, LocalStorageService.kBilibiliRejectedSessions);
      saveStarted.complete();
      return save.future;
    };
    final shutdown = service.prepareForShutdown();
    var done = false;
    unawaited(shutdown.then<void>((_) { done = true; }));
    expect(service.logined.value, isTrue);
    response.complete({'code': -101});
    await saveStarted.future;
    await _settle();
    expect(done, isFalse);
    expect(service.status.value, BiliBiliAccountStatus.expired);
    expect(service.cookie, _biliA);
    save.complete();
    await accepted;
    await shutdown;
    expect(storage.values[LocalStorageService.kBilibiliRejectedSessions],
        hasLength(1));
    expect(service.logined.value, isFalse);
  });

  test('Bili保存失败仍等HTTP，显式再次退出只重试本地保存', () async {
    final response = Completer<dynamic>();
    final save = Completer<void>();
    var requests = 0;
    storage.beforeWrite = (_, __) => save.future;
    final service = BiliBiliAccountService(
      accountInfoLoader: (_) { requests++; return response.future; },
      onMessage: (_) {},
    );
    service.setCookie(_biliA);
    final shutdown = service.prepareForShutdown();
    var settled = false;
    final checked = expectLater(shutdown, throwsStateError)
        .whenComplete(() { settled = true; });
    save.completeError(StateError('injected storage failure'));
    await _settle();
    expect(settled, isFalse);
    response.complete(_profile(101));
    await checked;
    final retryStarted = Completer<void>();
    final retrySave = Completer<void>();
    storage.beforeWrite = (_, __) {
      retryStarted.complete();
      return retrySave.future;
    };
    final retry = service.prepareForShutdown();
    expect(identical(retry, shutdown), isFalse);
    expect(identical(retry, service.prepareForShutdown()), isTrue);
    var retried = false;
    unawaited(retry.then<void>((_) { retried = true; }));
    await retryStarted.future;
    await _settle();
    expect(retried, isFalse);
    expect(storage.values.containsKey(LocalStorageService.kBilibiliCookie), isFalse);
    retrySave.complete();
    await retry;
    expect(storage.values[LocalStorageService.kBilibiliCookie], _biliA);
    expect(requests, 1);
    expect(identical(retry, service.prepareForShutdown()), isTrue);
  });

  test('虎牙退出冻结新入口且等待延迟HTTP之后新追加的全部保存', () async {
    final h = _HuyaHarness();
    await h.service.setCookie(_huyaCookie);
    h.writes.clear();
    final httpStarted = Completer<void>();
    final response = Completer<ResponseBody>();
    h.reply = (_) { httpStarted.complete(); return response.future; };
    final accepted = h.service.checkSession(force: true);
    await httpStarted.future;
    final generation = h.service.sessionGeneration;
    final shutdown = h.service.prepareForShutdown();
    var done = false;
    unawaited(shutdown.then<void>((_) { done = true; }));
    expect(identical(shutdown, h.service.prepareForShutdown()), isTrue);
    expect(h.service.sessionGeneration, generation);
    expect(h.service.logined.value, isTrue);
    await h.service.checkSession(force: true);
    expect(await h.service.recoverSession(), isFalse);
    await h.service.harvestCookie();
    await h.service.fetchNickname();
    await h.service.setCookie('udb_uid=202; fixture=blocked');
    h.service.logout();
    expect(h.requests, 1);
    expect(h.harvests, 0);
    expect(h.writes, isEmpty);
    expect(h.service.cookie, _huyaCookie);
    expect(h.service.sessionGeneration, generation);
    final saveStarted = Completer<void>();
    final save = Completer<void>();
    h.beforeWrite = (key, _) async {
      if (key == LocalStorageService.kHuyaNickname) {
        saveStarted.complete();
        await save.future;
      }
    };
    response.complete(_huyaJson(true, cookies: [
      'fixture=new; Domain=.huya.com; Path=/',
    ]));
    await saveStarted.future;
    await _settle();
    expect(done, isFalse);
    expect(h.writes, hasLength(3));
    expect(h.service.nickname, 'HTTP昵称');
    save.complete();
    await accepted;
    await shutdown;
    expect(h.values[LocalStorageService.kHuyaCookie], contains('fixture=new'));
    expect(h.values[LocalStorageService.kHuyaNickname], 'HTTP昵称');
    expect(h.service.sessionGeneration, generation);
  });

  test('虎牙已接受恢复在退出后继续harvest和复检并保存，不加新重试', () async {
    final h = _HuyaHarness();
    await h.service.setCookie(_huyaCookie);
    final firstStarted = Completer<void>();
    final first = Completer<ResponseBody>();
    final recheckStarted = Completer<void>();
    final recheck = Completer<ResponseBody>();
    h.reply = (_) {
      if (h.requests == 1) { firstStarted.complete(); return first.future; }
      recheckStarted.complete();
      return recheck.future;
    };
    final harvestStarted = Completer<void>();
    final harvested = Completer<HuyaCookieJar?>();
    h.harvest = (_) { harvestStarted.complete(); return harvested.future; };
    final accepted = h.service.recoverSession();
    await firstStarted.future;
    final shutdown = h.service.prepareForShutdown();
    var done = false;
    unawaited(shutdown.then<void>((_) { done = true; }));
    first.complete(_huyaJson(false));
    await harvestStarted.future;
    expect(done, isFalse);
    harvested.complete(HuyaCookieJar.restore(
        'udb_uid=101; fixture=harvested', now: () => h.now));
    await recheckStarted.future;
    final saveStarted = Completer<void>();
    final save = Completer<void>();
    h.beforeWrite = (key, _) async {
      if (key == LocalStorageService.kHuyaNickname) {
        saveStarted.complete();
        await save.future;
      }
    };
    recheck.complete(_huyaJson(true));
    await saveStarted.future;
    await _settle();
    expect(done, isFalse);
    save.complete();
    expect(await accepted, isTrue);
    await shutdown;
    expect(h.requests, 2);
    expect(h.harvests, 1);
    expect(h.values[LocalStorageService.kHuyaCookie], contains('fixture=harvested'));
  });

  test('虎牙已接受手动补全在退出后完成harvest、HTTP验证和延迟保存', () async {
    final h = _HuyaHarness();
    await h.service.setCookie(_huyaCookie);
    final harvested = Completer<HuyaCookieJar?>();
    h.harvest = (_) => harvested.future;
    final httpStarted = Completer<void>();
    final response = Completer<ResponseBody>();
    h.reply = (_) { httpStarted.complete(); return response.future; };
    final accepted = h.service.harvestCookie();
    final shutdown = h.service.prepareForShutdown();
    var done = false;
    unawaited(shutdown.then<void>((_) { done = true; }));
    await _settle();
    expect(done, isFalse);
    harvested.complete(HuyaCookieJar.restore(
        'udb_uid=101; fixture=completed', now: () => h.now));
    await httpStarted.future;
    final saveStarted = Completer<void>();
    final save = Completer<void>();
    h.beforeWrite = (key, _) async {
      if (key == LocalStorageService.kHuyaNickname) {
        saveStarted.complete();
        await save.future;
      }
    };
    response.complete(_huyaJson(true));
    await saveStarted.future;
    await _settle();
    expect(done, isFalse);
    save.complete();
    await accepted;
    await shutdown;
    expect(h.requests, 1);
    expect(h.harvests, 1);
    expect(h.values[LocalStorageService.kHuyaCookie], contains('fixture=completed'));
  });

  test('虎牙切账号清空single-flight字段仍等待原账号HTTP', () async {
    final h = _HuyaHarness();
    await h.service.setCookie(_huyaCookie);
    final started = Completer<void>();
    final response = Completer<ResponseBody>();
    h.reply = (_) { started.complete(); return response.future; };
    final accepted = h.service.checkSession(force: true);
    await started.future;
    await h.service.setCookie('udb_uid=202; fixture=current');
    final generation = h.service.sessionGeneration;
    final shutdown = h.service.prepareForShutdown();
    var done = false;
    unawaited(shutdown.then<void>((_) { done = true; }));
    await _settle();
    expect(done, isFalse);
    response.complete(_huyaJson(true));
    await accepted;
    await shutdown;
    expect(h.service.uid, '202');
    expect(h.service.sessionGeneration, generation);
    expect(h.values[LocalStorageService.kHuyaCookie], 'udb_uid=202; fixture=current');
  });

  for (final token in [true, false]) {
    final label = token
        ? '斗鱼弹幕续期等待延迟HTTP及后续写入，退出拒绝新入口'
        : '斗鱼播放续期等待延迟HTTP及后续写入，退出拒绝新入口';
    test(label, () async {
      final started = Completer<void>();
      final rawResponse = Completer<core_http.RawHttpResult>();
      final playResponse = Completer<String>();
      var requests = 0;
      final service = DouyuAccountService(
        tokenLoader: (url, {header}) {
          requests++;
          expect(header?['Cookie'], _douyuCookie);
          started.complete();
          return rawResponse.future;
        },
        playCookieLoader: (
            {required dyDid, required ltp0, required currentCookie}) {
          requests++;
          expect(currentCookie, _douyuCookie);
          started.complete();
          return playResponse.future;
        },
      )..cookie = _douyuCookie;
      service.parseCookie();
      service.setSite();
      final Future<Object?> accepted =
          token ? service.refreshToken() : service.refreshPlayCookie();
      await started.future;
      final shutdown = service.prepareForShutdown();
      var done = false;
      unawaited(shutdown.then<void>((_) { done = true; }));
      expect(identical(shutdown, service.prepareForShutdown()), isTrue);
      expect(service.cookie, _douyuCookie);
      expect(service.logined.value, isTrue);
      expect(await service.refreshToken(), isFalse);
      expect(await service.refreshPlayCookie(), isNull);
      service.setCookie('acf_uid=404; fixture=blocked');
      service.logout();
      expect(service.cookie, _douyuCookie);
      expect(requests, 1);
      final saveStarted = Completer<void>();
      final save = Completer<void>();
      storage.beforeWrite = (key, _) {
        expect(key, LocalStorageService.kDouyuCookie);
        saveStarted.complete();
        return save.future;
      };
      if (token) {
        rawResponse.complete(core_http.RawHttpResult(
          statusCode: 200,
          setCookies: ['acf_dmjwt_token=fixture-new-dmjwt; Path=/'],
          body: '',
          finalUrl: 'https://www.douyu.com/',
        ));
      } else {
        playResponse.complete('$_douyuCookie; acf_jwt_token=fixture-new-play');
      }
      await saveStarted.future;
      await _settle();
      expect(done, isFalse);
      expect(service.logined.value, isTrue);
      save.complete();
      expect(await accepted, token ? isTrue : isA<String>());
      await shutdown;
      expect(storage.values[LocalStorageService.kDouyuCookie], service.cookie);
      expect(service.cookie,
          contains(token ? 'fixture-new-dmjwt' : 'fixture-new-play'));
      storage.closed = true;
      service.onInit();
      expect(await _douyuSite.onCookieExpired!(), isNull);
      expect(requests, 1);
    });
  }

  test('斗鱼启动microtask在排程后立即退出仍续完并等待延迟保存', () async {
    final expired = base64Url.encode(utf8.encode('{"exp":1}')).replaceAll('=', '');
    storage.values[LocalStorageService.kDouyuCookie] =
        '$_douyuCookie; acf_jwt_token=fixture.$expired.fixture';
    final started = Completer<void>();
    final response = Completer<String>();
    var requests = 0;
    final service = DouyuAccountService(
      tokenLoader: (_, {header}) => throw StateError('unexpected token HTTP request'),
      playCookieLoader: (
          {required dyDid, required ltp0, required currentCookie}) {
        requests++;
        started.complete();
        return response.future;
      },
    );
    service.onInit();
    expect(requests, 0);
    final shutdown = service.prepareForShutdown();
    var done = false;
    unawaited(shutdown.then<void>((_) { done = true; }));
    await started.future;
    expect(done, isFalse);
    final saveStarted = Completer<void>();
    final save = Completer<void>();
    storage.beforeWrite = (_, __) { saveStarted.complete(); return save.future; };
    response.complete('$_douyuCookie; acf_jwt_token=fixture-startup-new');
    await saveStarted.future;
    await _settle();
    expect(done, isFalse);
    save.complete();
    await shutdown;
    expect(requests, 1);
    expect(storage.values[LocalStorageService.kDouyuCookie],
        contains('fixture-startup-new'));
    expect(service.uid, '303');
    expect(service.logined.value, isTrue);
  });

  test('斗鱼void setCookie保存可被退出等待且完成后无存储访问', () async {
    final saveStarted = Completer<void>();
    final save = Completer<void>();
    storage.beforeWrite = (_, __) { saveStarted.complete(); return save.future; };
    final service = DouyuAccountService();
    service.setCookie(_douyuCookie);
    final shutdown = service.prepareForShutdown();
    var done = false;
    unawaited(shutdown.then<void>((_) { done = true; }));
    await saveStarted.future;
    await _settle();
    expect(done, isFalse);
    save.complete();
    await shutdown;
    storage.closed = true;
    service.setCookie('acf_uid=404');
    service.logout();
    service.onInit();
    expect(await service.refreshToken(), isFalse);
    expect(await service.refreshPlayCookie(), isNull);
    await _settle();
    expect(storage.writes, hasLength(1));
    expect(service.cookie, _douyuCookie);
    expect(service.logined.value, isTrue);
  });

  test('虎牙前台回调在prepare之后不再启动HTTP也不改变登录判定', () async {
    final h = _HuyaHarness(automaticChecks: true);
    h.service.cookie = _huyaCookie;
    h.service.parseCookie();
    final generation = h.service.sessionGeneration;
    await h.service.prepareForShutdown();
    h.service.didChangeAppLifecycleState(AppLifecycleState.resumed);
    h.service.onInit();
    await _settle();
    expect(h.requests, 0);
    expect(h.harvests, 0);
    expect(h.writes, isEmpty);
    expect(h.service.logined.value, isTrue);
    expect(h.service.sessionGeneration, generation);
  });

  test('已处理的Bili HTTP失败不会令退出永久失败或重发请求', () async {
    var requests = 0;
    final service = BiliBiliAccountService(
      accountInfoLoader: (_) {
        requests++;
        return Future<dynamic>.error(StateError('injected HTTP failure'));
      },
      onMessage: (_) {},
    )..cookie = _biliA;
    await service.loadUserInfo(notify: false);
    expect(service.status.value, BiliBiliAccountStatus.unavailable);
    final shutdown = service.prepareForShutdown();
    await shutdown;
    await service.prepareForShutdown();
    expect(requests, 1);
    expect(storage.writes, isEmpty);
  });

  test('恢复隔离拒写仍交回调用者，退出继续等待全部已接受任务', () async {
    final barrier = AccountShutdownBarrier();
    final accepted = Completer<void>();
    final work = barrier.track<void>(() => accepted.future);
    const refused = ConfigWriteRejectedException('恢复隔离拒写',
        recoveryRequired: true);
    await expectLater(barrier.persist('key', () async { throw refused; }),
        throwsA(same(refused)));
    var done = false;
    final closing = barrier.freezeAndWait().then<void>((_) { done = true; });
    await _settle();
    expect(done, isFalse);
    accepted.complete();
    await Future.wait([work, closing]);
    expect(done, isTrue);
  });

  test('忙拒绝转恢复隔离时，第一次退出重试一次即可结束', () async {
    final barrier = AccountShutdownBarrier();
    var attempts = 0;
    await expectLater(barrier.persist('key', () async {
      attempts++;
      throw ConfigWriteRejectedException('门禁拒写',
          recoveryRequired: attempts > 1);
    }), throwsA(isA<ConfigWriteRejectedException>()));
    await barrier.freezeAndWait();
    expect(attempts, 2);
    await barrier.freezeAndWait();
    expect(attempts, 2);
  });

  test('同key多次忙拒绝转隔离，旧的纯拒绝不会要求多次点击退出', () async {
    final barrier = AccountShutdownBarrier();
    var attempts = 0;
    for (var index = 0; index < 2; index++) {
      await expectLater(barrier.persist('key', () async {
        attempts++;
        throw ConfigWriteRejectedException('门禁拒写',
            recoveryRequired: attempts > 2);
      }), throwsA(isA<ConfigWriteRejectedException>()));
    }
    await barrier.freezeAndWait();
    expect(attempts, 3);
  });

  test('持续忙拒绝保留重试，许可恢复后必须真实完成保存', () async {
    final barrier = AccountShutdownBarrier();
    const busy = ConfigWriteRejectedException('正在替换',
        recoveryRequired: false);
    var blocked = true;
    var saved = false;
    var attempts = 0;
    await expectLater(barrier.persist('key', () async {
      attempts++;
      if (blocked) throw busy;
      saved = true;
    }), throwsA(same(busy)));
    await expectLater(barrier.freezeAndWait(), throwsA(same(busy)));
    expect(attempts, 2);
    expect(saved, isFalse);
    blocked = false;
    await barrier.freezeAndWait();
    expect(attempts, 3);
    expect(saved, isTrue);
  });

  test('同key新恢复拒绝不能覆盖旧真失败，重试拒绝仍保留原错误', () async {
    final barrier = AccountShutdownBarrier();
    final diskFailure = StateError('原始写盘失败');
    const isolated = ConfigWriteRejectedException('恢复隔离',
        recoveryRequired: true);
    var attempts = 0;
    await expectLater(barrier.persist('key', () async {
      attempts++;
      if (attempts == 1) throw diskFailure;
      throw isolated;
    }), throwsA(same(diskFailure)));
    await expectLater(barrier.persist('key', () async { throw isolated; }),
        throwsA(same(isolated)));
    await expectLater(barrier.freezeAndWait(), throwsA(same(diskFailure)));
    await expectLater(barrier.freezeAndWait(), throwsA(same(diskFailure)));
    await expectLater(barrier.freezeAndWait(), throwsA(same(diskFailure)));
    expect(attempts, 3);
  });

  test('同key新忙拒绝转隔离不能清除旧写盘失败', () async {
    final barrier = AccountShutdownBarrier();
    final diskFailure = StateError('已接受写入失败');
    await expectLater(barrier.persist('key', () async { throw diskFailure; }),
        throwsA(same(diskFailure)));
    var attempts = 0;
    await expectLater(barrier.persist('key', () async {
      attempts++;
      throw ConfigWriteRejectedException('门禁拒写',
          recoveryRequired: attempts > 1);
    }), throwsA(isA<ConfigWriteRejectedException>()));
    await expectLater(barrier.freezeAndWait(), throwsA(same(diskFailure)));
    expect(attempts, 2);
  });

  test('旧在途保存晚失败不能被新恢复拒绝移除', () async {
    final barrier = AccountShutdownBarrier();
    final diskFailure = StateError('迟到的真实磁盘失败');
    final saving = Completer<void>();
    final old = barrier.persist('key', () => saving.future);
    final oldChecked = expectLater(old, throwsA(same(diskFailure)));
    await expectLater(barrier.persist('key', () async {
      throw const ConfigWriteRejectedException('恢复隔离',
          recoveryRequired: true);
    }), throwsA(isA<ConfigWriteRejectedException>()));
    final closing = barrier.freezeAndWait();
    final closeChecked = expectLater(closing, throwsA(same(diskFailure)));
    saving.completeError(diskFailure);
    await Future.wait([oldChecked, closeChecked]);
  });

  test('普通配置异常即使带恢复标记也仍作为真实失败报告', () async {
    final barrier = AccountShutdownBarrier();
    const failure = ConfigReplacementException('真实配置操作失败',
        recoveryRequired: true);
    await expectLater(barrier.persist('key', () async { throw failure; }),
        throwsA(same(failure)));
    await expectLater(barrier.freezeAndWait(), throwsA(same(failure)));
  });

  test('普通track错误仍交给调用方，已完成后不毒化退出', () async {
    final barrier = AccountShutdownBarrier();
    await expectLater(barrier.track<void>(() {
      throw StateError('handled operation error');
    }), throwsStateError);
    await barrier.freezeAndWait();
  });

  test('同key旧保存晚失败不能覆盖更近期成功快照', () async {
    final barrier = AccountShutdownBarrier();
    final oldSave = Completer<void>();
    var oldAttempts = 0;
    final old = barrier.persist('key', () {
      oldAttempts++;
      return oldSave.future;
    });
    final checked = expectLater(old, throwsStateError);
    var latestStored = false;
    await barrier.persist('key', () async { latestStored = true; });
    oldSave.completeError(StateError('old save failed late'));
    await checked;
    await barrier.freezeAndWait();
    expect(latestStored, isTrue);
    expect(oldAttempts, 1);
  });

  test('旧保存晚成功不能清最新失败，重复退出直至真实重试成功才放行', () async {
    final barrier = AccountShutdownBarrier();
    final oldSave = Completer<void>();
    var oldAttempts = 0;
    final old = barrier.persist('key', () {
      oldAttempts++;
      return oldSave.future;
    });
    final retryStarted = Completer<void>();
    final retrySave = Completer<void>();
    var latestAttempts = 0;
    var latestStored = false;
    final latest = barrier.persist('key', () async {
      latestAttempts++;
      if (latestAttempts <= 2) throw StateError('latest save failed');
      retryStarted.complete();
      await retrySave.future;
      latestStored = true;
    });
    await expectLater(latest, throwsStateError);
    final first = barrier.freezeAndWait();
    final firstChecked = expectLater(first, throwsStateError);
    oldSave.complete();
    await old;
    await firstChecked;
    expect(latestAttempts, 1);
    final second = barrier.freezeAndWait();
    await expectLater(second, throwsStateError);
    expect(latestAttempts, 2);
    expect(latestStored, isFalse);
    final third = barrier.freezeAndWait();
    expect(identical(third, barrier.freezeAndWait()), isTrue);
    var done = false;
    unawaited(third.then<void>((_) { done = true; }));
    await retryStarted.future;
    await _settle();
    expect(done, isFalse);
    retrySave.complete();
    await third;
    expect(latestStored, isTrue);
    expect(latestAttempts, 3);
    expect(oldAttempts, 1);
    expect(identical(third, barrier.freezeAndWait()), isTrue);
  });
}
