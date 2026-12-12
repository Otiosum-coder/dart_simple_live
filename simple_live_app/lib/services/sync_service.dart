import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:get/get.dart';
import 'package:network_info_plus/network_info_plus.dart';
import 'package:simple_live_app/app/constant.dart';
import 'package:simple_live_app/app/controller/app_settings_controller.dart';
import 'package:simple_live_app/app/event_bus.dart';
import 'package:simple_live_app/app/log.dart';
import 'package:simple_live_app/app/utils.dart';
import 'package:simple_live_app/models/db/follow_user.dart';
import 'package:simple_live_app/models/db/follow_user_tag.dart';
import 'package:simple_live_app/models/db/history.dart';
import 'package:simple_live_app/services/bilibili_account_service.dart';
import 'package:simple_live_app/services/db_service.dart';
import 'package:simple_live_app/services/douyin_account_service.dart';
import 'package:simple_live_app/services/douyu_account_service.dart';
import 'package:simple_live_app/services/huya_account_service.dart';
import 'package:simple_live_app/services/local_storage_service.dart';
import 'package:udp/udp.dart';
import 'package:shelf/shelf.dart' as shelf;
import 'package:shelf/shelf_io.dart' as shelf_io;
import 'package:shelf_router/shelf_router.dart';
import 'package:uuid/uuid.dart';

class SyncService extends GetxService {
  SyncService({
    Future<UDP> Function()? bindUdp,
    Future<HttpServer> Function(shelf.Handler handler)? bindHttp,
  })  : _bindUdp = bindUdp ?? _defaultBindUdp,
        _bindHttp = bindHttp ?? _defaultBindHttp;

  final Future<UDP> Function() _bindUdp;
  final Future<HttpServer> Function(shelf.Handler handler) _bindHttp;
  StreamSubscription<Datagram?>? _udpSubscription;
  Future<void>? _udpInitialization;
  Future<void>? _httpInitialization;
  Future<void>? _shutdownFuture;
  final Map<Future<dynamic>, String> _pendingTasks = {};
  int _nextTaskId = 0;
  bool _shuttingDown = false;

  bool get _active => !_shuttingDown && !isClosed;

  static Future<UDP> _defaultBindUdp() =>
      UDP.bind(Endpoint.any(port: const Port(udpPort)));

  static Future<HttpServer> _defaultBindHttp(shelf.Handler handler) =>
      shelf_io.serve(handler, InternetAddress.anyIPv4, httpPort);

  void _syncShutdownLog(String message) {
    try {
      Log.d(message);
    } catch (_) {
      // 诊断日志故障不能改变同步服务的关闭行为。
    }
  }

  void _syncShutdownError(String message, StackTrace stackTrace) {
    try {
      Log.e(message, stackTrace);
    } catch (_) {
      // 诊断日志故障不能改变同步服务的关闭行为。
    }
  }

  Future<T> _traceSyncTask<T>(
    String label,
    FutureOr<T> Function() operation, {
    bool includeErrorMessage = true,
  }) {
    final elapsed = Stopwatch()..start();
    _syncShutdownLog('[SyncShutdown] $label started');
    return Future<T>.sync(operation).then<T>(
      (value) {
        _syncShutdownLog(
            '[SyncShutdown] $label completed in ${elapsed.elapsedMilliseconds}ms');
        return value;
      },
      onError: (Object error, StackTrace stackTrace) {
        final detail = includeErrorMessage ? ': $error' : '';
        _syncShutdownError(
          '[SyncShutdown] $label failed in ${elapsed.elapsedMilliseconds}ms '
          '(${error.runtimeType})$detail',
          stackTrace,
        );
        Error.throwWithStackTrace(error, stackTrace);
      },
    );
  }

  Future<T> _track<T>(
    String name,
    FutureOr<T> Function() work, {
    bool includeErrorMessage = true,
  }) {
    final label = '$name #${++_nextTaskId}';
    late final Future<T> task;
    task = _traceSyncTask<T>(
      'task $label',
      work,
      includeErrorMessage: includeErrorMessage,
    ).whenComplete(() => _pendingTasks.remove(task));
    _pendingTasks[task] = label;
    return task;
  }

  void _background(Future<void> work) {
    unawaited(work.catchError((Object error, StackTrace stack) {
      Log.logPrint('同步后台任务失败: $error');
    }));
  }

  shelf.Response _stoppingResponse() => shelf.Response(503,
      body:
          json.encode({'status': false, 'message': 'service is shutting down'}),
      headers: {'Content-Type': 'application/json'});

  FutureOr<shelf.Response> _dispatch(
      shelf.Handler handler, shelf.Request request) {
    if (!_active) return _stoppingResponse();
    return _track<shelf.Response>(
      'HTTP request',
      () => handler(request),
      includeErrorMessage: false,
    );
  }

  static SyncService get instance => Get.find<SyncService>();

  UDP? udp;
  RxList<SyncClinet> scanClients = <SyncClinet>[].obs;
  static const int udpPort = 23235;
  static const int httpPort = 23234;
  DeviceInfoPlugin deviceInfo = DeviceInfoPlugin();
  NetworkInfo networkInfo = NetworkInfo();
  HttpServer? server;
  var ipAddress = "".obs;
  var httpRunning = false.obs;
  var httpErrorMsg = "".obs;

  var deviceId = "";

  @override
  void onInit() {
    if (!_active) return;
    Log.d('TVService init');
    deviceId = (const Uuid().v4()).split('-').first;
    _background(listenUDP());
    _background(initServer());
    super.onInit();
  }

  /// 监听其他端UDP广播的回复
  Future<void> listenUDP() {
    if (!_active) return Future<void>.value();
    return _udpInitialization ??= _track<void>(
      'UDP listener initialization',
      () async {
        final socket = await _bindUdp();
        if (!_active) {
          await _traceSyncTask<void>(
              'late UDP socket close', () => socket.close());
          return;
        }
        udp = socket;
        _udpSubscription = socket.asStream().listen(listenUdp);
      },
    );
  }

  void listenUdp(Datagram? datagram) {
    if (!_active || datagram == null) return;
    var str = String.fromCharCodes(datagram.data);
    Log.i("Received: $str from ${datagram.address}:${datagram.port}");
    if (str.startsWith('{') && str.endsWith('}')) {
      var data = json.decode(str);
      //如果是自己的广播，就不处理
      if (data['id'] == deviceId) {
        return;
      }
      //处理Hello的广播
      if (data["type"] == "hello") {
        //如果http服务已经启动，就回复自己的信息
        if (httpRunning.value) {
          _background(sendInfo());
        }
        return;
      }
      // 处理其他端的广播
      // 地址直接从datagram中获取，能收到回复说明地址是可以连通的
      var address = datagram.address.address;
      //检查是否已经存在
      var index =
          scanClients.indexWhere((element) => element.address == address);
      if (index == -1) {
        scanClients.add(
          SyncClinet(
            id: data['id'],
            name: data['name'],
            address: address,
            port: httpPort,
            type: data['type'],
          ),
        );
      }
    }
  }

  /// 发送UDP广播至其他端
  Future<void> sendHello() {
    final socket = udp;
    if (!_active || socket == null) return Future<void>.value();
    return _track<void>('UDP hello broadcast', () async {
      await socket.send(
        json.encode({
          "id": deviceId,
          "type": "hello",
        }).codeUnits,
        Endpoint.broadcast(
          port: const Port(udpPort),
        ),
      );
      Log.i("send udp: hello");
    });
  }

  /// UDP广播自身信息
  Future<void> sendInfo() {
    final socket = udp;
    if (!_active || socket == null) return Future<void>.value();
    return _track<void>('UDP device info broadcast', () async {
      //var ip = await getLocalIP();

      var name = await getDeviceName();
      if (!_active || !identical(udp, socket)) return;

      var data = {
        "id": deviceId,
        "type": Platform.operatingSystem,
        //'version': Utils.packageInfo.version,
        "name": name,
        // 带上关注数量，方便用户在同步时判断该用哪边的数据
        "followCount": DBService.instance.getFollowList().length,
        //"address": ip,
        //"port": httpPort,
      };

      await socket.send(
        json.encode(data).codeUnits,
        Endpoint.broadcast(
          port: const Port(udpPort),
        ),
      );
      Log.i("send udp info: $data");
    });
  }

  Future<String> getDeviceName() async {
    var name = "SimpleLive-${Platform.operatingSystem}";
    if (Platform.isAndroid) {
      var info = await deviceInfo.androidInfo;
      name = info.model;
    } else if (Platform.isIOS) {
      var info = await deviceInfo.iosInfo;
      name = info.name;
    } else if (Platform.isMacOS) {
      var info = await deviceInfo.macOsInfo;
      name = info.computerName;
    } else if (Platform.isLinux) {
      var info = await deviceInfo.linuxInfo;
      name = info.name;
    } else if (Platform.isWindows) {
      var info = await deviceInfo.windowsInfo;
      name = info.userName;
    }
    return name;
  }

  void refreshClients() {
    if (!_active) return;
    scanClients.clear();
    _background(sendHello());
  }

  /// 读取本地IP
  /// - 如果是wifi，直接获取wifi的IP
  /// - 如果是有线，获取所有的IP，找到全部的IP
  Future<String> getLocalIP() async {
    String? ip = "";
    try {
      ip = await networkInfo.getWifiIP();
    } catch (e) {
      Log.logPrint(e);
    }
    try {
      if (ip == null || ip.isEmpty) {
        var interfaces = await NetworkInterface.list();
        var ipList = <String>[];
        for (var interface in interfaces) {
          for (var addr in interface.addresses) {
            if (addr.type.name == 'IPv4' &&
                !addr.address.startsWith('127') &&
                !addr.isMulticast &&
                !addr.isLoopback) {
              ipList.add(addr.address);
              break;
            }
          }
        }
        ip = ipList.join(';');
      }
    } catch (e) {
      Log.logPrint(e);
    }
    return ip ?? "";
  }

  /// 初始化HTTP服务
  Future<void> initServer() {
    if (!_active) return Future<void>.value();
    return _httpInitialization ??=
        _track<void>('HTTP server initialization', _startServer);
  }

  Future<void> _startServer() async {
    try {
      var serverRouter = Router();
      serverRouter.get('/', _helloRequest);
      serverRouter.get('/info', _infoRequest);
      // 反向同步：对方来拉取本机数据
      serverRouter.get('/sync/export', _exportRequest);
      serverRouter.post('/sync/follow', _syncFollowUserReuqest);
      serverRouter.post('/sync/tag', _syncFollowUserTagRequest);
      serverRouter.post('/sync/history', _syncHistoryReuqest);
      serverRouter.post('/sync/blocked_word', _syncBlockedWordReuqest);
      serverRouter.post('/sync/account/bilibili', _syncBiliAccountReuqest);
      serverRouter.post('/sync/account/douyu', _syncDouyuAccountRequest);
      serverRouter.post('/sync/account/huya', _syncHuyaAccountRequest);
      serverRouter.post('/sync/account/douyin', _syncDouyinAccountRequest);

      final boundServer =
          await _bindHttp((request) => _dispatch(serverRouter.call, request));
      if (!_active) {
        await _traceSyncTask<dynamic>(
          'late HTTP server close',
          () => boundServer.close(force: true),
        );
        return;
      }
      server = boundServer;

      // Enable content compression
      boundServer.autoCompress = true;

      httpRunning.value = true;

      var ip = await getLocalIP();
      if (!_active) return;
      ipAddress.value = ip;

      Log.d('Serving at http://$ip:${boundServer.port}');
    } catch (e) {
      if (!_active) rethrow;
      httpErrorMsg.value = e.toString();
      Log.logPrint(e);
    }
  }

  /// 测试服务能否正常访问
  shelf.Response _helloRequest(shelf.Request request) {
    return toJsonResponse({
      'status': true,
      'message': 'http server is running...',
      "version":
          'SimpeLive ${Platform.operatingSystem} v${Utils.packageInfo.version}',
    });
  }

  /// 发送自己的信息
  Future<shelf.Response> _infoRequest(shelf.Request request) async {
    var name = await getDeviceName();
    if (!_active) return _stoppingResponse();
    return toJsonResponse({
      "id": deviceId,
      'type': Platform.operatingSystem,
      'name': name,
      'version': Utils.packageInfo.version,
      'address': ipAddress.value,
      'port': httpPort,
      // 本机关注数量：对面显示出来，方便判断该用哪边的数据覆盖
      'followCount': DBService.instance.getFollowList().length,
    });
  }

  /// 导出本机数据（反向同步用：对方拉取后覆盖它自己）
  shelf.Response _exportRequest(shelf.Request request) {
    try {
      return toJsonResponse({
        'status': true,
        'follow':
            DBService.instance.getFollowList().map((e) => e.toJson()).toList(),
        'tag': DBService.instance
            .getFollowTagList()
            .map((e) => e.toJson())
            .toList(),
        'history':
            DBService.instance.getHistores().map((e) => e.toJson()).toList(),
      });
    } catch (e) {
      return toJsonResponse({'status': false, 'message': e.toString()});
    }
  }

  /// 同步关注用户列表
  Future<shelf.Response> _syncFollowUserReuqest(shelf.Request request) async {
    try {
      var overlay =
          int.parse(request.requestedUri.queryParameters['overlay'] ?? '0');

      var body = await request.readAsString();
      if (!_active) return _stoppingResponse();
      Log.d('Follow-user sync request received');
      var jsonBody = json.decode(body);
      if (overlay == 1) {
        await DBService.instance.followBox.clear();
      }
      for (var item in jsonBody) {
        var user = FollowUser.fromJson(item);
        await DBService.instance.followBox.put(user.id, user);
      }

      SmartDialog.showToast('已同步关注用户列表');
      EventBus.instance.emit(Constant.kUpdateFollow, 0);
      return toJsonResponse({
        'status': true,
        'message': 'success',
      });
    } catch (e) {
      return toJsonResponse({
        'status': false,
        'message': e.toString(),
      });
    }
  }

  /// 同步标签列表
  Future<shelf.Response> _syncFollowUserTagRequest(
      shelf.Request request) async {
    try {
      var overlay =
          int.parse(request.requestedUri.queryParameters['overlay'] ?? '0');

      var body = await request.readAsString();
      if (!_active) return _stoppingResponse();
      Log.d('Tag sync request received');
      var jsonBody = json.decode(body);
      if (overlay == 1) {
        await DBService.instance.tagBox.clear();
      }
      for (var item in jsonBody) {
        var tag = FollowUserTag.fromJson(item);
        await DBService.instance.tagBox.put(tag.id, tag);
      }

      SmartDialog.showToast('已同步标签列表');
      EventBus.instance.emit(Constant.kUpdateFollow, 0);
      return toJsonResponse({
        'status': true,
        'message': 'success',
      });
    } catch (e) {
      return toJsonResponse({
        'status': false,
        'message': e.toString(),
      });
    }
  }

  /// 同步观看记录
  Future<shelf.Response> _syncHistoryReuqest(shelf.Request request) async {
    try {
      var overlay =
          int.parse(request.requestedUri.queryParameters['overlay'] ?? '0');
      var body = await request.readAsString();
      if (!_active) return _stoppingResponse();
      Log.d('History sync request received');
      var jsonBody = json.decode(body);
      if (overlay == 1) {
        await DBService.instance.historyBox.clear();
      }
      for (var item in jsonBody) {
        var history = History.fromJson(item);
        if (DBService.instance.historyBox.containsKey(history.id)) {
          var old = DBService.instance.historyBox.get(history.id);
          //如果本地的更新时间比较新，就不更新
          if (old!.updateTime.isAfter(history.updateTime)) {
            continue;
          }
        }
        await DBService.instance.addOrUpdateHistory(history);
      }

      SmartDialog.showToast('已同步观看记录');
      EventBus.instance.emit(Constant.kUpdateHistory, 0);
      return toJsonResponse({
        'status': true,
        'message': 'success',
      });
    } catch (e) {
      return toJsonResponse({
        'status': false,
        'message': e.toString(),
      });
    }
  }

  /// 同步弹幕屏蔽词
  Future<shelf.Response> _syncBlockedWordReuqest(shelf.Request request) async {
    try {
      var overlay =
          int.parse(request.requestedUri.queryParameters['overlay'] ?? '0');
      var body = await request.readAsString();
      if (!_active) return _stoppingResponse();
      Log.d('Blocked-word sync request received');
      var jsonBody = json.decode(body);
      if (overlay == 1) {
        await AppSettingsController.instance.clearShieldList();
      }
      for (var keyword in jsonBody) {
        final word = keyword.trim();
        AppSettingsController.instance.shieldList.add(word);
        await LocalStorageService.instance.shieldBox.put(word, word);
      }
      SmartDialog.showToast('已同步弹幕屏蔽词');
      return toJsonResponse({
        'status': true,
        'message': 'success',
      });
    } catch (e) {
      return toJsonResponse({
        'status': false,
        'message': e.toString(),
      });
    }
  }

  /// 同步哔哩哔哩账号
  Future<shelf.Response> _syncBiliAccountReuqest(shelf.Request request) async {
    try {
      var body = await request.readAsString();
      if (!_active) return _stoppingResponse();
      Log.d('Bilibili account sync request received');
      var jsonBody = json.decode(body);
      var cookie = jsonBody['cookie'];
      BiliBiliAccountService.instance.setCookie(cookie);
      await BiliBiliAccountService.instance.loadUserInfo();
      SmartDialog.showToast('已同步哔哩哔哩账号');
      return toJsonResponse({
        'status': true,
        'message': 'success',
      });
    } catch (e) {
      return toJsonResponse({
        'status': false,
        'message': e.toString(),
      });
    }
  }

  /// 同步斗鱼账号
  Future<shelf.Response> _syncDouyuAccountRequest(shelf.Request request) async {
    try {
      var body = await request.readAsString();
      if (!_active) return _stoppingResponse();
      var jsonBody = json.decode(body);
      var cookie = (jsonBody['cookie'] ?? '').toString().trim();
      if (cookie.isEmpty) {
        return toJsonResponse({'status': false, 'message': '对方未登录斗鱼'});
      }
      Log.d('_syncDouyuAccountRequest: cookieLen=${cookie.length}');
      DouyuAccountService.instance.setCookie(cookie);
      SmartDialog.showToast('已同步斗鱼账号');
      return toJsonResponse({
        'status': true,
        'message': 'success',
      });
    } catch (e) {
      return toJsonResponse({
        'status': false,
        'message': e.toString(),
      });
    }
  }

  /// 同步虎牙账号
  Future<shelf.Response> _syncHuyaAccountRequest(shelf.Request request) async {
    try {
      var body = await request.readAsString();
      if (!_active) return _stoppingResponse();
      var jsonBody = json.decode(body);
      var cookie = (jsonBody['cookie'] ?? '').toString().trim();
      if (cookie.isEmpty) {
        return toJsonResponse({'status': false, 'message': '对方未登录虎牙'});
      }
      Log.d('_syncHuyaAccountRequest: cookieLen=${cookie.length}');
      await HuyaAccountService.instance.setCookie(cookie);
      await HuyaAccountService.instance.recoverSession();
      // Cookie 是补全过的那份的话，昵称可以直接查出来；查不到也不影响登录态
      if (HuyaAccountService.instance.logined.value) {
        await HuyaAccountService.instance.fetchNickname();
      }
      SmartDialog.showToast('已同步虎牙账号');
      return toJsonResponse({
        'status': true,
        'message': 'success',
      });
    } catch (e) {
      return toJsonResponse({
        'status': false,
        'message': e.toString(),
      });
    }
  }

  /// 同步抖音账号（自定义 ttwid + 登录 Cookie 分开传）
  Future<shelf.Response> _syncDouyinAccountRequest(
      shelf.Request request) async {
    try {
      var body = await request.readAsString();
      if (!_active) return _stoppingResponse();
      var jsonBody = json.decode(body);
      var cookie = (jsonBody['cookie'] ?? '').toString().trim();
      var loginCookie = (jsonBody['loginCookie'] ?? '').toString().trim();
      if (cookie.isEmpty && loginCookie.isEmpty) {
        return toJsonResponse({'status': false, 'message': '对方未登录抖音'});
      }
      Log.d('_syncDouyinAccountRequest: cookieLen=${cookie.length} '
          'loginCookieLen=${loginCookie.length}');
      if (cookie.isNotEmpty) {
        DouyinAccountService.instance.setCookie(cookie);
      }
      if (loginCookie.isNotEmpty) {
        DouyinAccountService.instance.setLoginCookie(loginCookie);
      }
      SmartDialog.showToast('已同步抖音账号');
      return toJsonResponse({
        'status': true,
        'message': 'success',
      });
    } catch (e) {
      return toJsonResponse({
        'status': false,
        'message': e.toString(),
      });
    }
  }

  shelf.Response toJsonResponse(Map<String, dynamic> data) {
    return shelf.Response.ok(
      json.encode(data),
      headers: {
        'Content-Type': 'application/json',
      },
      encoding: Encoding.getByName('utf-8'),
    );
  }

  /// Quiesce new requests before waiting for bound resources and active work.
  Future<void> shutdown() {
    if (_shutdownFuture != null) {
      _syncShutdownLog('[SyncShutdown] shutdown reused cached Future');
      return _shutdownFuture!;
    }
    _syncShutdownLog('[SyncShutdown] shutdown started');
    _shuttingDown = true;
    httpRunning.value = false;
    return _shutdownFuture = _finishShutdown();
  }

  Future<void> _finishShutdown() async {
    Log.d('SyncService close');
    final socket = udp;
    final listener = _udpSubscription;
    final boundServer = server;
    udp = null;
    _udpSubscription = null;
    server = null;
    final pending = _pendingTasks.entries.toList(growable: false);
    await Future.wait<void>([
      _traceSyncTask<void>('UDP socket close', () {
        socket?.close();
      }),
      _traceSyncTask<void>('UDP subscription cancel', () async {
        await listener?.cancel();
      }),
      _traceSyncTask<void>('HTTP server close', () async {
        await boundServer?.close(force: true);
      }),
      ...pending.map((entry) => _traceSyncTask<void>(
            'pending task ${entry.value}',
            () async {
              await entry.key;
            },
            includeErrorMessage: false,
          )),
    ], eagerError: false);
  }

  @override
  void onClose() {
    _background(shutdown());
    super.onClose();
  }
}

class SyncClinet {
  final String id;
  final String name;
  final String address;
  final int port;
  final String type;
  SyncClinet({
    required this.id,
    required this.name,
    required this.address,
    required this.port,
    required this.type,
  });
}
