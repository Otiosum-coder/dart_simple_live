import 'dart:async';

import 'package:simple_live_core/simple_live_core.dart';

import 'package:simple_live_core/src/common/web_socket_util.dart';
import 'package:test/test.dart';
import 'package:web_socket_channel/io.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

class _Sink implements WebSocketSink {
  final sent = <dynamic>[];
  int closes = 0;
  bool failClose = false;
  Completer<void>? closeGate;

  @override
  void add(dynamic data) => sent.add(data);
  @override
  Future<void> close([int? closeCode, String? closeReason]) {
    closes++;
    if (failClose) return Future<void>.error(StateError('fixture-close-failed'));
    return closeGate?.future ?? Future<void>.value();
  }

  @override
  Future<void> get done => Future<void>.value();
  @override
  void addError(Object error, [StackTrace? stackTrace]) => throw error;
  @override
  Future<void> addStream(Stream<dynamic> stream) async {
    await for (final data in stream) {
      add(data);
    }
  }
}

class _Channel implements IOWebSocketChannel {
  _Channel() {
    incoming.onCancel = () {
      cancels++;
      return cancelGate?.future;
    };
  }

  final handshake = Completer<void>();
  final incoming = StreamController<dynamic>(sync: true);
  Completer<void>? cancelGate;
  int cancels = 0;
  @override
  final _Sink sink = _Sink();
  @override
  Future<void> get ready => handshake.future;
  @override
  Stream<dynamic> get stream => incoming.stream;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);

  void allowCleanup() {
    final cancel = cancelGate;
    if (cancel != null && !cancel.isCompleted) cancel.complete();
    final close = sink.closeGate;
    if (close != null && !close.isCompleted) close.complete();
    sink.closeGate = null;
    sink.failClose = false;
  }

  Future<void> dispose() async {
    if (!handshake.isCompleted) handshake.complete();
    await incoming.close();
  }
}

class _Receiver {
  _Receiver(this.stop, this.attach);
  final Future Function() stop;
  final void Function(WebScoketUtils) attach;
}

_Receiver _receiver(String platform, void Function() onReady) {
  switch (platform) {
    case 'douyu':
      final danmaku = DouyuDanmaku()..onReady = onReady;
      return _Receiver(danmaku.stop, (socket) => danmaku.webScoketUtils = socket);
    case 'huya':
      final danmaku = HuyaDanmaku()..onReady = onReady;
      return _Receiver(danmaku.stop, (socket) => danmaku.webScoketUtils = socket);
    case 'douyin':
      final danmaku = DouyinDanmaku()..onReady = onReady;
      return _Receiver(danmaku.stop, (socket) => danmaku.webScoketUtils = socket);
    default:
      throw ArgumentError.value(platform);
  }
}

WebScoketUtils _socket(_Channel channel, {void Function()? onReady}) =>
    WebScoketUtils(
      url: 'wss://shutdown.invalid',
      heartBeatTime: 1000,
      onReady: onReady,
      channelFactory: (url, {connectTimeout, headers}) => channel,
    );

class _Sender {
  _Sender() {
    danmaku = DouyuDanmaku(
      senderSocketFactory: ({
        required url,
        required heartBeatTime,
        required headers,
        required onMessage,
        required onReady,
        required onHeartBeat,
        required onReconnect,
        required onClose,
      }) {
        final channel = _Channel();
        channels.add(channel);
        final socket = WebScoketUtils(
          url: url,
          heartBeatTime: heartBeatTime,
          headers: headers,
          onMessage: onMessage,
          onReady: onReady,
          onHeartBeat: onHeartBeat,
          onReconnect: onReconnect,
          onClose: onClose,
          channelFactory: (url, {connectTimeout, headers}) => channel,
        );
        sockets.add(socket);
        return socket;
      },
    )..danmakuArgs = DouyuDanmakuArgs(
      roomId: '12306',
      uid: '12345',
      devid: 'fixture-device',
      jwt: 'fixture-jwt',
      ltkid: 'fixture-ltkid',
      stk: 'fixture-stk',
    );
  }

  late final DouyuDanmaku danmaku;
  final channels = <_Channel>[];
  final sockets = <WebScoketUtils>[];

  Future<void> dispose() async {
    for (final channel in channels) {
      channel.allowCleanup();
    }
    await danmaku.stop();
    for (final channel in channels) {
      await channel.dispose();
    }
  }
}

Future<void> _pump() async {
  for (var i = 0; i < 32; i++) {
    await Future<void>.value();
  }
}

void main() {
  late bool previousLogging;
  setUp(() {
    previousLogging = CoreLog.enableLog;
    CoreLog.enableLog = false;
  });
  tearDown(() => CoreLog.enableLog = previousLogging);

  for (final platform in ['douyu', 'huya', 'douyin']) {
    test('$platform stop awaits receiver cancel and close before ready', () async {
      var readyCalls = 0;
      final receiver = _receiver(platform, () => readyCalls++);
      final channel = _Channel();
      final socket = _socket(channel, onReady: () => readyCalls++);
      receiver.attach(socket);
      socket.connect();
      addTearDown(() async {
        channel.allowCleanup();
        await receiver.stop();
        await channel.dispose();
      });
      final cancel = channel.cancelGate = Completer<void>();
      final close = channel.sink.closeGate = Completer<void>();
      var completed = false;
      final stopping = receiver.stop().then((_) => completed = true);
      await _pump();
      expect(completed, isFalse);
      expect(channel.cancels, 1);
      expect(channel.sink.closes, 1);
      expect(channel.handshake.isCompleted, isFalse);
      cancel.complete();
      await _pump();
      expect(completed, isFalse);
      close.complete();
      await stopping;
      await receiver.stop();
      expect(channel.cancels, 1);
      expect(channel.sink.closes, 1);
      channel.handshake.complete();
      await _pump();
      expect(readyCalls, 0);
      expect(socket.status, SocketStatus.closed);
      expect(socket.heartBeatTimer, isNull);
    });

    test('$platform stop propagates receiver close failure and retries it', () async {
      final receiver = _receiver(platform, () {});
      final channel = _Channel();
      receiver.attach(_socket(channel)..connect());
      addTearDown(() async {
        channel.allowCleanup();
        await receiver.stop();
        await channel.dispose();
      });
      channel.sink.failClose = true;
      await expectLater(receiver.stop(), throwsStateError);
      expect(channel.cancels, 1);
      expect(channel.sink.closes, 1);
      channel.sink.failClose = false;
      await receiver.stop();
      await receiver.stop();
      expect(channel.cancels, 1);
      expect(channel.sink.closes, 2);
    });
  }

  test('douyu sender deactivation awaits close and permits same-value retry', () async {
    final sender = _Sender();
    addTearDown(sender.dispose);
    final sending = sender.danmaku.sendDanmaku('fixture-pending-login');
    await _pump();
    final channel = sender.channels.single;
    final close = channel.sink.closeGate = Completer<void>();
    var completed = false;
    final deactivating = sender.danmaku.setSenderActive(false).then<void>(
      (_) => fail('close must fail'),
      onError: (Object error) {
        expect(error, isStateError);
        completed = true;
      },
    );
    await _pump();
    expect(completed, isFalse);
    expect(await sending, contains('切换'));
    expect(channel.handshake.isCompleted, isFalse);
    close.completeError(StateError('fixture-sender-close'));
    await deactivating;
    channel.sink.closeGate = null;
    await sender.danmaku.setSenderActive(false);
    await sender.danmaku.setSenderActive(false);
    expect(channel.cancels, 1);
    expect(channel.sink.closes, 2);
    channel.handshake.complete();
    await _pump();
    expect(channel.sink.sent, isEmpty);
    expect(sender.channels, hasLength(1));
  });

  test('douyu stop joins sender deactivation and receiver cleanup', () async {
    final sender = _Sender();
    final receiver = _Channel();
    sender.danmaku.webScoketUtils = _socket(receiver)..connect();
    addTearDown(() async {
      receiver.allowCleanup();
      await sender.dispose();
      await receiver.dispose();
    });
    final sending = sender.danmaku.sendDanmaku('fixture-pending-login');
    await _pump();
    final channel = sender.channels.single;
    final close = channel.sink.closeGate = Completer<void>();
    final deactivating = sender.danmaku.setSenderActive(false);
    var completed = false;
    final stopping = sender.danmaku.stop().then((_) => completed = true);
    await _pump();
    expect(completed, isFalse);
    expect(receiver.sink.closes, 1);
    expect(channel.sink.closes, 1);
    expect(await sending, contains('切换'));
    close.complete();
    await Future.wait([deactivating, stopping]);
    await sender.danmaku.stop();
    expect(channel.cancels, 1);
    expect(channel.sink.closes, 1);
    expect(receiver.cancels, 1);
    expect(receiver.sink.closes, 1);
  });

  test('douyu stop propagates sender failure and retries only that sender', () async {
    final sender = _Sender();
    final receiver = _Channel();
    sender.danmaku.webScoketUtils = _socket(receiver)..connect();
    addTearDown(() async {
      receiver.allowCleanup();
      await sender.dispose();
      await receiver.dispose();
    });
    final sending = sender.danmaku.sendDanmaku('fixture-pending-login');
    await _pump();
    final channel = sender.channels.single;
    channel.sink.failClose = true;
    await expectLater(sender.danmaku.stop(), throwsStateError);
    expect(await sending, contains('切换'));
    channel.sink.failClose = false;
    await sender.danmaku.stop();
    await sender.danmaku.stop();
    expect(channel.cancels, 1);
    expect(channel.sink.closes, 2);
    expect(receiver.cancels, 1);
    expect(receiver.sink.closes, 1);
  });

  test('douyu stopped receiver login cannot join a replacement connection', () async {
    final danmaku = DouyuDanmaku();
    final old = _Channel();
    final current = _Channel();
    final oldSocket = _socket(old)..connect();
    danmaku.webScoketUtils = oldSocket;
    addTearDown(() async {
      old.allowCleanup();
      current.allowCleanup();
      await danmaku.stop();
      await old.dispose();
      await current.dispose();
    });
    old.handshake.complete();
    await _pump();
    final joining = danmaku.joinRoom(DouyuDanmakuArgs(roomId: 'old-room'));
    expect(old.sink.sent, hasLength(1));
    final stopping = danmaku.stop();
    final currentSocket = _socket(current)..connect();
    danmaku.webScoketUtils = currentSocket;
    current.handshake.complete();
    await Future.wait([stopping, joining]);
    await _pump();
    expect(old.sink.sent, hasLength(1));
    expect(current.sink.sent, isEmpty);
    expect(currentSocket.status, SocketStatus.connected);
  });
}
