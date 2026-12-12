import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:simple_live_app/modules/live_room/player/delay/playback_delay_controller.dart';
import 'package:simple_live_app/modules/multi_live/widgets/multi_live_delay_settings.dart';
import 'package:simple_live_app/modules/multi_live/widgets/multi_live_room_tile.dart';
import 'package:simple_live_app/modules/multi_live/widgets/multi_live_view_model.dart';

import 'page_interaction_test.dart' show FakeModel;

void main() {
  for (final size in [const Size(1200, 800), const Size(360, 300)]) {
    testWidgets('real delay controls fit and scroll in $size', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final model = FakeModel(1);
      final source = ValueNotifier(const PlaybackDelayState(
        ready: true,
        target: Duration(seconds: 5),
        applied: Duration(seconds: 5),
      ));
      addTearDown(model.dispose);
      addTearDown(source.dispose);
      final changes = <Duration>[];
      await tester.pumpWidget(MaterialApp(
        theme: ThemeData(useMaterial3: true),
        home: Scaffold(
          body: MultiLiveRoomTile(
            model: model,
            data: MultiLiveTileData(
              id: 'room0',
              title: '测试房间',
              volume: 100,
              muted: false,
              danmakuVisible: true,
              bodyBuilder: (_) => const SizedBox(),
              delaySettingsBuilder: (_) => MultiLiveDelaySettings(
                roomName: '测试主播',
                listenable: source,
                readState: () => source.value,
                onChanged: (target) async => changes.add(target),
              ),
            ),
            body: const SizedBox(),
          ),
        ),
      ));
      await tester.tap(find.byKey(const ValueKey('room-menu:room0')));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('延迟调整'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('延迟调整'));
      await tester.pumpAndSettle();
      final shell =
          find.byKey(const ValueKey('multi-live-delay-settings-shell'));
      expect(tester.getSize(shell).height,
          lessThanOrEqualTo(size.height < 600 ? size.height * .8 : 480));
      expect(find.byKey(const ValueKey('multi-live-delay-slider')),
          findsOneWidget);
      final scrollable =
          find.descendant(of: shell, matching: find.byType(Scrollable));
      final position = tester.state<ScrollableState>(scrollable).position;
      if (size.height < 600) {
        expect(position.maxScrollExtent, greaterThan(0));
      } else {
        expect(position.maxScrollExtent, 0);
        final content = find.descendant(
            of: shell, matching: find.byType(MultiLiveDelaySettings));
        expect(tester.getSize(shell).height,
            closeTo(tester.getSize(content).height + 56, 1));
      }
      final restore = find.byKey(const ValueKey('multi-live-delay-restore'));
      await tester.ensureVisible(restore);
      await tester.pumpAndSettle();
      await tester.tap(restore);
      await tester.pump();
      expect(changes, [Duration.zero]);
      expect(tester.takeException(), isNull);
    });
  }
}
