import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:hive/hive.dart';
import 'package:logger/logger.dart';
import 'package:shelf/shelf.dart' as shelf;
import 'package:simple_live_app/app/log.dart';
import 'package:simple_live_app/models/db/follow_user.dart';
import 'package:simple_live_app/models/db/follow_user_tag.dart';
import 'package:simple_live_app/services/db_service.dart';
import 'package:simple_live_app/services/follow_service.dart';
import 'package:simple_live_app/services/sync_service.dart';
import 'package:udp/udp.dart';

class _Database extends DBService {
  Completer<void> write = Completer<void>();
  int writes = 0;

  @override
  Future<void> addFollow(FollowUser follow) async {
    writes++;
    await write.future;
  }
}

class _FollowBox extends Fake implements Box<FollowUser> {
  final entries = <String, FollowUser>{};

  @override
  FollowUser? get(dynamic key, {FollowUser? defaultValue}) =>
      entries[key] ?? defaultValue;
}

class _MigrationDatabase extends DBService {
  _MigrationDatabase() {
    followBox = users;
  }
  final users = _FollowBox();
  final tags = <FollowUserTag>[];
  final events = <String>[];
  final writing = Completer<void>();
  final tagging = Completer<void>();
  final deleting = Completer<void>();
  final tagStarted = Completer<void>();
  final deleteStarted = Completer<void>();

  @override
  Future<void> addFollow(FollowUser follow) async {
    events.add('add:${follow.id}');
    await writing.future;
    users.entries[follow.id] = follow;
  }

  @override
  List<FollowUserTag> getFollowTagList() => tags.toList();

  @override
  Future<void> updateFollowTag(FollowUserTag tag) async {
    events.add('tag:${tag.id}');
    if (!tagStarted.isCompleted) tagStarted.complete();
    await tagging.future;
    tags[tags.indexWhere((item) => item.id == tag.id)] = tag;
  }

  @override
  Future<void> deleteFollow(String id) async {
    events.add('delete:$id');
    if (!deleteStarted.isCompleted) deleteStarted.complete();
    await deleting.future;
    users.entries.remove(id);
  }
}

class _Server implements HttpServer {
  final stopped = Completer<void>();
  Completer<void>? closeGate;
  bool forceClosed = false;
  int closes = 0;
  bool compressed = false;

  @override
  int get port => 12345;

  @override
  set autoCompress(bool value) => compressed = value;

  @override
  Future<HttpServer> close({bool force = false}) async {
    closes++;
    forceClosed = force;
    if (!stopped.isCompleted) stopped.complete();
    await closeGate?.future;
    return this;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Udp extends Fake implements UDP {
  @override
  bool closed = false;

  @override
  void close() => closed = true;
}

class _Sync extends SyncService {
  _Sync({super.bindUdp, super.bindHttp});
  Completer<String>? deviceName;

  @override
  Future<String> getDeviceName() =>
      deviceName?.future ?? Future<String>.value('test');

  @override
  Future<String> getLocalIP() async => '127.0.0.1';
}

FollowUser _follow(String id) => FollowUser(
      id: id,
      roomId: id,
      siteId: 'douyu',
      userName: 'test',
      face: '',
      addTime: DateTime(2026),
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  tearDown(Get.reset);

  test('Follow shutdown joins active writes and rejects later work', () async {
    final database = Get.put<DBService>(_Database()) as _Database;
    final service = FollowService();
    final write = service.addFollow(_follow('one'));
    final first = service.shutdown();
    final second = service.shutdown();
    expect(identical(first, second), isTrue);
    var finished = false;
    first.then((_) => finished = true);
    await service.addFollow(_follow('two'));
    expect(database.writes, 1);
    expect(finished, isFalse);
    database.write.complete();
    await Future.wait([write, first, second]);
    expect(finished, isTrue);
    expect(service.followList.single.id, 'one');
    expect(identical(service.shutdown(), first), isTrue);
  });

  test('Follow shutdown waits for subscription cancellation and stops timers',
      () async {
    final cancellation = Completer<void>();
    final source = StreamController<void>(onCancel: () => cancellation.future);
    final service = FollowService();
    service.subscription = source.stream.listen((_) {});
    service.updateTimer = Timer.periodic(const Duration(minutes: 1), (_) {});
    final closing = service.shutdown();
    expect(service.updateTimer!.isActive, isFalse);
    var finished = false;
    closing.then((_) => finished = true);
    service.onInit();
    service.initTimer();
    service.initReminderTimer();
    expect(service.subscription, isNull);
    expect(finished, isFalse);
    cancellation.complete();
    await closing;
    await source.close();
    expect(finished, isTrue);
  });

  test('Follow shutdown preserves pending failure and still closes its stream',
      () async {
    final database = Get.put<DBService>(_Database()) as _Database;
    var flushes = 0;
    final service = FollowService(flushForShutdown: () async {
      flushes++;
    });
    final streamDone = service.updatedListStream.drain<void>();
    final write = service.addFollow(_follow('one'));
    final writeFailure = expectLater(write, throwsStateError);
    final closing = service.shutdown();
    final closeFailure = expectLater(closing, throwsStateError);
    database.write.completeError(StateError('storage write failed'));
    await Future.wait([writeFailure, closeFailure, streamDone]);
    expect(flushes, 0);
    database.write = Completer<void>()..complete();
    final retry = service.shutdown();
    expect(identical(retry, closing), isFalse);
    await retry;
    expect(database.writes, 2);
    expect(flushes, 1);
    expect(identical(service.shutdown(), retry), isTrue);
  });

  test('Follow stops polling while admitting a complete room-ID migration',
      () async {
    final database = Get.put<DBService>(_MigrationDatabase())
        as _MigrationDatabase;
    final old = _follow('douyu_old')..roomId = 'old';
    database.users.entries[old.id] = old;
    database.tags.add(
        FollowUserTag(id: 'tag', tag: 'group', userId: [old.id]));
    final flushing = Completer<void>();
    final flushStarted = Completer<void>();
    var flushes = 0;
    final service = FollowService(flushForShutdown: () async {
      flushes++;
      database.events.add('flush');
      flushStarted.complete();
      await flushing.future;
    });
    service.followList.add(old);
    service.updateTimer = Timer.periodic(const Duration(minutes: 1), (_) {});
    service.stopPollingForShutdown();
    expect(service.updateTimer!.isActive, isFalse);
    await service.loadData();
    service.onInit();
    expect(service.subscription, isNull);
    final migration = service.migrateFollowUserId(
        siteId: 'douyu', oldRoomId: 'old', newRoomId: 'new',
        userName: 'renamed', userAvatar: '');
    final closing = service.shutdown();
    var finished = false;
    closing.then((_) => finished = true);
    expect(flushes, 0);
    database.writing.complete();
    await database.tagStarted.future;
    expect(finished, isFalse);
    expect(flushes, 0);
    database.tagging.complete();
    await database.deleteStarted.future;
    expect(finished, isFalse);
    expect(database.tags.single.userId, ['douyu_new']);
    expect(flushes, 0);
    database.deleting.complete();
    await migration;
    await flushStarted.future;
    expect(database.users.entries.keys, ['douyu_new']);
    expect(finished, isFalse);
    flushing.complete();
    await closing;
    expect(database.events,
        ['add:douyu_new', 'tag:tag', 'delete:douyu_old', 'flush']);
    expect(finished, isTrue);
    expect(flushes, 1);
  });

  test('Follow retries a failed final flush without replaying completed writes',
      () async {
    final database = Get.put<DBService>(_Database()) as _Database;
    var flushes = 0;
    final service = FollowService(flushForShutdown: () async {
      flushes++;
      if (flushes == 1) throw StateError('box flush failed');
    });
    final write = service.addFollow(_follow('one'));
    final first = service.shutdown();
    final failed = expectLater(first, throwsStateError);
    database.write.complete();
    await write;
    await failed;
    expect(database.writes, 1);
    await service.shutdown();
    expect(database.writes, 1);
    expect(flushes, 2);
  });

  test('Sync shutdown closes a server whose binding finishes during shutdown',
      () async {
    final binding = Completer<HttpServer>();
    final server = _Server()..closeGate = Completer<void>();
    final service = _Sync(bindHttp: (_) => binding.future);
    final initialization = service.initServer();
    final closing = service.shutdown();
    expect(identical(closing, service.shutdown()), isTrue);
    var finished = false;
    closing.then((_) => finished = true);
    binding.complete(server);
    await server.stopped.future;
    expect(server.forceClosed, isTrue);
    expect(finished, isFalse);
    server.closeGate!.complete();
    await Future.wait([initialization, closing]);
    expect(service.server, isNull);
    expect(service.httpRunning.value, isFalse);
    expect(server.closes, 1);
  });

  test('Sync shutdown logs late server close failure and cached Future reuse',
      () async {
    final previousLogger = Log.logger;
    Log.logger = Logger(level: Level.off);
    Log.debugLogs.clear();
    try {
      final binding = Completer<HttpServer>();
      final server = _Server()..closeGate = Completer<void>();
      final service = _Sync(bindHttp: (_) => binding.future);
      final initialization = service.initServer();
      final closing = service.shutdown();
      final initializationFailure =
          expectLater(initialization, throwsStateError);
      final shutdownFailure = expectLater(closing, throwsStateError);
      binding.complete(server);
      await server.stopped.future;
      server.closeGate!.completeError(StateError('server close failed'));
      await Future.wait([initializationFailure, shutdownFailure]);
      expect(server.closes, 1);
      expect(service.httpRunning.value, isFalse);
      expect(identical(service.shutdown(), closing), isTrue);
      final logs = Log.debugLogs
          .map((entry) => entry.content)
          .join(String.fromCharCode(10));
      expect(logs, contains('[SyncShutdown] late HTTP server close failed'));
      expect(logs, contains('server close failed'));
      expect(logs, contains('[SyncShutdown] shutdown reused cached Future'));
      expect(logs, contains('service_shutdown_test.dart'));
    } finally {
      Log.logger = previousLogger;
      Log.debugLogs.clear();
    }
  });

  test('Sync shutdown closes late UDP binding and never restarts producers',
      () async {
    final binding = Completer<UDP>();
    final socket = _Udp();
    var udpBinds = 0;
    var httpBinds = 0;
    final service = _Sync(
      bindUdp: () {
        udpBinds++;
        return binding.future;
      },
      bindHttp: (_) async {
        httpBinds++;
        return _Server();
      },
    );
    final initialization = service.listenUDP();
    final closing = service.shutdown();
    binding.complete(socket);
    await Future.wait([initialization, closing]);
    expect(socket.closed, isTrue);
    service.onInit();
    await service.listenUDP();
    await service.initServer();
    await service.sendHello();
    await service.sendInfo();
    expect(service.udp, isNull);
    expect(udpBinds, 1);
    expect(httpBinds, 0);
  });

  test('Sync request failure keeps shutdown errors without logging secrets',
      () async {
    final previousLogger = Log.logger;
    Log.logger = Logger(level: Level.off);
    Log.debugLogs.clear();
    try {
      late shelf.Handler handler;
      final service = _Sync(bindHttp: (application) async {
        handler = application;
        return _Server();
      })
        ..deviceName = Completer<String>();
      await service.initServer();
      final request = Future<shelf.Response>.sync(() => handler(shelf.Request(
            'GET',
            Uri.parse('http://localhost/info?token=fixture-query-secret'),
            headers: {
              'cookie': 'fixture-cookie-secret',
              'authorization': 'Bearer fixture-token-secret',
            },
          )));
      const failure = FormatException('fixture-body-secret');
      final requestFailure = expectLater(request, throwsA(same(failure)));
      final closing = service.shutdown();
      final shutdownFailure = expectLater(closing, throwsA(same(failure)));
      service.deviceName!.completeError(failure, StackTrace.current);
      await Future.wait([requestFailure, shutdownFailure]);

      final logs = Log.debugLogs.map((entry) => entry.content).join('\n');
      expect(logs, contains('[SyncShutdown] task HTTP request #'));
      expect(logs, contains('pending task HTTP request #'));
      expect(logs, contains('FormatException'));
      expect(logs, contains('service_shutdown_test.dart'));
      for (final secret in [
        'fixture-query-secret',
        'fixture-cookie-secret',
        'fixture-token-secret',
        'fixture-body-secret',
      ]) {
        expect(logs, isNot(contains(secret)));
      }
    } finally {
      Log.logger = previousLogger;
      Log.debugLogs.clear();
    }
  });

  test('Sync shutdown waits for dispatched work and blocks late Hive access',
      () async {
    final server = _Server();
    late shelf.Handler handler;
    final service = _Sync(bindHttp: (application) async {
      handler = application;
      return server;
    })
      ..deviceName = Completer<String>();
    await service.initServer();
    // No DBService is registered: a late read would fail instead of returning 503.
    final request = Future<shelf.Response>.sync(() =>
        handler(shelf.Request('GET', Uri.parse('http://localhost/info'))));
    final closing = service.shutdown();
    var finished = false;
    closing.then((_) => finished = true);
    expect(finished, isFalse);
    final denied = await handler(
        shelf.Request('GET', Uri.parse('http://localhost/sync/export')));
    expect(denied.statusCode, 503);
    service.deviceName!.complete('test');
    expect((await request).statusCode, 503);
    await closing;
    expect(finished, isTrue);
    expect(server.forceClosed, isTrue);
    expect(server.closes, 1);
  });
}
