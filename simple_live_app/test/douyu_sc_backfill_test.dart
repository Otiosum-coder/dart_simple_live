import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:simple_live_app/app/sites.dart';
import 'package:simple_live_app/modules/live_room/live_room_controller.dart';
import 'package:simple_live_core/simple_live_core.dart';

class _Player extends Fake implements Player {
  @override
  Future<void> stop() async {}
}

class _Danmaku extends Fake implements LiveDanmaku {
  @override
  Function(LiveMessage)? onMessage;
  @override
  Function(String)? onClose;
  @override
  Function()? onReady;
  @override
  Future<void> stop() async {}
}

class _QueueSite extends DouyuSite {
  final requests = <String>[];
  final responses = <Completer<List<LiveSuperChatMessage>>>[];
  @override
  Future<List<LiveSuperChatMessage>> getSuperChatMessage({
    required String roomId,
  }) {
    requests.add(roomId);
    final response = Completer<List<LiveSuperChatMessage>>();
    responses.add(response);
    return response.future;
  }
}

class _Room extends LiveRoomController {
  _Room(_QueueSite queue)
      : super(
          pSite: Site(id: 'douyu', name: '斗鱼', logo: '', liveSite: queue),
          pRoomId: '12306',
          embedded: true,
        ) {
    liveDanmaku = _Danmaku();
    setDetail();
  }
  final backend = _Player();
  @override
  Player get player => backend;
  @override
  Future<void> closePlayer() async {}
  @override
  Future<void> loadData() async => setDetail();
  void setDetail() {
    detail.value = LiveRoomDetail(
      roomId: roomId,
      title: '',
      cover: '',
      userName: '',
      userAvatar: '',
      online: 0,
      status: true,
      url: '',
    );
  }

  void receive(LiveSuperChatMessage card) => onWSMessage(LiveMessage(
        type: LiveMessageType.superChat,
        data: card,
        userName: card.userName,
        message: card.message,
        color: LiveMessageColor.white,
      ));
}

LiveSuperChatMessage _card(
  String id, {
  DateTime? endTime,
  String? text,
}) => LiveSuperChatMessage(
      id: id,
      userName: '观众',
      face: '',
      message: text ?? id,
      price: 0,
      startTime: DateTime(2026),
      endTime: endTime ?? DateTime(2026),
      backgroundColor: 'ffffff',
      backgroundBottomColor: '000000',
    );

void main() {
  testWidgets('斗鱼占位正文升级时保留原SC与浮层截止时间', (tester) async {
    final room = _Room(_QueueSite());
    final deadline = DateTime.now().add(const Duration(minutes: 2));
    final placeholder = _card(
      'voice-id',
      text: '（语音弹幕）',
      endTime: deadline,
    );
    room.receive(placeholder);
    expect(room.superChats.single.message, '（语音弹幕）');
    final originalOverlayExpiry = room.overlaySuperChats.single.expireAt;

    room.receive(_card(
      'voice-id',
      text: '识别出的真实正文',
      endTime: deadline.add(const Duration(minutes: 5)),
    ));

    expect(room.superChats, hasLength(1));
    final upgraded = room.superChats.single;
    expect(upgraded.message, '识别出的真实正文');
    expect(upgraded.startTime, placeholder.startTime);
    expect(upgraded.endTime, deadline);
    expect(room.overlaySuperChats, hasLength(1));
    expect(room.overlaySuperChats.single.message, same(upgraded));
    expect(room.overlaySuperChats.single.expireAt, originalOverlayExpiry);

    room.receive(_card('voice-id', text: '重复正文', endTime: deadline));
    expect(room.superChats, hasLength(1));
    expect(room.superChats.single.message, '识别出的真实正文');
    expect(room.overlaySuperChats, hasLength(1));
    expect(room.overlaySuperChats.single.expireAt, originalOverlayExpiry);
    await room.closeRoom();
  });

  testWidgets('连接及重连补取当前房间队列，与并发实时SC按ID合并', (tester) async {
    final queue = _QueueSite();
    final room = _Room(queue);
    room.onWSReady();
    expect(queue.requests, ['12306']);
    final live = _card('live');
    room.receive(live);
    queue.responses[0].complete([_card('live'), _card('initial')]);
    await tester.pump();
    expect(room.superChats.map((card) => card.id), ['live', 'initial']);
    expect(identical(room.superChats.first, live), isTrue);
    expect(room.overlaySuperChats, isEmpty);

    room.onWSClose('断线');
    room.onWSReady();
    expect(queue.requests, ['12306', '12306']);
    queue.responses[1].complete([_card('live'), _card('missed-while-offline')]);
    await tester.pump();
    expect(room.superChats.map((card) => card.id),
        ['live', 'initial', 'missed-while-offline']);
    await room.closeRoom();
  });

  testWidgets('淘汰的有效SC不会被重连队列再次收录或上浮层，换房后同ID可收',
      (tester) async {
    final queue = _QueueSite();
    final room = _Room(queue);
    final end = DateTime.now().add(const Duration(minutes: 5));
    for (var i = 0; i < 101; i++) {
      room.receive(_card('$i', endTime: end));
    }
    expect(room.superChats, hasLength(100));
    expect(room.superChats.first.id, '1');
    expect(room.superChats.last.id, '100');
    final retained = room.superChats.toList();
    room.clearOverlaySuperChats();

    room.receive(_card('0', endTime: end));
    expect(room.superChats, orderedEquals(retained));
    expect(room.overlaySuperChats, isEmpty);
    room.onWSReady();
    queue.responses[0].complete([_card('0', endTime: end)]);
    await tester.pump();
    expect(room.superChats, orderedEquals(retained));
    expect(room.overlaySuperChats, isEmpty);

    room.onWSClose('隔离测试断线');
    room.onWSReady();
    expect(queue.requests, ['12306', '12306']);
    queue.responses[1].complete([
      _card('0', endTime: end),
      _card('1', endTime: end),
    ]);
    await tester.pump();
    expect(room.superChats, orderedEquals(retained));
    expect(room.overlaySuperChats, isEmpty);

    await room.resetRoom(room.site, 'next-room');
    room.onWSReady();
    expect(queue.requests.last, 'next-room');
    final nextRoomMessage = _card('0', endTime: end);
    queue.responses[2].complete([nextRoomMessage]);
    await tester.pump();
    expect(room.superChats, [nextRoomMessage]);
    expect(room.overlaySuperChats.single.message, nextRoomMessage);
    await room.closeRoom();
  });

  testWidgets('补录未完成时重连，旧响应结束后仍补取重连后的队列', (tester) async {
    final queue = _QueueSite();
    final room = _Room(queue);
    room.onWSReady();
    room.onWSClose('断线');
    room.onWSReady();
    room.onWSReady();
    expect(queue.requests, ['12306']);

    queue.responses[0].complete([_card('before-disconnect')]);
    await tester.pump();
    expect(queue.requests, ['12306', '12306']);
    queue.responses[1].complete([_card('missed-during-reconnect')]);
    await tester.pump();
    expect(room.superChats.map((card) => card.id),
        ['before-disconnect', 'missed-during-reconnect']);
    await room.closeRoom();
  });

  testWidgets('换房后的新请求不受旧请求阻塞，旧房迟到队列不会串入', (tester) async {
    final queue = _QueueSite();
    final room = _Room(queue);
    room.onWSReady();
    expect(queue.requests, ['12306']);
    await room.resetRoom(room.site, '999');
    room.onWSReady();
    expect(queue.requests, ['12306', '999']);
    queue.responses[1].complete([_card('new-room')]);
    await tester.pump();
    queue.responses[0].complete([_card('old-room')]);
    await tester.pump();
    expect(room.superChats.map((card) => card.id), ['new-room']);
    await room.closeRoom();
  });

  testWidgets('接口失败保留实时记录，下一次连接恢复仍可补取', (tester) async {
    final queue = _QueueSite();
    final room = _Room(queue);
    room.receive(_card('live'));
    room.onWSReady();
    expect(queue.responses, hasLength(1));
    queue.responses[0].completeError(StateError('系统繁忙'));
    await tester.pump();
    expect(room.superChats.map((card) => card.id), ['live']);
    room.onWSReady();
    expect(queue.responses, hasLength(2));
    queue.responses[1].complete([_card('recovered')]);
    await tester.pump();
    expect(room.superChats.map((card) => card.id), ['live', 'recovered']);
    await room.closeRoom();
  });

  testWidgets('队列补取失败不弹系统消息，实时SC照常显示', (tester) async {
    final queue = _QueueSite();
    final room = _Room(queue);
    room.receive(_card('live'));
    room.onWSReady();
    queue.responses[0].completeError(CoreError('系统繁忙'));
    await tester.pump();
    expect(room.superChats.map((card) => card.id), ['live']);
    expect(room.messages.any((m) => m.message.contains('SC读取失败') || m.message.contains('SC 读取失败')), isFalse,
        reason: '队列补取失败属于可恢复降级，不应打扰用户');
    await room.closeRoom();
  });

  testWidgets('非业务错误的队列补取异常也不弹系统消息', (tester) async {
    final queue = _QueueSite();
    final room = _Room(queue);
    room.onWSReady();
    queue.responses[0].completeError(StateError('unexpected json'));
    await tester.pump();
    expect(room.messages.any((m) => m.message.contains('SC读取失败') || m.message.contains('SC 读取失败')), isFalse);
    await room.closeRoom();
  });
}
