import 'dart:convert';

import 'package:simple_live_core/simple_live_core.dart';
import 'package:simple_live_core/src/common/web_socket_util.dart';
import 'package:test/test.dart';

// Drive the real sender callback and binary decoder. Never call start(): that
// would create the BS receiver and load emoticons using the network.
String _stt(DouyuDanmaku danmaku, Map<String, String> fields) => fields.entries
    .map((entry) => '${entry.key}@=${danmaku.scapeSlashAt(entry.value)}/')
    .join();

List<int> _packet(DouyuDanmaku danmaku, Map<String, String> fields) =>
    danmaku.serializeDouyu(_stt(danmaku, fields), type: 690);

List<int> _voice(
  DouyuDanmaku danmaku,
  List<String> ids, {
  int mtype = 2,
  int cents = 3000,
  String? roomId,
  String? itemRoomId,
}) => _packet(danmaku, {
  'type': 'voice_trlt',
  'mtype': mtype.toString(),
  if (roomId != null) 'rid': roomId,
  'list': json.encode([
    for (final id in ids)
      {
        'vrId': id,
        'un': 'SC viewer',
        'content': 'SC $id',
        'price': cents.toString(),
        'realPrice': cents.toString(),
        'stime': '60',
        if (itemRoomId != null) 'rid': itemRoomId,
      },
  ]),
});

List<int> _comm(
  DouyuDanmaku danmaku,
  String id, {
  String roomId = '12306',
  String btype = 'voiceDanmu',
  int cents = 3000,
}) => _packet(danmaku, {
  'type': 'comm_chatmsg',
  'btype': btype,
  'rid': roomId,
  'vrid': id,
  'chatmsg': _stt(danmaku, {'nn': 'SC viewer', 'txt': 'SC $id'}),
  'cprice': cents.toString(),
  'crealPrice': cents.toString(),
  'cet': '60',
});

List<int> _group(DouyuDanmaku danmaku, {String roomId = '12306'}) =>
    _packet(danmaku, {'type': 'setmsggroup', 'rid': roomId, 'gid': '1'});

List<String> _ids(List<LiveMessage> messages) => messages
    .where((message) => message.type == LiveMessageType.superChat)
    .map((message) => (message.data as LiveSuperChatMessage).id)
    .toList();

class _FakeSocket extends WebScoketUtils {
  _FakeSocket({
    required super.url,
    required super.heartBeatTime,
    required super.headers,
    required super.onMessage,
    required super.onReady,
    required super.onHeartBeat,
    required super.onReconnect,
    required super.onClose,
  });

  final sent = <dynamic>[];
  int closes = 0;

  @override
  void connect({bool retry = false}) {
    status = SocketStatus.connected;
  }

  @override
  void close() {
    closes++;
    status = SocketStatus.closed;
  }

  @override
  void sendMessage(dynamic message) => sent.add(message);

  void serverDisconnect({required bool reconnect}) {
    status = SocketStatus.closed;
    if (reconnect) {
      onReconnect?.call();
    } else {
      onClose?.call('fixture transport closed');
    }
  }
}

class _SenderHarness {
  final sockets = <_FakeSocket>[];

  WebScoketUtils create({
    required String url,
    required int heartBeatTime,
    required Map<String, dynamic> headers,
    required void Function(dynamic) onMessage,
    required void Function() onReady,
    required void Function() onHeartBeat,
    required void Function() onReconnect,
    required void Function(String) onClose,
  }) {
    final socket = _FakeSocket(
      url: url,
      heartBeatTime: heartBeatTime,
      headers: headers,
      onMessage: onMessage,
      onReady: onReady,
      onHeartBeat: onHeartBeat,
      onReconnect: onReconnect,
      onClose: onClose,
    );
    sockets.add(socket);
    return socket;
  }
}

Future<void> _tick() => Future<void>.delayed(Duration.zero);

class _Fixture {
  _Fixture() {
    danmaku =
        DouyuDanmaku(
            senderSocketFactory: harness.create,
            senderPreheatDelay: Duration.zero,
            voiceNow: () => now,
          )
          ..danmakuArgs = DouyuDanmakuArgs(
            roomId: '12306',
            uid: '12345',
            devid: 'fixture-device',
            jwt: 'fixture-jwt',
            ltkid: 'fixture-ltkid',
            stk: 'fixture-stk',
          )
          ..onMessage = messages.add;
  }

  final harness = _SenderHarness();
  final messages = <LiveMessage>[];
  DateTime now = DateTime.utc(2026, 11, 28, 12);
  late final DouyuDanmaku danmaku;

  void login(_FakeSocket socket) {
    socket.onReady!();
    socket.onMessage!(
      _packet(danmaku, {'type': 'loginres', 'userid': '12345'}),
    );
  }

  Future<_FakeSocket> open({bool confirmRoom = true}) async {
    final previousCount = harness.sockets.length;
    await danmaku.setSenderActive(false);
    await danmaku.setSenderActive(true);
    await _tick();
    expect(harness.sockets, hasLength(previousCount + 1));
    final socket = harness.sockets.last;
    login(socket);
    await _tick();
    if (confirmRoom) socket.onMessage!(_group(danmaku));
    return socket;
  }

  // Unlike open(), this deliberately keeps the same sender generation and lets
  // the existing send path replace the disconnected socket and log in again.
  Future<_FakeSocket> reloginThroughSend() async {
    final sending = danmaku.sendDanmaku('fixture relogin');
    await _tick();
    final socket = harness.sockets.last;
    login(socket);
    await _tick();
    socket.onMessage!(_packet(danmaku, {'type': 'chatres', 'res': '0'}));
    expect(await sending, isNull);
    return socket;
  }

  int loginRequests(_FakeSocket socket) => socket.sent
      .whereType<List<int>>()
      .map(danmaku.deserializeDouyu)
      .where((body) => body?.startsWith('type@=loginreq/') ?? false)
      .length;
}

void main() {
  late _Fixture fixture;

  setUp(() => fixture = _Fixture());
  tearDown(() => fixture.danmaku.stop());

  group('GS SC forwarding', () {
    test('confirmed snapshot records both free and paid cards', () async {
      final socket = await fixture.open();
      final d = fixture.danmaku;
      socket.onMessage!([
        ..._voice(d, ['free-snapshot'], mtype: 1, cents: 0),
        ..._voice(d, ['paid-snapshot'], mtype: 1, cents: 5000),
      ]);
      expect(_ids(fixture.messages), ['free-snapshot', 'paid-snapshot']);
      expect(
        fixture.messages.map(
          (message) => (message.data as LiveSuperChatMessage).price,
        ),
        [0, 50],
      );
    });

    for (final cents in [0, 3000]) {
      test('confirmed increment records price $cents', () async {
        final socket = await fixture.open();
        socket.onMessage!(_voice(fixture.danmaku, ['increment'], cents: cents));
        expect(_ids(fixture.messages), ['increment']);
        expect(
          (fixture.messages.single.data as LiveSuperChatMessage).price,
          cents ~/ 100,
        );
      });
    }

    test(
      'explicit current-room comm is accepted without group confirmation',
      () async {
        final socket = await fixture.open(confirmRoom: false);
        socket.onMessage!(_comm(fixture.danmaku, 'scoped-comm'));
        expect(_ids(fixture.messages), ['scoped-comm']);
      },
    );

    test('remove event does not record or reserve the ID', () async {
      final socket = await fixture.open();
      socket.onMessage!(_voice(fixture.danmaku, ['removed'], mtype: 3));
      expect(fixture.messages, isEmpty);
      socket.onMessage!(_voice(fixture.danmaku, ['removed']));
      expect(_ids(fixture.messages), ['removed']);
    });

    test(
      'GS ordinary chat is not forwarded while BS chat still works',
      () async {
        final socket = await fixture.open();
        final d = fixture.danmaku;
        final chat = _packet(d, {
          'type': 'chatmsg',
          'dms': '1',
          'uid': '54321',
          'nn': 'viewer',
          'txt': 'ordinary chat',
        });
        socket.onMessage!(chat);
        expect(fixture.messages, isEmpty);
        d.decodeMessage(chat);
        expect(fixture.messages, hasLength(1));
        expect(fixture.messages.single.type, LiveMessageType.chat);
        expect(fixture.messages.single.message, 'ordinary chat');
      },
    );

    test(
      'SC in a receipt batch preserves send result and login frame count',
      () async {
        final socket = await fixture.open();
        final d = fixture.danmaku;
        expect(fixture.loginRequests(socket), 1);
        final sending = d.sendDanmaku('hello');
        await _tick();
        final sentBeforeReceipt = socket.sent.length;
        socket.onMessage!([
          ..._packet(d, {'type': 'keeplive', 'nonce': 'fixture-nonce'}),
          ..._voice(d, ['with-receipt']),
          ..._packet(d, {'type': 'chatres', 'res': '0'}),
        ]);
        expect(await sending, isNull);
        expect(_ids(fixture.messages), ['with-receipt']);
        expect(socket.sent.length, sentBeforeReceipt);
        expect(fixture.loginRequests(socket), 1);
      },
    );
  });

  group('GS room confirmation', () {
    for (final mtype in [1, 2]) {
      test('unconfirmed mtype $mtype is not buffered or deduped', () async {
        final socket = await fixture.open(confirmRoom: false);
        final d = fixture.danmaku;
        socket.onMessage!(_voice(d, ['unconfirmed'], mtype: mtype));
        expect(fixture.messages, isEmpty);
        socket.onMessage!(_group(d));
        expect(fixture.messages, isEmpty, reason: 'no pre-confirmation replay');
        socket.onMessage!(_voice(d, ['unconfirmed'], mtype: mtype));
        expect(_ids(fixture.messages), ['unconfirmed']);
      });
    }

    test('foreign group cannot authorize rid-less voice', () async {
      final socket = await fixture.open(confirmRoom: false);
      final d = fixture.danmaku;
      socket.onMessage!(_group(d, roomId: '999'));
      socket.onMessage!([
        ..._voice(d, ['wrong-group-snapshot'], mtype: 1),
        ..._voice(d, ['wrong-group-increment']),
      ]);
      expect(fixture.messages, isEmpty);
      d.decodeMessage(_comm(d, 'wrong-group-snapshot'));
      d.decodeMessage(_comm(d, 'wrong-group-increment'));
      expect(_ids(fixture.messages), [
        'wrong-group-snapshot',
        'wrong-group-increment',
      ]);
    });

    test('missing group rid cannot authorize a snapshot', () async {
      final socket = await fixture.open(confirmRoom: false);
      final d = fixture.danmaku;
      socket.onMessage!(_packet(d, {'type': 'setmsggroup', 'gid': '1'}));
      socket.onMessage!(_voice(d, ['missing-group-rid'], mtype: 1));
      expect(fixture.messages, isEmpty);
      socket.onMessage!(_group(d));
      socket.onMessage!(_voice(d, ['missing-group-rid'], mtype: 1));
      expect(_ids(fixture.messages), ['missing-group-rid']);
    });

    test('confirmed voice still rejects foreign outer and item rid', () async {
      final socket = await fixture.open();
      final d = fixture.danmaku;
      socket.onMessage!([
        ..._voice(d, ['outer'], mtype: 1, roomId: '999'),
        ..._voice(d, ['item'], mtype: 1, itemRoomId: '999'),
        ..._voice(d, ['outer-increment'], roomId: '999'),
        ..._voice(d, ['item-increment'], itemRoomId: '999'),
      ]);
      expect(fixture.messages, isEmpty);
      for (final id in ['outer', 'item', 'outer-increment', 'item-increment']) {
        socket.onMessage!(_voice(d, [id]));
      }
      expect(_ids(fixture.messages), [
        'outer',
        'item',
        'outer-increment',
        'item-increment',
      ]);
    });

    test('foreign and non-voice comm do not reserve IDs', () async {
      final socket = await fixture.open();
      final d = fixture.danmaku;
      socket.onMessage!([
        ..._comm(d, 'wrong-room', roomId: '999'),
        ..._comm(d, 'not-voice', btype: 'other'),
      ]);
      expect(fixture.messages, isEmpty);
      socket.onMessage!([..._comm(d, 'wrong-room'), ..._comm(d, 'not-voice')]);
      expect(_ids(fixture.messages), ['wrong-room', 'not-voice']);
    });

    test(
      'BS group cannot authorize GS and GS group cannot authorize BS snapshot',
      () async {
        final socket = await fixture.open(confirmRoom: false);
        final d = fixture.danmaku;
        d.decodeMessage(_group(d));
        socket.onMessage!(_voice(d, ['not-authorized-by-bs'], mtype: 1));
        expect(fixture.messages, isEmpty);
        socket.onMessage!(_group(d));
        d.decodeMessage(_voice(d, ['bs-snapshot'], mtype: 1));
        expect(fixture.messages, isEmpty);
        socket.onMessage!(_voice(d, ['gs-snapshot'], mtype: 1));
        expect(_ids(fixture.messages), ['gs-snapshot']);
      },
    );

    test(
      'foreign group does not discard explicitly scoped current-room comm',
      () async {
        final socket = await fixture.open();
        final d = fixture.danmaku;
        socket.onMessage!(_group(d, roomId: '999'));
        socket.onMessage!(_comm(d, 'explicit-current-room'));
        expect(_ids(fixture.messages), ['explicit-current-room']);
        socket.onMessage!(_group(d));
        socket.onMessage!(_voice(d, ['still-untrusted-snapshot'], mtype: 1));
        expect(_ids(fixture.messages), ['explicit-current-room']);
      },
    );

    test('foreign group revokes previously confirmed room', () async {
      final socket = await fixture.open();
      final d = fixture.danmaku;
      socket.onMessage!(_group(d, roomId: '999'));
      socket.onMessage!([
        ..._voice(d, ['revoked-snapshot'], mtype: 1),
        ..._voice(d, ['revoked-increment']),
      ]);
      expect(fixture.messages, isEmpty);
    });

    test('group must match the immutable room from this loginreq', () async {
      final socket = await fixture.open();
      final d = fixture.danmaku;
      d.danmakuArgs = DouyuDanmakuArgs(
        roomId: '999',
        uid: '12345',
        devid: 'fixture-device',
        jwt: 'fixture-jwt',
        ltkid: 'fixture-ltkid',
        stk: 'fixture-stk',
      );
      socket.onMessage!(_group(d, roomId: '999'));
      socket.onMessage!(_voice(d, ['args-only-change'], mtype: 1));
      expect(fixture.messages, isEmpty);
      fixture.login(socket); // A new loginreq now actually targets room 999.
      socket.onMessage!(_group(d, roomId: '999'));
      socket.onMessage!(_voice(d, ['new-login-room'], mtype: 1));
      expect(_ids(fixture.messages), ['new-login-room']);
    });
  });

  group('GS and BS shared SC deduplication', () {
    for (final gsFirst in [true, false]) {
      for (final cents in [0, 3000]) {
        for (final gsMtype in [1, 2]) {
          test(
            'first=${gsFirst ? 'GS' : 'BS'}, cents=$cents, GS mtype=$gsMtype',
            () async {
              final socket = await fixture.open();
              final d = fixture.danmaku;
              final firstReceivedAt = fixture.now;
              void gs() => socket.onMessage!(
                _voice(d, ['shared'], mtype: gsMtype, cents: cents),
              );
              void bs() => d.decodeMessage(_comm(d, 'shared', cents: cents));
              if (gsFirst) {
                gs();
              } else {
                bs();
              }
              fixture.now = fixture.now.add(const Duration(seconds: 5));
              if (gsFirst) {
                bs();
              } else {
                gs();
              }
              expect(_ids(fixture.messages), ['shared']);
              final card = fixture.messages.single.data as LiveSuperChatMessage;
              expect(card.price, cents ~/ 100);
              expect(card.startTime, firstReceivedAt);
              expect(
                card.endTime,
                firstReceivedAt.add(const Duration(seconds: 60)),
              );
            },
          );
        }
      }
    }
  });

  group('GS SC lifecycle isolation', () {
    test(
      'old lease cannot confirm or forward into a replacement socket',
      () async {
        final old = await fixture.open();
        final current = await fixture.open(confirmRoom: false);
        final d = fixture.danmaku;
        expect(identical(old, current), isFalse);
        old.onMessage!([
          ..._group(d),
          ..._voice(d, ['stale-lease'], mtype: 1),
          ..._comm(d, 'stale-comm'),
        ]);
        current.onMessage!(_voice(d, ['new-unconfirmed'], mtype: 1));
        expect(fixture.messages, isEmpty);
        current.onMessage!(_group(d));
        current.onMessage!(_voice(d, ['new-confirmed'], mtype: 1));
        expect(_ids(fixture.messages), ['new-confirmed']);
      },
    );

    for (final reconnect in [false, true]) {
      test(
        '${reconnect ? 'reconnect' : 'close'} clears confirmation before a replacement logs in',
        () async {
          final old = await fixture.open();
          final d = fixture.danmaku;
          old.serverDisconnect(reconnect: reconnect);
          old.onMessage!([
            ..._voice(d, ['after-disconnect-snapshot'], mtype: 1),
            ..._voice(d, ['after-disconnect-increment']),
          ]);
          expect(fixture.messages, isEmpty);
          final current = await fixture.reloginThroughSend();
          expect(identical(old, current), isFalse);
          old.onMessage!(_group(d));
          current.onMessage!(_voice(d, ['new-socket-unconfirmed'], mtype: 1));
          expect(fixture.messages, isEmpty);
          current.onMessage!(_group(d));
          current.onMessage!(_voice(d, ['new-socket-confirmed'], mtype: 1));
          expect(_ids(fixture.messages), ['new-socket-confirmed']);
        },
      );
    }

    test(
      'a fresh loginreq on the same socket discards previous confirmation',
      () async {
        final socket = await fixture.open();
        final d = fixture.danmaku;
        socket.onReady!();
        expect(fixture.loginRequests(socket), 2);
        socket.onMessage!(_voice(d, ['during-relogin'], mtype: 1));
        socket.onMessage!(_packet(d, {'type': 'loginres', 'userid': '12345'}));
        socket.onMessage!(_voice(d, ['after-relogin'], mtype: 1));
        expect(fixture.messages, isEmpty);
        socket.onMessage!(_group(d));
        socket.onMessage!(_voice(d, ['reconfirmed'], mtype: 1));
        expect(_ids(fixture.messages), ['reconfirmed']);
      },
    );

    test(
      'cookie refresh invalidates old socket SC and room confirmation',
      () async {
        final old = await fixture.open();
        final d = fixture.danmaku;
        d.updateCookie(
          'acf_uid=12345;acf_did=fixture-device;'
          'acf_dmjwt_token=fixture-jwt;acf_ltkid=fixture-ltkid;'
          'acf_stk=fixture-stk;',
        );
        old.onMessage!([
          ..._group(d),
          ..._voice(d, ['old-cookie-snapshot'], mtype: 1),
          ..._comm(d, 'old-cookie-comm'),
        ]);
        expect(fixture.messages, isEmpty);
        final current = await fixture.open(confirmRoom: false);
        current.onMessage!(_voice(d, ['cookie-unconfirmed'], mtype: 1));
        expect(fixture.messages, isEmpty);
        current.onMessage!(_group(d));
        current.onMessage!(_voice(d, ['cookie-confirmed'], mtype: 1));
        expect(_ids(fixture.messages), ['cookie-confirmed']);
      },
    );

    for (final stop in [false, true]) {
      for (final oneList in [false, true]) {
        test(
          '${stop ? 'stop' : 'release'} inside first callback stops same ${oneList ? 'voice list' : 'packet batch'} without reserving IDs',
          () async {
            final socket = await fixture.open();
            final d = fixture.danmaku;
            Future<void>? invalidation;
            d.onMessage = (message) {
              fixture.messages.add(message);
              invalidation ??= stop
                  ? d.stop().then<void>((_) {})
                  : d.setSenderActive(false);
            };
            socket.onMessage!(
              oneList
                  ? _voice(d, ['first', 'second'], mtype: 1)
                  : [
                      ..._voice(d, ['first'], mtype: 1),
                      ..._voice(d, ['second'], mtype: 1),
                    ],
            );
            await invalidation;
            expect(_ids(fixture.messages), ['first']);
            d.onMessage = fixture.messages.add;
            d.decodeMessage(_comm(d, 'second'));
            expect(
              _ids(fixture.messages),
              ['first', 'second'],
              reason: 'the undispatched item must not reserve its dedup ID',
            );
          },
        );
      }
    }
  });
}
