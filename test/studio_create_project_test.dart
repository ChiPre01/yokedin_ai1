import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yoked_in/studio/model/studio_project.dart';
import 'package:yoked_in/studio/screens/studio_editor_screen.dart';

/// Regression test for the Android `_dependents.isEmpty` assertion.
///
/// The bug happened when the naming dialog popped and the canvas sheet was
/// pushed in the same frame, while the keyboard was still closing. This test
/// drives the real flow: open the dialog, type a name, press Done, then choose a
/// canvas. It fails if a route is torn down while an element still depends on
/// it, and it also checks the name survives the hand-off.
void main() {
  testWidgets('new project keeps its name and opens the canvas sheet',
      (tester) async {
    StudioProject? created;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: TextButton(
                onPressed: () async {
                  created = await studioCreateProject(context);
                },
                child: const Text('New project'),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('New project'));
    await tester.pumpAndSettle();

    expect(find.text('New Studio project'), findsOneWidget);

    await tester.enterText(find.byType(TextField), 'Rooftop edit');
    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();

    // The canvas chooser must be reachable without a lifecycle assertion.
    expect(tester.takeException(), isNull);
    expect(find.text('Canvas'), findsOneWidget);

    await tester.tap(find.textContaining('Vertical'));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(created, isNotNull);
    expect(created!.name, 'Rooftop edit');
    expect(created!.width, 1080);
    expect(created!.height, 1920);
  });

  testWidgets('cancelling the canvas sheet creates nothing', (tester) async {
    StudioProject? created;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: TextButton(
                onPressed: () async {
                  created = await studioCreateProject(context);
                },
                child: const Text('New project'),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('New project'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();

    // Dismiss the sheet by tapping outside it.
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(created, isNull);
  });
}
