import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'ai/litert_ai_model.dart';
import 'screens/desktop_home.dart';
import 'screens/home_screen.dart';
import 'screens/splash_screen.dart';
import 'providers/theme_provider.dart';
import 'services/analytics_service.dart';
import 'services/desktop_files.dart';
import 'services/document_router.dart';
import 'services/engine_backups.dart';
import 'services/firebase_service.dart';
import 'services/intent_service.dart';
import 'services/notification_service.dart';
import 'services/pdf_core_service.dart';
import 'services/scan_route_observer.dart';
import 'widgets/document_intent_listener.dart';

void main(List<String> arguments) async {
  WidgetsFlutterBinding.ensureInitialized();
  final desktop = DesktopFiles.supported ? DesktopFiles() : null;
  DesktopFiles.active = desktop;

  // Resolve external documents while startup services initialize. Choose the
  // initial routes before the first Flutter frame so viewing skips the splash.
  final openedPdf = IntentService.getOpenedDocumentPath();

  // Crash reporting first: anything that fails during the rest of startup
  // should be reported rather than lost. Safe if the config file is missing.
  if (desktop == null) await FirebaseService.initialize();

  // Resolve the native PDF core once. Never throws — screens check
  // PdfCoreService.isAvailable and explain themselves if it is missing.
  await PdfCoreService.probe();

  // Initialize notifications
  if (desktop == null) await NotificationService().initialize();

  runApp(
    DocHelperApp(
      initialPdfPath: await openedPdf,
      desktop: desktop,
      arguments: arguments,
    ),
  );

  // Saves keep the version they replace; set up after the first frame so
  // loading the engine libraries does not hold up the start.
  unawaited(EngineBackups.enable());
  unawaited(EngineBackups.setMemoryBudgets());
  if (desktop == null) {
    // The desktop Documents directory belongs to the user.
    unawaited(EngineBackups.removeStaleTempFiles());
    unawaited(LiteRtGemmaRuntime.initialize());
  }
}

final GlobalKey<NavigatorState> navigatorKey = GlobalKey<NavigatorState>();

class DocHelperApp extends StatelessWidget {
  const DocHelperApp({
    super.key,
    this.initialPdfPath,
    this.desktop,
    this.arguments = const [],
  });

  final DesktopFiles? desktop;
  final List<String> arguments;

  final String? initialPdfPath;

  @override
  Widget build(BuildContext context) {
    return ChangeNotifierProvider(
      create: (_) => ThemeProvider(),
      child: Consumer<ThemeProvider>(
        builder: (context, themeProvider, _) {
          return DocumentIntentListener(
            navigatorKey: navigatorKey,
            child: MaterialApp(
              navigatorKey: navigatorKey,
              navigatorObservers: [
                scanRouteObserver,
                ?AnalyticsService.instance.observer,
              ],
              title: 'DocHelper',
              debugShowCheckedModeBanner: false,
              theme: themeProvider.lightTheme,
              darkTheme: themeProvider.darkTheme,
              themeMode: themeProvider.isDarkMode
                  ? ThemeMode.dark
                  : ThemeMode.light,
              // Apply both bars on a direct file launch, even when the
              // splash screen and home page are skipped.
              builder: (context, child) => AnnotatedRegion<SystemUiOverlayStyle>(
                value: themeProvider.systemOverlayStyle(
                  MediaQuery.platformBrightnessOf(context),
                ),
                child: child!,
              ),
              onGenerateInitialRoutes: (_) {
                final files = desktop;
                if (files != null) {
                  return [
                    MaterialPageRoute<void>(
                      settings: const RouteSettings(name: '/'),
                      builder: (_) => DesktopHome(files: files, arguments: arguments),
                    ),
                  ];
                }
                final path = initialPdfPath;
                if (path == null) {
                  return [
                    MaterialPageRoute<void>(
                      settings: const RouteSettings(
                        name: SplashScreen.routeName,
                      ),
                      builder: (_) => const SplashScreen(),
                    ),
                  ];
                }
                return [
                  MaterialPageRoute<void>(
                    settings: const RouteSettings(
                      name: DocumentIntentListener.viewerRouteName,
                    ),
                    builder: (_) => externalDocumentScreen(path),
                  ),
                ];
              },
              // Also gives Flutter a valid default route when rebuilding the
              // application (for example after a theme change).
              routes: {'/': (_) => const HomeScreen()},
            ),
          );
        },
      ),
    );
  }
}
