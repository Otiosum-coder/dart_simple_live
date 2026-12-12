import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:get/get.dart';
import 'package:simple_live_app/app/constant.dart';
import 'package:simple_live_app/app/sites.dart';
import 'package:simple_live_app/models/account/bilibili_user_info_page.dart';
import 'package:simple_live_app/requests/http_client.dart';
import 'package:simple_live_app/services/account_shutdown_barrier.dart';
import 'package:simple_live_app/services/local_storage_service.dart';
import 'package:simple_live_core/simple_live_core.dart';

enum BiliBiliAccountStatus { loggedOut, checking, valid, expired, unavailable }

class BiliBiliAccountService extends GetxService {
  BiliBiliAccountService({
    Future<dynamic> Function(String cookie)? accountInfoLoader,
    void Function(String message)? onMessage,
  })  : _accountInfoLoader = accountInfoLoader ?? _fetchAccountInfo,
        _onMessage = onMessage ??
            ((message) {
              SmartDialog.showToast(message);
            });

  final Future<dynamic> Function(String cookie) _accountInfoLoader;
  final void Function(String message) _onMessage;
  int _accountGeneration = 0;
  Future<void>? _loadingUserInfo;
  final _shutdown = AccountShutdownBarrier();

  /// Freeze external work without invalidating accepted account responses.
  Future<void> prepareForShutdown() => _shutdown.freezeAndWait();
  final Set<String> _rejectedSessions = {};

  bool get _sessionRejected =>
      cookie.isNotEmpty &&
      _rejectedSessions.contains(_sessionFingerprint(cookie));

  // 会话身份只保留失效结论，不重复存储 Cookie 或 SESSDATA 原文。
  static String _sessionFingerprint(String cookie) {
    final parts = cookie
        .split(';')
        .map((part) => part.trim())
        .where((part) => part.isNotEmpty)
        .toList();
    String? session;
    for (final part in parts) {
      final separator = part.indexOf('=');
      if (separator > 0 && part.substring(0, separator).trim() == 'SESSDATA') {
        final value = part.substring(separator + 1).trim();
        if (value.isNotEmpty) session = value;
        break;
      }
    }
    // 调整非登录字段、顺序或空格不会重新启用同一失效会话。
    final identity =
        session != null ? 'SESSDATA=$session' : (parts..sort()).join(';');
    return sha256.convert(utf8.encode(identity)).toString();
  }

  Future<void> _saveRejectedSessions() {
    final rejected = _rejectedSessions.toList(growable: false);
    return _shutdown.persist(LocalStorageService.kBilibiliRejectedSessions,
        () => LocalStorageService.instance.setValue(
            LocalStorageService.kBilibiliRejectedSessions, rejected));
  }

  Future<void> _saveCookie(String value) => _shutdown.persist(
      LocalStorageService.kBilibiliCookie,
      () => LocalStorageService.instance
          .setValue(LocalStorageService.kBilibiliCookie, value));

  final status = BiliBiliAccountStatus.loggedOut.obs;

  String get statusText {
    switch (status.value) {
      case BiliBiliAccountStatus.loggedOut:
        return '未登录';
      case BiliBiliAccountStatus.checking:
        return '正在验证登录状态';
      case BiliBiliAccountStatus.valid:
        return name.value == '已登录' ? '已登录' : '${name.value} · 已登录';
      case BiliBiliAccountStatus.expired:
        return '登录已失效，请重新登录';
      case BiliBiliAccountStatus.unavailable:
        return '暂时无法验证，点击重试';
    }
  }

  static Future<dynamic> _fetchAccountInfo(String cookie) =>
      HttpClient.instance.getJson(
        'https://api.bilibili.com/x/member/web/account',
        header: {'Cookie': cookie},
        timeout: const Duration(seconds: 6),
      );
  static BiliBiliAccountService get instance =>
      Get.find<BiliBiliAccountService>();

  // 保持现有播放/弹幕入口兼容；已确认失效时禁用凭据，网络失败不误登出。
  var logined = false.obs;

  var cookie = "";
  var uid = 0;
  var name = "未登录".obs;

  @override
  void onInit() {
    if (!_shutdown.isAccepting) return;
    cookie = LocalStorageService.instance
        .getValue(LocalStorageService.kBilibiliCookie, "");
    _rejectedSessions.addAll(LocalStorageService.instance
        .getValue<List<dynamic>>(LocalStorageService.kBilibiliRejectedSessions,
            const <dynamic>[]).whereType<String>());
    uid = BiliBiliSite.uidFromCookie(cookie);
    name.value = cookie.isEmpty ? '未登录' : '已保存账号';
    logined.value = cookie.isNotEmpty && !_sessionRejected;
    // 先把已保存的 cookie 应用到站点，避免校验接口偶发失败时接口层还用着旧 cookie
    setSite();
    _startLoadUserInfo();
    super.onInit();
  }

  Future<void> loadUserInfo({bool notify = true}) {
    if (!_shutdown.isAccepting) return Future<void>.value();
    return _startLoadUserInfo(notify: notify);
  }

  Future<void> _startLoadUserInfo({bool notify = true}) {
    if (cookie.isEmpty) return Future<void>.value();
    if (_loadingUserInfo != null) return _loadingUserInfo!;
    final generation = _accountGeneration;
    final cookieSnapshot = cookie;
    late final Future<void> request;
    status.value = BiliBiliAccountStatus.checking;
    request = _shutdown
        .track<void>(() => _loadUserInfo(cookieSnapshot, generation, notify))
        .whenComplete(() {
      if (identical(_loadingUserInfo, request)) _loadingUserInfo = null;
    });
    _loadingUserInfo = request;
    return request;
  }

  bool _ownsAccount(String cookieSnapshot, int generation) =>
      generation == _accountGeneration && cookieSnapshot == cookie;

  Future<void> _loadUserInfo(
      String cookieSnapshot, int generation, bool notify) async {
    try {
      final result = await _accountInfoLoader(cookieSnapshot);
      if (!_ownsAccount(cookieSnapshot, generation)) return;
      if (result is Map && result['code'] == 0) {
        final data = Map<String, dynamic>.from(result['data']);
        final cookieUid = BiliBiliSite.uidFromCookie(cookieSnapshot);
        final responseUid = int.tryParse(data['mid']?.toString() ?? '') ?? 0;
        if (cookieUid > 0 && responseUid > 0 && cookieUid != responseUid) {
          throw const FormatException('哔哩哔哩账号信息不一致');
        }
        final resolvedUid = cookieUid > 0 ? cookieUid : responseUid;
        if (resolvedUid <= 0) throw const FormatException('哔哩哔哩账号缺少 UID');
        data['mid'] = resolvedUid;
        final info = BiliBiliUserInfoModel.fromJson(data);
        if (_rejectedSessions.remove(_sessionFingerprint(cookieSnapshot))) {
          await _saveRejectedSessions();
          if (!_ownsAccount(cookieSnapshot, generation)) return;
        }
        uid = resolvedUid;
        name.value =
            info.uname?.trim().isNotEmpty == true ? info.uname! : '已登录';
        logined.value = true;
        status.value = BiliBiliAccountStatus.valid;
        setSite();
      } else if (result is Map && result['code'] == -101) {
        // 明确未登录才标记失效，不把风控、服务异常或格式错误当成掉登录。
        // 保留本机凭据供用户重试/清除，但禁止继续发送给站点。
        _rejectedSessions.add(_sessionFingerprint(cookieSnapshot));
        logined.value = false;
        status.value = BiliBiliAccountStatus.expired;
        setSite();
        if (notify) _onMessage('哔哩哔哩登录已失效，请重新登录');
        await _saveRejectedSessions();
      } else {
        throw const FormatException('无法确认哔哩哔哩登录状态');
      }
    } catch (e) {
      if (_ownsAccount(cookieSnapshot, generation)) {
        status.value = _sessionRejected
            ? BiliBiliAccountStatus.expired
            : BiliBiliAccountStatus.unavailable;
        if (notify) _onMessage('获取哔哩哔哩用户信息失败，可前往账号管理重试');
      }
    }
  }

  void setSite() {
    var site = (Sites.allSites[Constant.kBiliBili]!.liveSite as BiliBiliSite);
    site.userId = _sessionRejected ? 0 : uid;
    site.cookie = _sessionRejected ? '' : cookie;
  }

  void setCookie(String cookie) {
    if (!_shutdown.isAccepting) return;
    _shutdown.track<void>(() => _setCookie(cookie));
  }

  Future<void> _setCookie(String cookie) async {
    _accountGeneration++;
    _loadingUserInfo = null;
    this.cookie = cookie;
    status.value = BiliBiliAccountStatus.loggedOut;
    uid = BiliBiliSite.uidFromCookie(cookie);
    name.value = cookie.isEmpty ? '未登录' : '已保存账号';
    final saved = _saveCookie(cookie);
    logined.value = cookie.isNotEmpty && !_sessionRejected;
    // 关键：立刻应用到站点。以前只在 loadUserInfo 成功后 setSite()，
    // 而 WebView / 二维码登录只调 setCookie()，导致登录成功但站点仍用旧 cookie
    // （重启后才生效）—— 移动端"登录了却像掉登录"就是这么来的
    setSite();
    await Future.wait<void>([saved, _startLoadUserInfo()]);
  }

  void logout() {
    if (!_shutdown.isAccepting) return;
    _shutdown.track<void>(_logout);
  }

  Future<void> _logout() async {
    _rejectedSessions.clear();
    status.value = BiliBiliAccountStatus.loggedOut;
    final generation = ++_accountGeneration;
    _loadingUserInfo = null;
    cookie = "";
    uid = 0;
    name.value = "未登录";
    setSite();
    final saved = _saveCookie("");
    logined.value = false;
    await Future.wait<void>([saved, _saveRejectedSessions()]);
    if (generation != _accountGeneration) return;

    if (Platform.isAndroid || Platform.isIOS) {
      CookieManager cookieManager = CookieManager.instance();
      await cookieManager.deleteAllCookies();
    }
  }
}
