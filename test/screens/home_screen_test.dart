import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdfhelper/ai/litert_ai_model.dart';
import 'package:pdfhelper/config/features.dart';
import 'package:pdfhelper/providers/theme_provider.dart';
import 'package:pdfhelper/screens/ai_screen.dart';
import 'package:pdfhelper/screens/home_screen.dart';
import 'package:pdfhelper/screens/library_screen.dart';
import 'package:pdfhelper/screens/settings_screen.dart';
import 'package:pdfhelper/screens/tools_screen.dart';
import 'package:pdfhelper/services/library_service.dart';
import 'package:pdfhelper/services/recent_files_service.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/fake_path_provider.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory root;

  setUp(() {
    root = Directory.systemTemp.createTempSync('home_screen_test');
    FakePathProvider.install(root);
    SharedPreferences.setMockInitialValues({});
    RecentFilesService.resetCacheForTesting();
    LibraryService.resetForTesting();
  });

  tearDown(() {
    FakePathProvider.restore();
    if (root.existsSync()) root.deleteSync(recursive: true);
  });

  Widget app({int initialTab = HomeTabs.files}) {
    return ChangeNotifierProvider<ThemeProvider>(
      create: (_) => ThemeProvider(),
      child: MaterialApp(home: HomeScreen(initialTab: initialTab)),
    );
  }

  /// Alternates real time with frames so the library's file I/O can land.
  Future<void> flush(WidgetTester tester, {int rounds = 10}) async {
    for (var i = 0; i < rounds; i++) {
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 25));
      });
      await tester.pump(const Duration(milliseconds: 30));
    }
  }

  testWidgets('shows the four destinations', (tester) async {
    await tester.pumpWidget(app());
    await tester.pump();

    // One tab per place in the app. Settings is one of them now — it used to
    // be an icon buried in the Files app bar.
    expect(find.text('Files'), findsWidgets);
    expect(find.text('PDF Tools'), findsOneWidget);
    expect(find.text('Scan'), findsOneWidget);
    expect(find.text('Settings'), findsOneWidget);
  });

  testWidgets('starts on Files', (tester) async {
    await tester.pumpWidget(app());
    await flush(tester, rounds: 20);

    expect(find.byType(LibraryScreen), findsOneWidget);
    // skipOffstage: false — an inactive IndexedStack child is offstage, not
    // absent, so only an offstage-inclusive finder can tell "never built"
    // from "built and parked".
    expect(find.byType(ToolsScreen, skipOffstage: false), findsNothing);
  });

  testWidgets('tapping Tools opens the tool catalogue', (tester) async {
    await tester.pumpWidget(app());
    await flush(tester, rounds: 20);

    await tester.tap(find.text('PDF Tools'));
    await tester.pump();

    expect(find.byType(ToolsScreen), findsOneWidget);
    expect(find.text('Merge PDFs'), findsOneWidget);
    expect(find.text('Split PDF'), findsOneWidget);
  });

  testWidgets('Settings is reachable in one tap', (tester) async {
    await tester.pumpWidget(app());
    await flush(tester, rounds: 20);

    await tester.tap(find.text('Settings'));
    await tester.pump();

    expect(find.byType(SettingsScreen), findsOneWidget);
    expect(find.text('Appearance'), findsOneWidget);
  });

  testWidgets('a visited tab is kept alive rather than rebuilt', (
    tester,
  ) async {
    await tester.pumpWidget(app());
    await flush(tester, rounds: 20);

    await tester.tap(find.text('PDF Tools'));
    await tester.pump();
    await tester.tap(find.text('Files'));
    await flush(tester);

    // Still in the tree, just not on top: LazyIndexedStack keeps what it has
    // built so a round trip does not throw away in-progress work.
    expect(find.byType(ToolsScreen, skipOffstage: false), findsOneWidget);
    expect(find.byType(LibraryScreen), findsOneWidget);
  });

  testWidgets('back from another tab returns to Files instead of exiting', (
    tester,
  ) async {
    await tester.pumpWidget(app());
    await flush(tester, rounds: 20);

    await tester.tap(find.text('Settings'));
    await tester.pump();
    expect(find.text('Appearance'), findsOneWidget);

    await tester.binding.handlePopRoute();
    await flush(tester);

    // Files is on top again, and the app is still running.
    expect(find.text('All files'), findsOneWidget);
  });

  testWidgets('can be launched straight onto a tab', (tester) async {
    await tester.pumpWidget(app(initialTab: HomeTabs.tools));
    await tester.pump();

    expect(find.byType(ToolsScreen), findsOneWidget);
    expect(find.byType(LibraryScreen, skipOffstage: false), findsNothing);
  });

  testWidgets('one AI button floats over every tab and opens the assistant', (
    tester,
  ) async {
    // A phone's width, where Scan's Pages button reaches the corner the
    // Scaffold floats the button in.
    tester.view.physicalSize = const Size(1080, 1920);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);

    // A phone whose camera cannot be reached, as in the Scan tab's own
    // tests: the tab shows its controls without a preview.
    const camera = MethodChannel('plugins.flutter.io/camera');
    const permissions = MethodChannel(
      'flutter.baseflow.com/permissions/methods',
    );
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(permissions, (_) async => 1);
    messenger.setMockMethodCallHandler(camera, (call) async {
      if (call.method == 'availableCameras') return <Object>[];
      return null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(camera, null);
      messenger.setMockMethodCallHandler(permissions, null);
    });

    // The chat starts on the built-in model: tests have no native runtime.
    LiteRtGemmaRuntime.availableOverride = false;
    addTearDown(() => LiteRtGemmaRuntime.availableOverride = null);

    await tester.pumpWidget(app());
    await flush(tester, rounds: 20);

    final button = find.byTooltip('AI Assistant');
    for (final tab in ['PDF Tools', 'Scan', 'Settings', 'Files']) {
      await tester.tap(find.text(tab));
      await flush(tester);
      expect(find.byType(FloatingActionButton), findsOneWidget, reason: tab);
      expect(button, findsOneWidget, reason: tab);
      // Labelled with the word, not an icon.
      expect(
        find.descendant(
          of: find.byType(FloatingActionButton),
          matching: find.text('AI'),
        ),
        findsOneWidget,
        reason: tab,
      );

      if (tab == 'Scan') {
        // Above the camera's controls rather than over the Pages button.
        final pages = find
            .ancestor(
              of: find.text('Pages'),
              matching: find.byType(GestureDetector),
            )
            .first;
        expect(
          tester.getRect(button).bottom,
          lessThanOrEqualTo(tester.getRect(pages).top),
        );
      }
    }

    // Scan's copy of the button is parked in the tab stack now. The chat
    // still opens: two heroes with one tag would fail Flutter's check here.
    await tester.tap(button);
    await flush(tester, rounds: 20);
    expect(find.byType(AiScreen), findsOneWidget);
    expect(find.text('DocHelper AI'), findsOneWidget);
  }, skip: !Features.ai);
}
