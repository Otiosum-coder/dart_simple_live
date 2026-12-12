import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:simple_live_core/simple_live_core.dart';
import 'package:simple_live_core/src/common/web_socket_util.dart';
import 'package:test/test.dart';
import 'package:web_socket_channel/io.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

const _authTimeout = Duration(milliseconds: 17);
const _refreshTimeout = Duration(milliseconds: 23);
const _retryDelay = Duration(milliseconds: 7);

class _ManualTimer implements Timer {
  _ManualTimer(this.duration, this.periodic, this.callback);
  final Duration duration;
  final bool periodic;
  final void Function(Timer) callback;
  bool _active = true;
  int _tick = 0;

  @override
  bool get isActive => _active;
  @override
  int get tick => _tick;
  @override
  void cancel() => _active = false;

  void fire() {
    if (!_active) return;
    _tick++;
    if (!periodic) _active = false;
    callback(this);
  }
}

class _ManualTimers {
  final created = <_ManualTimer>[];
  List<_ManualTimer> get active => created.where((t) => t.isActive).toList();
  List<_ManualTimer> at(Duration duration) =>
      active.where((t) => t.duration == duration).toList();

  T run<T>(T Function() action) => runZoned(
    action,
    zoneSpecification: ZoneSpecification(
      createTimer: (self, parent, zone, duration, callback) {
        final timer = _ManualTimer(
          duration,
          false,
          (_) => zone.runGuarded(callback),
        );
        created.add(timer);
        return timer;
      },
      createPeriodicTimer: (self, parent, zone, duration, callback) {
        final timer = _ManualTimer(
          duration,
          true,
          (timer) => zone.runGuarded(() => callback(timer)),
        );
        created.add(timer);
        return timer;
      },
    ),
  );

  void fire(Duration duration) => at(duration).single.fire();
}

class _FakeSink implements WebSocketSink {
  final sent = <List<int>>[];
  int closes = 0;
  bool failAdd = false;
  Completer<void>? closeGate;

  @override
  void add(dynamic data) {
    if (failAdd) throw StateError('fixture-send-failed');
    sent.add(List<int>.from(data as List<int>));
  }

  @override
  Future<void> close([int? closeCode, String? closeReason]) {
    closes++;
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

class _FakeChannel implements IOWebSocketChannel {
  final handshake = Completer<void>();
  final incoming = StreamController<dynamic>(sync: true);
  @override
  final _FakeSink sink = _FakeSink();
  @override
  Future<void> get ready => handshake.future;
  @override
  Stream<dynamic> get stream => incoming.stream;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _TestDanmaku extends BiliBiliDanmaku {
  _TestDanmaku(WebSocketChannelFactory factory)
    : super(
        channelFactory: factory,
        authenticationTimeout: _authTimeout,
        refreshTimeout: _refreshTimeout,
        reconnectDelay: _retryDelay,
      );

  final loadedArgs = <BiliBiliDanmakuArgs>[];

  @override
  Future<void> loadRoomEmoticons(BiliBiliDanmakuArgs args) async {
    loadedArgs.add(args);
  }
}

BiliBiliDanmakuArgs _args(
  int revision, {
  Future<BiliBiliDanmakuArgs> Function()? refresh,
}) => BiliBiliDanmakuArgs(
  roomId: 6557640,
  token: 'fixture-token-$revision',
  buvid: 'fixture-buvid-$revision',
  serverHost: 'host-$revision.invalid',
  uid: revision,
  cookie: 'test-session-$revision',
  refresh: refresh,
);

class _Fixture {
  _Fixture() {
    danmaku = _TestDanmaku((url, {connectTimeout, headers}) {
      urls.add(url);
      requestHeaders.add(Map<String, dynamic>.from(headers ?? {}));
      final channel = _FakeChannel();
      channels.add(channel);
      return channel;
    });
    attachCallbacks();
  }

  late final _TestDanmaku danmaku;
  final timers = _ManualTimers();
  final channels = <_FakeChannel>[];
  final urls = <String>[];
  final requestHeaders = <Map<String, dynamic>>[];
  final closes = <String>[];
  final messages = <LiveMessage>[];
  int readyCalls = 0;

  void attachCallbacks() {
    danmaku.onReady = () => readyCalls++;
    danmaku.onClose = closes.add;
    danmaku.onMessage = messages.add;
  }

  Future<void> start(BiliBiliDanmakuArgs args) async {
    await timers.run(() => danmaku.start(args));
    await _pump();
  }

  Future<void> transportReady([_FakeChannel? channel]) async {
    (channel ?? channels.last).handshake.complete();
    await _pump();
  }

  void receive(List<int> data, [_FakeChannel? channel]) {
    (channel ?? channels.last).incoming.add(data);
  }

  Future<void> retry() async {
    timers.fire(_retryDelay);
    await _pump();
  }

  List<int> operations([_FakeChannel? channel]) =>
      (channel ?? channels.last).sink.sent.map(_operation).toList();

  Map<String, dynamic> join([_FakeChannel? channel]) {
    final packet = (channel ?? channels.last).sink.sent.firstWhere(
      (p) => _operation(p) == 7,
    );
    return jsonDecode(utf8.decode(packet.sublist(16))) as Map<String, dynamic>;
  }

  Future<void> dispose() async {
    for (final channel in channels) {
      final close = channel.sink.closeGate;
      if (close != null && !close.isCompleted) close.complete();
      channel.sink.closeGate = null;
    }
    await danmaku.stop();
    for (final channel in channels) {
      if (!channel.handshake.isCompleted) channel.handshake.complete();
      await channel.incoming.close();
    }
    await _pump();
    expect(timers.active, isEmpty);
  }
}

Future<void> _pump() async {
  for (var i = 0; i < 16; i++) {
    await Future<void>.value();
  }
}

int _operation(List<int> packet) =>
    ByteData.sublistView(Uint8List.fromList(packet)).getUint32(8);

List<int> _packet(int operation, List<int> body, {int version = 1}) {
  final packet = Uint8List(16 + body.length);
  final header = ByteData.sublistView(packet);
  header.setUint32(0, packet.length);
  header.setUint16(4, 16);
  header.setUint16(6, version);
  header.setUint32(8, operation);
  header.setUint32(12, 1);
  packet.setRange(16, packet.length, body);
  return packet;
}

List<int> _auth([String body = '{"code":0}']) => _packet(8, utf8.encode(body));

Map<String, dynamic> _chat(String text, {bool emoji = false}) {
  final info0 = List<dynamic>.filled(16, 0);
  info0[3] = 16777215;
  info0[13] = null;
  if (emoji) {
    info0[15] = {
      'extra': jsonEncode({
        'emots': {
          '[hi]': {
            'url': 'http://emoji.invalid/hi.png',
            'width': 64,
            'height': 64,
            'emoticon_unique': 'room_fixture',
          },
        },
      }),
    };
  }
  return {
    'cmd': 'DANMU_MSG',
    'info': [
      info0,
      text,
      [42, 'fixture-user'],
    ],
  };
}

List<int> _notice(String text, {bool emoji = false}) =>
    _packet(5, utf8.encode(jsonEncode(_chat(text, emoji: emoji))), version: 0);

void main() {
  late bool previousLogging;
  setUp(() {
    previousLogging = CoreLog.enableLog;
    CoreLog.enableLog = false;
  });
  tearDown(() => CoreLog.enableLog = previousLogging);

  test('stop waits for detached and current close without authentication', () async {
    final f = _Fixture();
    addTearDown(f.dispose);
    await f.start(_args(1));
    final old = f.channels.single;
    final oldClose = old.sink.closeGate = Completer<void>();
    final oldWrapper = f.danmaku.webScoketUtils!;
    await f.start(_args(2));
    final current = f.channels.last;
    final currentClose = current.sink.closeGate = Completer<void>();
    var completed = false;
    final closing = f.danmaku.stop().then((_) => completed = true);
    await _pump();
    expect(completed, isFalse);
    expect(f.danmaku.webScoketUtils, isNull);
    expect(f.timers.active, isEmpty);
    oldClose.complete();
    await _pump();
    expect(completed, isFalse);
    currentClose.complete();
    await closing;
    await f.danmaku.stop();
    expect(old.sink.closes, 1);
    expect(current.sink.closes, 1);
    old.handshake.complete();
    current.handshake.complete();
    oldWrapper.onReady?.call();
    oldWrapper.onMessage?.call(_auth());
    await _pump();
    expect(f.readyCalls, 0);
    expect(f.channels, hasLength(2));
    expect(f.operations(old), isEmpty);
    expect(f.operations(current), isEmpty);
    expect(f.timers.active, isEmpty);
  });

  test('stop propagates detached close failure and retries only failed socket', () async {
    final f = _Fixture();
    addTearDown(f.dispose);
    await f.start(_args(1));
    final old = f.channels.single;
    final oldClose = old.sink.closeGate = Completer<void>();
    await f.start(_args(2));
    final current = f.channels.last;
    final closing = expectLater(f.danmaku.stop(), throwsStateError);
    oldClose.completeError(StateError('fixture-detached-close'));
    await closing;
    expect(old.sink.closes, 1);
    expect(current.sink.closes, 1);
    old.sink.closeGate = null;
    await f.danmaku.stop();
    await f.danmaku.stop();
    expect(old.sink.closes, 2);
    expect(current.sink.closes, 1);
    expect(f.timers.active, isEmpty);
  });

  test('transport ready only joins; explicit op8 code0 readies once', () async {
    final f = _Fixture();
    addTearDown(f.dispose);
    var refreshCalls = 0;
    await f.start(
      _args(
        42,
        refresh: () async {
          refreshCalls++;
          return _args(43);
        },
      ),
    );
    expect(f.readyCalls, 0);
    expect(f.operations(), isEmpty);
    expect(refreshCalls, 0);
    await f.transportReady();
    expect(f.readyCalls, 0);
    expect(f.operations(), [7]);
    expect(f.join()['uid'], 42);
    f.timers.active.singleWhere((t) => t.periodic).fire();
    expect(f.operations(), [7]);
    f.receive(_packet(3, [0, 0, 0, 9]));
    f.receive(_notice('before-auth'));
    expect(f.readyCalls, 0);
    expect(f.timers.at(_authTimeout), hasLength(1));
    f.receive(_auth());
    expect(f.readyCalls, 1);
    expect(f.operations(), [7, 2]);
    expect(f.timers.at(_authTimeout), isEmpty);
    f.receive(_auth());
    f.receive(_auth('{"code":-101}'));
    expect(f.readyCalls, 1);
    expect(f.closes, isEmpty);
    f.timers.active.singleWhere((t) => t.periodic).fire();
    expect(f.operations(), [7, 2, 2]);
  });

  final invalidAuthBodies = <String, String>{
    'reject': '{"code":-101,"message":"fixture-secret"}',
    'missing-code': '{}',
    'string-code': '{"code":"0"}',
    'null-code': '{"code":null}',
    'non-object': '[]',
    'malformed-json': '{fixture-secret',
    'empty-body': '',
  };
  for (final entry in invalidAuthBodies.entries) {
    test(
      'invalid op8 ${entry.key} closes without ready or secret text',
      () async {
        final f = _Fixture();
        addTearDown(f.dispose);
        await f.start(_args(1));
        await f.transportReady();
        final old = f.channels.single;
        f.receive([..._auth(entry.value), ..._auth(), ..._notice('old-frame')]);
        expect(f.readyCalls, 0);
        expect(f.messages, isEmpty);
        expect(f.operations(old), [7]);
        expect(old.sink.closes, 1);
        expect(f.timers.at(_authTimeout), isEmpty);
        expect(f.timers.at(_retryDelay), hasLength(1));
        expect(f.closes, hasLength(1));
        expect(f.closes.single, isNot(contains('fixture-secret')));
        if (entry.key == 'reject') {
          expect(f.closes.single, contains('code=-101'));
        }
      },
    );
  }

  test(
    'unsolicited authentication before transport ready is ignored',
    () async {
      final f = _Fixture();
      addTearDown(f.dispose);
      await f.start(_args(1));
      f.receive(_auth());
      expect(f.readyCalls, 0);
      await f.transportReady();
      expect(f.readyCalls, 0);
      f.receive(_auth());
      expect(f.readyCalls, 1);
    },
  );

  test(
    'authentication timeout stays bounded despite op3 and op5 traffic',
    () async {
      final f = _Fixture();
      addTearDown(f.dispose);
      var refreshCalls = 0;
      await f.start(_args(1, refresh: () async => _args(++refreshCalls + 1)));
      for (var attempt = 0; attempt < 6; attempt++) {
        await f.transportReady();
        f.receive(_packet(3, [0, 0, 0, 9]));
        f.receive(_notice('not-authenticated'));
        f.timers.fire(_authTimeout);
        await _pump();
        expect(f.readyCalls, 0);
        if (attempt < 5) await f.retry();
      }
      expect(f.channels, hasLength(6));
      expect(refreshCalls, 5);
      expect(f.timers.active, isEmpty);
      expect(f.closes.last, contains('重连超过最大次数'));
    },
  );

  test(
    'disconnect refreshes host cookie uid token and buvid before socket',
    () async {
      final f = _Fixture();
      addTearDown(f.dispose);
      var refreshCalls = 0;
      final refreshed = Completer<BiliBiliDanmakuArgs>();
      await f.start(
        _args(
          1,
          refresh: () {
            refreshCalls++;
            return refreshed.future;
          },
        ),
      );
      await f.transportReady();
      f.receive(_auth());
      final old = f.channels.single;
      await old.incoming.close();
      await _pump();
      expect(f.closes, hasLength(1));
      expect(f.timers.at(_retryDelay), hasLength(1));
      await f.retry();
      expect(refreshCalls, 1);
      expect(f.channels, hasLength(1));
      refreshed.complete(_args(2));
      await _pump();
      expect(f.channels, hasLength(2));
      expect(f.urls, ['wss://host-1.invalid/sub', 'wss://host-2.invalid/sub']);
      expect(f.requestHeaders.last, {'cookie': _args(2).cookie});
      expect(f.danmaku.loadedArgs.last.uid, 2);
      await f.transportReady();
      expect(f.join(), containsPair('uid', 2));
      expect(f.join(), containsPair('key', 'fixture-token-2'));
      expect(f.join(), containsPair('buvid', 'fixture-buvid-2'));
      expect(f.readyCalls, 1);
      f.receive(_auth());
      expect(f.readyCalls, 2);
      // A returned args object may omit refresh; keep the original provider.
      await f.channels.last.incoming.close();
      await _pump();
      await f.retry();
      expect(refreshCalls, 2);
    },
  );

  for (final failure in ['reject', 'stream-error', 'handshake-error']) {
    test('persistent $failure exhausts a single retry budget', () async {
      final f = _Fixture();
      addTearDown(f.dispose);
      var refreshCalls = 0;
      await f.start(_args(1, refresh: () async => _args(++refreshCalls + 1)));
      for (var attempt = 0; attempt < 6; attempt++) {
        final channel = f.channels.last;
        if (failure == 'handshake-error') {
          channel.handshake.completeError(StateError('fixture-handshake'));
          channel.incoming.addError(StateError('fixture-stream'));
        } else {
          await f.transportReady();
          if (failure == 'reject') {
            f.receive(_auth('{"code":-101}'));
          } else {
            channel.incoming.addError(StateError('fixture-stream'));
          }
        }
        await _pump();
        expect(f.closes, hasLength(attempt + 1));
        if (attempt < 5) await f.retry();
      }
      expect(f.readyCalls, 0);
      expect(f.channels, hasLength(6));
      expect(refreshCalls, 5);
      expect(f.timers.active, isEmpty);
    });
  }

  test('only successful authentication renews the full retry budget', () async {
    final f = _Fixture();
    addTearDown(f.dispose);
    await f.start(_args(1));
    for (var attempt = 0; attempt < 5; attempt++) {
      await f.transportReady();
      f.receive(_auth('{"code":-101}'));
      await f.retry();
    }
    await f.transportReady();
    f.receive(_auth());
    expect(f.readyCalls, 1);
    for (var attempt = 0; attempt < 6; attempt++) {
      await f.channels.last.incoming.close();
      await _pump();
      if (attempt < 5) {
        await f.retry();
        await f.transportReady();
        f.receive(_notice('does-not-renew-budget'));
      }
    }
    expect(f.channels, hasLength(11));
    expect(f.readyCalls, 1);
    expect(f.timers.active, isEmpty);
  });

  for (final timesOut in [false, true]) {
    final failureName = timesOut ? 'timeout' : 'failure';
    test('refresh $failureName consumes retry budget', () async {
      final f = _Fixture();
      addTearDown(f.dispose);
      var refreshCalls = 0;
      final pending = <Completer<BiliBiliDanmakuArgs>>[];
      await f.start(
        _args(
          1,
          refresh: () {
            refreshCalls++;
            if (!timesOut) throw StateError('fixture-cookie-secret');
            final refresh = Completer<BiliBiliDanmakuArgs>();
            pending.add(refresh);
            return refresh.future;
          },
        ),
      );
      await f.transportReady();
      f.receive(_auth('{"code":-101}'));
      for (var retry = 0; retry < 5; retry++) {
        await f.retry();
        if (timesOut) {
          f.timers.fire(_refreshTimeout);
          await _pump();
        }
      }
      expect(refreshCalls, 5);
      expect(f.channels, hasLength(1));
      expect(f.timers.active, isEmpty);
      expect(f.closes.last, contains('重连超过最大次数'));
      expect(f.closes.join(), isNot(contains('fixture-cookie-secret')));
      for (final refresh in pending) {
        refresh.complete(_args(99));
      }
      await _pump();
      expect(f.channels, hasLength(1));
      expect(f.danmaku.danmakuArgs.uid, 1);
    });
  }

  for (final restart in [false, true]) {
    for (final lateFailure in [false, true]) {
      test(
        'late refresh restart=$restart failure=$lateFailure has no effects',
        () async {
          final f = _Fixture();
          addTearDown(f.dispose);
          final refresh = Completer<BiliBiliDanmakuArgs>();
          await f.start(_args(1, refresh: () => refresh.future));
          await f.transportReady();
          f.receive(_auth('{"code":-101}'));
          await f.retry();
          await f.danmaku.stop();
          if (restart) {
            f.attachCallbacks();
            await f.start(_args(7));
            await f.transportReady();
          }
          final closeCount = f.closes.length;
          if (lateFailure) {
            refresh.completeError(StateError('fixture-late-refresh'));
          } else {
            refresh.complete(_args(99));
          }
          await _pump();
          expect(f.channels, hasLength(restart ? 2 : 1));
          expect(f.danmaku.danmakuArgs.uid, restart ? 7 : 1);
          expect(f.closes, hasLength(closeCount));
          expect(f.readyCalls, 0);
          if (restart) {
            expect(f.join()['uid'], 7);
            f.receive(_auth());
            expect(f.readyCalls, 1);
          } else {
            expect(f.timers.active, isEmpty);
          }
        },
      );
    }
  }

  test(
    'new start drops old handshake auth and captured wrapper callbacks',
    () async {
      final f = _Fixture();
      addTearDown(f.dispose);
      await f.start(_args(1));
      final old = f.channels.single;
      final oldWrapper = f.danmaku.webScoketUtils!;
      await f.start(_args(2));
      await f.transportReady();
      old.handshake.complete();
      old.incoming.add(_auth());
      oldWrapper.onMessage?.call(_auth());
      oldWrapper.onReady?.call();
      oldWrapper.onClose?.call('fixture-old-error');
      oldWrapper.onReconnect?.call();
      await _pump();
      expect(f.readyCalls, 0);
      expect(f.closes, isEmpty);
      expect(f.operations(old), isEmpty);
      expect(f.join()['uid'], 2);
      expect(f.timers.at(_retryDelay), isEmpty);
      f.receive(_auth());
      expect(f.readyCalls, 1);
    },
  );

  test('direct new start discards an in-flight refresh without stop', () async {
    final f = _Fixture();
    addTearDown(f.dispose);
    final refresh = Completer<BiliBiliDanmakuArgs>();
    await f.start(_args(1, refresh: () => refresh.future));
    await f.transportReady();
    f.receive(_auth('{"code":-101}'));
    await f.retry();
    await f.start(_args(8));
    await f.transportReady();
    refresh.complete(_args(99));
    await _pump();
    expect(f.channels, hasLength(2));
    expect(f.danmaku.danmakuArgs.uid, 8);
    expect(f.join()['uid'], 8);
    expect(f.readyCalls, 0);
    expect(f.timers.at(_retryDelay), isEmpty);
    f.receive(_auth());
    expect(f.readyCalls, 1);
  });

  test('join send failure closes once and schedules one retry', () async {
    final f = _Fixture();
    addTearDown(f.dispose);
    await f.start(_args(1));
    final channel = f.channels.single;
    channel.sink.failAdd = true;
    await f.transportReady();
    expect(f.readyCalls, 0);
    expect(channel.sink.closes, 1);
    expect(f.closes, hasLength(1));
    expect(f.timers.at(_authTimeout), isEmpty);
    expect(f.timers.at(_retryDelay), hasLength(1));
    await f.retry();
    expect(f.channels, hasLength(2));
    await f.transportReady();
    f.receive(_auth());
    expect(f.readyCalls, 1);
  });

  test('stop from onReady suppresses following frames and heartbeat', () async {
    final f = _Fixture();
    addTearDown(f.dispose);
    await f.start(_args(1));
    await f.transportReady();
    final channel = f.channels.single;
    f.danmaku.onReady = () {
      f.readyCalls++;
      unawaited(f.danmaku.stop());
    };
    f.receive([..._auth(), ..._notice('stopped-frame')]);
    expect(f.readyCalls, 1);
    expect(f.messages, isEmpty);
    expect(f.operations(channel), [7]);
    expect(f.timers.active, isEmpty);
  });

  test(
    'op8 and multiple op5 frames in one message preserve order and emoji',
    () async {
      final f = _Fixture();
      addTearDown(f.dispose);
      await f.start(_args(42));
      await f.transportReady();
      f.receive([
        ..._auth(),
        ..._notice('one'),
        ..._notice('text [hi]', emoji: true),
      ]);
      expect(f.readyCalls, 1);
      expect(f.messages.map((m) => m.message), ['one', 'text [hi]']);
      expect(f.messages.last.isSelf, isTrue);
      expect(f.messages.last.imageUrls, ['https://emoji.invalid/hi.png']);
      expect(
        f.messages.last.spans!.where((s) => s.isImage).single.imageScale,
        1.45,
      );
    },
  );

  test(
    'zlib and brotli nested frames and legacy JSON bodies still decode',
    () async {
      final f = _Fixture();
      addTearDown(f.dispose);
      await f.start(_args(42));
      await f.transportReady();
      f.receive(_auth());
      f.receive(
        _packet(
          5,
          zlib.encode([
            ..._notice('zlib-one'),
            ..._notice('text [hi]', emoji: true),
          ]),
          version: 2,
        ),
      );
      f.receive(
        _packet(
          5,
          base64Decode(
            'G3sBIJwJtq2C9eaGi/2U4Y2hbGxHDDWIENKcFbJCn04J9UB1burzA4ROa3OTU0FTlru9vekD4F9bVFJrqzhoPWgYCAWAAVBQ2xwUZxeJrD+pp+O4wqJn6oyall7THza7COsWR2pjQgkllCgviiKOMgnDzQSHV1aYfLzt1t6xOWLSWFjwut0vc+/kn8Lav6Ppnb9IPqn5qkmPt6tSD7PCeru/86L8QbrMNmuf0PdgBQRTROGxKXWeijJWvoCtwS0M1aekoI7DS1bln4u/Fd5btD9RAQ==',
          ),
          version: 3,
        ),
      );
      f.receive(
        _packet(
          5,
          zlib.encode(utf8.encode(jsonEncode(_chat('zlib-json')))),
          version: 2,
        ),
      );
      f.receive(
        _packet(
          5,
          base64Decode(
            'CyeAeyJjbWQiOiJEQU5NVV9NU0ciLCJpbmZvIjpbWzAsMCwwLDE2Nzc3MjE1XSwiYnJvdGxpLWpzb24iLFs0MiwiZml4dHVyZS11c2VyIl1dfQM=',
          ),
          version: 3,
        ),
      );
      expect(f.readyCalls, 1);
      expect(f.messages.map((m) => m.message), [
        'zlib-one',
        'text [hi]',
        'brotli-one',
        'text [hi]',
        'zlib-json',
        'brotli-json',
      ]);
      expect(f.messages[1].imageUrls, ['https://emoji.invalid/hi.png']);
      expect(f.messages[3].imageUrls, ['https://emoji.invalid/hi.png']);
      expect(
        f.messages[3].spans!.where((s) => s.isImage).single.imageScale,
        1.45,
      );
    },
  );

  test(
    'malformed packet length cannot authenticate or retain auth timer',
    () async {
      final f = _Fixture();
      addTearDown(f.dispose);
      await f.start(_args(1));
      await f.transportReady();
      final truncated = _auth().sublist(0, 18);
      f.receive(truncated);
      expect(f.readyCalls, 0);
      expect(f.timers.at(_authTimeout), isEmpty);
      expect(f.timers.at(_retryDelay), hasLength(1));
    },
  );

  test('args diagnostics include presence markers without credentials', () {
    final args = _args(42);
    final diagnostic = args.toString();
    expect(diagnostic, isNot(contains(args.token)));
    expect(diagnostic, isNot(contains(args.cookie)));
    expect(diagnostic, isNot(contains(args.buvid)));
    expect(jsonDecode(diagnostic), containsPair('hasToken', true));
    expect(jsonDecode(diagnostic), containsPair('hasCookie', true));
    expect(jsonDecode(diagnostic), containsPair('hasBuvid', true));
  });
}
