import 'package:flutter_test/flutter_test.dart';
import 'package:fonoteca/library/views.dart';
import 'package:fonoteca/ui/sort_sheet.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets('builds an order out of several steps', (tester) async {
    var now = <SortLevel<TrackSort>>[(TrackSort.title, false)];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showSortSheet(context, TrackSort.values, now, (l) => now = l),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Then by Date added'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Then by Artist'));
    await tester.pumpAndSettle();
    expect(now, [(TrackSort.title, false), (TrackSort.added, true), (TrackSort.artist, false)]);

    // Drag the last step to the front.
    final handles = find.byIcon(Icons.drag_handle_rounded);
    final drag = await tester.startGesture(tester.getCenter(handles.at(2)));
    await tester.pump(const Duration(milliseconds: 100));
    for (var i = 0; i < 10; i++) {
      await drag.moveBy(const Offset(0, -18));
      await tester.pump(const Duration(milliseconds: 30));
    }
    await drag.up();
    await tester.pumpAndSettle();
    expect(now, [(TrackSort.artist, false), (TrackSort.title, false), (TrackSort.added, true)]);

    // One down, past the next.
    final second = await tester.startGesture(tester.getCenter(handles.first));
    await tester.pump(const Duration(milliseconds: 100));
    for (var i = 0; i < 5; i++) {
      await second.moveBy(const Offset(0, 18));
      await tester.pump(const Duration(milliseconds: 30));
    }
    await second.up();
    await tester.pumpAndSettle();
    expect(now, [(TrackSort.title, false), (TrackSort.artist, false), (TrackSort.added, true)]);

    await tester.tap(find.text('Newest first'));
    await tester.pumpAndSettle();
    expect(find.text('Oldest first'), findsOneWidget);
    await tester.tap(find.byTooltip('Remove Title'));
    await tester.pumpAndSettle();
    expect(now, [(TrackSort.artist, false), (TrackSort.added, false)]);

    await tester.tap(find.text('Album'));
    await tester.pumpAndSettle();
    expect(now, [(TrackSort.album, false)]);
    expect(find.text('Sort by'), findsNothing);
  });
}
