import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The three looks the user can pick on the profile page.
///
/// [light] is the default. [dim] is the moderate one: a soft slate grey that
/// sits between the bright light theme and the deep dark theme.
enum AppThemeMode { light, dim, dark }

extension AppThemeModeX on AppThemeMode {
  String get label {
    switch (this) {
      case AppThemeMode.light:
        return 'Light';
      case AppThemeMode.dim:
        return 'Dim';
      case AppThemeMode.dark:
        return 'Dark';
    }
  }

  String get description {
    switch (this) {
      case AppThemeMode.light:
        return 'Bright and clean';
      case AppThemeMode.dim:
        return 'Soft grey, easy on the eyes';
      case AppThemeMode.dark:
        return 'Deep black for night';
    }
  }

  IconData get icon {
    switch (this) {
      case AppThemeMode.light:
        return Icons.light_mode_outlined;
      case AppThemeMode.dim:
        return Icons.brightness_4_outlined;
      case AppThemeMode.dark:
        return Icons.dark_mode_outlined;
    }
  }

  Brightness get brightness => this == AppThemeMode.light
      ? Brightness.light
      : Brightness.dark;

  /// The value stored on the device, so a rename of the enum order cannot
  /// change the saved choice.
  String get storageKey => name;
}

/// Keeps the chosen theme and writes it to the device, so the app opens with
/// the same look every time.
final appThemeModeProvider =
    NotifierProvider<AppThemeModeNotifier, AppThemeMode>(
  AppThemeModeNotifier.new,
);

class AppThemeModeNotifier extends Notifier<AppThemeMode> {
  static const _prefsKey = 'app_theme_mode';

  @override
  AppThemeMode build() {
    unawaited(_restore());
    return AppThemeMode.light;
  }

  Future<void> _restore() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getString(_prefsKey);
      if (saved == null) return;
      for (final mode in AppThemeMode.values) {
        if (mode.storageKey == saved) {
          state = mode;
          return;
        }
      }
    } catch (_) {
      // A theme that cannot be read is not worth a broken app.
    }
  }

  Future<void> select(AppThemeMode mode) async {
    if (state == mode) return;
    state = mode;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_prefsKey, mode.storageKey);
    } catch (_) {
      // The choice still applies for this session.
    }
  }
}

/// The colours that are not part of a Material [ColorScheme] but still make
/// the app look like one product across the three themes.
@immutable
class AppPalette extends ThemeExtension<AppPalette> {
  const AppPalette({
    required this.background,
    required this.surface,
    required this.surfaceAlt,
    required this.line,
    required this.text,
    required this.muted,
    required this.success,
    required this.warning,
    required this.danger,
    required this.heroGradient,
    required this.onHero,
    required this.previewBackground,
    required this.previewSurface,
    required this.previewAccent,
    required this.isDark,
  });

  final Color background;
  final Color surface;
  final Color surfaceAlt;
  final Color line;
  final Color text;
  final Color muted;
  final Color success;
  final Color warning;
  final Color danger;
  final List<Color> heroGradient;
  final Color onHero;

  /// Colours used to draw the small theme sample on the profile page.
  final Color previewBackground;
  final Color previewSurface;
  final Color previewAccent;

  final bool isDark;

  @override
  AppPalette copyWith({
    Color? background,
    Color? surface,
    Color? surfaceAlt,
    Color? line,
    Color? text,
    Color? muted,
    Color? success,
    Color? warning,
    Color? danger,
    List<Color>? heroGradient,
    Color? onHero,
    Color? previewBackground,
    Color? previewSurface,
    Color? previewAccent,
    bool? isDark,
  }) {
    return AppPalette(
      background: background ?? this.background,
      surface: surface ?? this.surface,
      surfaceAlt: surfaceAlt ?? this.surfaceAlt,
      line: line ?? this.line,
      text: text ?? this.text,
      muted: muted ?? this.muted,
      success: success ?? this.success,
      warning: warning ?? this.warning,
      danger: danger ?? this.danger,
      heroGradient: heroGradient ?? this.heroGradient,
      onHero: onHero ?? this.onHero,
      previewBackground: previewBackground ?? this.previewBackground,
      previewSurface: previewSurface ?? this.previewSurface,
      previewAccent: previewAccent ?? this.previewAccent,
      isDark: isDark ?? this.isDark,
    );
  }

  @override
  AppPalette lerp(ThemeExtension<AppPalette>? other, double t) {
    if (other is! AppPalette) return this;
    return AppPalette(
      background: Color.lerp(background, other.background, t)!,
      surface: Color.lerp(surface, other.surface, t)!,
      surfaceAlt: Color.lerp(surfaceAlt, other.surfaceAlt, t)!,
      line: Color.lerp(line, other.line, t)!,
      text: Color.lerp(text, other.text, t)!,
      muted: Color.lerp(muted, other.muted, t)!,
      success: Color.lerp(success, other.success, t)!,
      warning: Color.lerp(warning, other.warning, t)!,
      danger: Color.lerp(danger, other.danger, t)!,
      heroGradient: [
        for (var i = 0; i < heroGradient.length && i < other.heroGradient.length; i++)
          Color.lerp(heroGradient[i], other.heroGradient[i], t)!,
      ],
      onHero: Color.lerp(onHero, other.onHero, t)!,
      previewBackground: Color.lerp(previewBackground, other.previewBackground, t)!,
      previewSurface: Color.lerp(previewSurface, other.previewSurface, t)!,
      previewAccent: Color.lerp(previewAccent, other.previewAccent, t)!,
      isDark: t < 0.5 ? isDark : other.isDark,
    );
  }
}

/// Short way to read the palette in a widget:
/// `final palette = context.palette;`
extension AppPaletteContext on BuildContext {
  AppPalette get palette =>
      Theme.of(this).extension<AppPalette>() ?? AppTheme.lightPalette;
  ColorScheme get colors => Theme.of(this).colorScheme;
}

/// The palette of the theme that is on screen now, for the places that cannot
/// read a [BuildContext]: painters, and older screens that build colours in
/// `const`-heavy code.
///
/// `MaterialApp` binds it on every build, so it always matches the theme the
/// user picked. New code should use `context.palette` instead.
class AppColors {
  const AppColors._();

  static AppPalette _palette = AppTheme.lightPalette;
  static Color _primary = AppTheme.brand;

  static void bind(BuildContext context) {
    _palette = context.palette;
    _primary = Theme.of(context).colorScheme.primary;
  }

  static AppPalette get palette => _palette;
  static bool get isDark => _palette.isDark;
  static Color get background => _palette.background;
  static Color get surface => _palette.surface;
  static Color get surfaceAlt => _palette.surfaceAlt;
  static Color get line => _palette.line;
  static Color get text => _palette.text;
  static Color get muted => _palette.muted;
  static Color get success => _palette.success;
  static Color get warning => _palette.warning;
  static Color get danger => _palette.danger;
  static Color get primary => _primary;
}

/// Builds the three themes from one set of rules, so they look like the same
/// product and only the light change.
class AppTheme {
  const AppTheme._();

  /// The brand colour. Every theme is generated around it.
  static const brand = Color(0xFF4F46E5);
  static const violet = Color(0xFF7C3AED);
  static const sky = Color(0xFF0EA5E9);

  static const lightPalette = AppPalette(
    background: Color(0xFFF6F7FB),
    surface: Color(0xFFFFFFFF),
    surfaceAlt: Color(0xFFF0F2F8),
    line: Color(0xFFE4E8F1),
    text: Color(0xFF0F172A),
    muted: Color(0xFF64748B),
    success: Color(0xFF15803D),
    warning: Color(0xFFB45309),
    danger: Color(0xFFDC2626),
    heroGradient: [Color(0xFF4F46E5), Color(0xFF7C3AED)],
    onHero: Color(0xFFFFFFFF),
    previewBackground: Color(0xFFF6F7FB),
    previewSurface: Color(0xFFFFFFFF),
    previewAccent: Color(0xFF4F46E5),
    isDark: false,
  );

  static const dimPalette = AppPalette(
    background: Color(0xFF1B1F2A),
    surface: Color(0xFF242A36),
    surfaceAlt: Color(0xFF2C3342),
    line: Color(0xFF343D4D),
    text: Color(0xFFE8ECF4),
    muted: Color(0xFF9BA5B8),
    success: Color(0xFF4ADE80),
    warning: Color(0xFFFBBF24),
    danger: Color(0xFFF87171),
    heroGradient: [Color(0xFF5B54E8), Color(0xFF8B5CF6)],
    onHero: Color(0xFFFFFFFF),
    previewBackground: Color(0xFF1B1F2A),
    previewSurface: Color(0xFF242A36),
    previewAccent: Color(0xFF8B5CF6),
    isDark: true,
  );

  static const darkPalette = AppPalette(
    background: Color(0xFF0A0C11),
    surface: Color(0xFF12151D),
    surfaceAlt: Color(0xFF1A1F29),
    line: Color(0xFF232A36),
    text: Color(0xFFF2F5FA),
    muted: Color(0xFF8B97AB),
    success: Color(0xFF34D399),
    warning: Color(0xFFFBBF24),
    danger: Color(0xFFF87171),
    heroGradient: [Color(0xFF4F46E5), Color(0xFF6D28D9)],
    onHero: Color(0xFFFFFFFF),
    previewBackground: Color(0xFF0A0C11),
    previewSurface: Color(0xFF12151D),
    previewAccent: Color(0xFF6366F1),
    isDark: true,
  );

  static AppPalette paletteOf(AppThemeMode mode) {
    switch (mode) {
      case AppThemeMode.light:
        return lightPalette;
      case AppThemeMode.dim:
        return dimPalette;
      case AppThemeMode.dark:
        return darkPalette;
    }
  }

  static AppThemeMode modeOf(Brightness brightness) =>
      brightness == Brightness.dark ? AppThemeMode.dark : AppThemeMode.light;

  /// The single place where a theme is assembled.
  static ThemeData of(AppThemeMode mode) {
    final palette = paletteOf(mode);
    final brightness = mode.brightness;
    final scheme = ColorScheme.fromSeed(
      seedColor: brand,
      brightness: brightness,
      primary: mode == AppThemeMode.light ? brand : const Color(0xFF8B93FF),
      onPrimary: brightness == Brightness.light
          ? Colors.white
          : const Color(0xFF0B0E14),
      secondary: mode == AppThemeMode.light ? violet : const Color(0xFFC4B5FD),
      surface: palette.surface,
      onSurface: palette.text,
      error: palette.danger,
    );

    final base = ThemeData(
      useMaterial3: true,
      brightness: brightness,
      colorScheme: scheme,
    );

    final textTheme = base.textTheme
        .apply(bodyColor: palette.text, displayColor: palette.text)
        .copyWith(
          displaySmall: base.textTheme.displaySmall?.copyWith(
            fontWeight: FontWeight.w700,
            letterSpacing: -0.8,
            color: palette.text,
          ),
          headlineMedium: base.textTheme.headlineMedium?.copyWith(
            fontWeight: FontWeight.w700,
            letterSpacing: -0.5,
            color: palette.text,
          ),
          headlineSmall: base.textTheme.headlineSmall?.copyWith(
            fontWeight: FontWeight.w700,
            letterSpacing: -0.3,
            color: palette.text,
          ),
          titleLarge: base.textTheme.titleLarge?.copyWith(
            fontWeight: FontWeight.w700,
            letterSpacing: -0.2,
            color: palette.text,
          ),
          titleMedium: base.textTheme.titleMedium?.copyWith(
            fontWeight: FontWeight.w600,
            color: palette.text,
          ),
          titleSmall: base.textTheme.titleSmall?.copyWith(
            fontWeight: FontWeight.w600,
            letterSpacing: 0.1,
            color: palette.text,
          ),
          bodyMedium: base.textTheme.bodyMedium?.copyWith(
            height: 1.42,
            color: palette.text,
          ),
          bodySmall: base.textTheme.bodySmall?.copyWith(
            height: 1.4,
            color: palette.muted,
          ),
          labelLarge: base.textTheme.labelLarge?.copyWith(
            fontWeight: FontWeight.w600,
            letterSpacing: 0.1,
          ),
        );

    final radius = BorderRadius.circular(16);

    return base.copyWith(
      scaffoldBackgroundColor: palette.background,
      canvasColor: palette.background,
      textTheme: textTheme,
      extensions: [palette],
      splashFactory: InkSparkle.splashFactory,
      appBarTheme: AppBarTheme(
        backgroundColor: palette.background,
        surfaceTintColor: Colors.transparent,
        foregroundColor: palette.text,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: false,
        iconTheme: IconThemeData(color: palette.text, size: 22),
        actionsIconTheme: IconThemeData(color: palette.muted, size: 22),
        titleTextStyle: textTheme.titleLarge?.copyWith(
          fontSize: 19.5,
          fontWeight: FontWeight.w700,
          color: palette.text,
          letterSpacing: -0.3,
        ),
        systemOverlayStyle: brightness == Brightness.light
            ? SystemUiOverlayStyle.dark.copyWith(
                statusBarColor: Colors.transparent,
                systemNavigationBarColor: palette.surface,
                systemNavigationBarIconBrightness: Brightness.dark,
              )
            : SystemUiOverlayStyle.light.copyWith(
                statusBarColor: Colors.transparent,
                systemNavigationBarColor: palette.surface,
                systemNavigationBarIconBrightness: Brightness.light,
              ),
      ),
      cardTheme: CardThemeData(
        color: palette.surface,
        surfaceTintColor: Colors.transparent,
        shadowColor: Colors.black.withValues(alpha: 0.06),
        elevation: 0,
        margin: EdgeInsets.zero,
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: BorderSide(color: palette.line),
        ),
      ),
      dividerTheme: DividerThemeData(
        color: palette.line,
        thickness: 1,
        space: 1,
      ),
      listTileTheme: ListTileThemeData(
        iconColor: palette.muted,
        textColor: palette.text,
        titleTextStyle: textTheme.titleMedium?.copyWith(fontSize: 15.5),
        subtitleTextStyle: textTheme.bodySmall?.copyWith(
          fontSize: 12.5,
          color: palette.muted,
        ),
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: palette.surfaceAlt,
        isDense: true,
        hintStyle: textTheme.bodyMedium?.copyWith(color: palette.muted),
        labelStyle: textTheme.bodyMedium?.copyWith(color: palette.muted),
        floatingLabelStyle: textTheme.bodySmall?.copyWith(
          color: scheme.primary,
          fontWeight: FontWeight.w600,
        ),
        prefixIconColor: palette.muted,
        suffixIconColor: palette.muted,
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 16, vertical: 15),
        border: OutlineInputBorder(
          borderRadius: radius,
          borderSide: BorderSide(color: palette.line),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: radius,
          borderSide: BorderSide(color: palette.line),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: radius,
          borderSide: BorderSide(color: scheme.primary, width: 1.6),
        ),
        errorBorder: OutlineInputBorder(
          borderRadius: radius,
          borderSide: BorderSide(color: palette.danger),
        ),
        focusedErrorBorder: OutlineInputBorder(
          borderRadius: radius,
          borderSide: BorderSide(color: palette.danger, width: 1.6),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          minimumSize: const Size(0, 50),
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
          textStyle: const TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w600,
            letterSpacing: 0.1,
          ),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
          ),
        ),
      ),
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          elevation: 0,
          backgroundColor: scheme.primary,
          foregroundColor: scheme.onPrimary,
          minimumSize: const Size(0, 50),
          shadowColor: Colors.transparent,
          textStyle: const TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w600,
          ),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
          ),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: palette.text,
          minimumSize: const Size(0, 50),
          side: BorderSide(color: palette.line),
          textStyle: const TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w600,
          ),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
          ),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: scheme.primary,
          textStyle: const TextStyle(fontWeight: FontWeight.w600),
        ),
      ),
      floatingActionButtonTheme: FloatingActionButtonThemeData(
        backgroundColor: scheme.primary,
        foregroundColor: scheme.onPrimary,
        elevation: 2,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
        ),
      ),
      chipTheme: ChipThemeData(
        backgroundColor: palette.surfaceAlt,
        selectedColor: scheme.primary.withValues(alpha: 0.16),
        side: BorderSide(color: palette.line),
        labelStyle: textTheme.bodySmall?.copyWith(
          color: palette.text,
          fontWeight: FontWeight.w600,
        ),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: palette.surface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(22),
          side: BorderSide(color: palette.line),
        ),
        titleTextStyle: textTheme.titleLarge?.copyWith(fontSize: 18),
        contentTextStyle: textTheme.bodyMedium?.copyWith(color: palette.muted),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: palette.surface,
        surfaceTintColor: Colors.transparent,
        modalBackgroundColor: palette.surface,
        showDragHandle: true,
        dragHandleColor: palette.line,
        elevation: 0,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(26)),
        ),
      ),
      popupMenuTheme: PopupMenuThemeData(
        color: palette.surface,
        surfaceTintColor: Colors.transparent,
        elevation: 6,
        shadowColor: Colors.black.withValues(alpha: 0.18),
        textStyle: textTheme.bodyMedium,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: palette.line),
        ),
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: palette.surface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        height: 68,
        indicatorColor: scheme.primary.withValues(alpha: 0.13),
        indicatorShape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
        ),
        labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
        labelTextStyle: WidgetStateProperty.resolveWith((states) {
          final selected = states.contains(WidgetState.selected);
          return textTheme.labelSmall?.copyWith(
            fontSize: 11.5,
            fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
            color: selected ? scheme.primary : palette.muted,
          );
        }),
        iconTheme: WidgetStateProperty.resolveWith((states) {
          final selected = states.contains(WidgetState.selected);
          return IconThemeData(
            size: 23,
            color: selected ? scheme.primary : palette.muted,
          );
        }),
      ),
      bottomNavigationBarTheme: BottomNavigationBarThemeData(
        backgroundColor: palette.surface,
        selectedItemColor: scheme.primary,
        unselectedItemColor: palette.muted,
        elevation: 0,
        type: BottomNavigationBarType.fixed,
        selectedLabelStyle: const TextStyle(
          fontSize: 11.5,
          fontWeight: FontWeight.w700,
        ),
        unselectedLabelStyle: const TextStyle(
          fontSize: 11.5,
          fontWeight: FontWeight.w500,
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: palette.isDark ? palette.surfaceAlt : palette.text,
        contentTextStyle: textTheme.bodyMedium?.copyWith(
          color: palette.isDark ? palette.text : Colors.white,
        ),
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
        ),
      ),
      progressIndicatorTheme: ProgressIndicatorThemeData(
        color: scheme.primary,
        linearTrackColor: palette.surfaceAlt,
        circularTrackColor: palette.surfaceAlt,
      ),
      switchTheme: SwitchThemeData(
        thumbColor: WidgetStateProperty.resolveWith((states) {
          return states.contains(WidgetState.selected)
              ? scheme.onPrimary
              : palette.muted;
        }),
        trackColor: WidgetStateProperty.resolveWith((states) {
          return states.contains(WidgetState.selected)
              ? scheme.primary
              : palette.surfaceAlt;
        }),
        trackOutlineColor:
            WidgetStateProperty.resolveWith((_) => palette.line),
      ),
      tooltipTheme: TooltipThemeData(
        decoration: BoxDecoration(
          color: palette.isDark ? palette.surfaceAlt : palette.text,
          borderRadius: BorderRadius.circular(8),
        ),
        textStyle: textTheme.bodySmall?.copyWith(
          color: palette.isDark ? palette.text : Colors.white,
        ),
      ),
      iconTheme: IconThemeData(color: palette.muted),
      dividerColor: palette.line,
      shadowColor: Colors.black.withValues(alpha: 0.08),
    );
  }
}
