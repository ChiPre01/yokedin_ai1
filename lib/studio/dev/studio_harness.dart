import 'package:flutter/material.dart';
import 'package:yoked_in/studio/screens/studio_dashboard_screen.dart';
import 'package:yoked_in/studio/widgets/studio_ui.dart';
import 'package:yoked_in/theme/app_theme.dart';

/// Development entry point used for automated functional testing of Studio.
///
/// It mounts the same `StudioDashboardScreen` and `StudioEditorScreen` the app
/// uses (no copies, no mocks) without requiring Firebase sign-in, so the web
/// editor can be driven end to end in Chrome. It is not part of the app's
/// normal navigation: `lib/main.dart` never imports it.
void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const StudioTestApp());
}

class StudioTestApp extends StatelessWidget {
  const StudioTestApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Creator Editor (test harness)',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        brightness: Brightness.dark,
        scaffoldBackgroundColor: StudioPalette.background,
        colorScheme: ColorScheme.fromSeed(
          seedColor: StudioPalette.accent,
          brightness: Brightness.dark,
        ),
      ),
      home: const StudioDashboardScreen(),
    );
  }
}
