import 'package:material_ui/material_ui.dart';

/// Saffron on slate. One accent, used for what is playing and for the main
/// action on a screen, so covers stay the most colourful thing around.
class Palette {
  static const saffron = Color(0xffffbe2e);
  static const ink = Color(0xff14171b);
}

ThemeData buildTheme(Brightness brightness, {bool black = false}) {
  final dark = brightness == Brightness.dark;
  final page = dark ? (black ? Colors.black : const Color(0xff14171b)) : const Color(0xfff4f6f8);
  final raised = dark ? (black ? const Color(0xff101215) : const Color(0xff1d2126)) : Colors.white;
  final higher = dark ? const Color(0xff2a2f36) : const Color(0xffe4e8ed);
  final text = dark ? const Color(0xffeef1f4) : const Color(0xff14171b);
  final quiet = dark ? const Color(0xff9ea7b1) : const Color(0xff59636e);
  final accentText = dark ? Palette.saffron : const Color(0xff805300);
  final scheme = ColorScheme(
    brightness: brightness,
    primary: accentText,
    onPrimary: dark ? Palette.ink : Colors.white,
    primaryContainer: Palette.saffron,
    onPrimaryContainer: Palette.ink,
    secondary: accentText,
    onSecondary: dark ? Palette.ink : Colors.white,
    secondaryContainer: dark ? const Color(0xff3b3420) : const Color(0xffffebc0),
    onSecondaryContainer: dark ? const Color(0xffffdf9a) : const Color(0xff4a3000),
    error: dark ? const Color(0xffff9d8f) : const Color(0xffb3261e),
    onError: dark ? Palette.ink : Colors.white,
    surface: page,
    onSurface: text,
    onSurfaceVariant: quiet,
    surfaceContainerLowest: page,
    surfaceContainerLow: raised,
    surfaceContainer: raised,
    surfaceContainerHigh: raised,
    surfaceContainerHighest: higher,
    outline: quiet,
    outlineVariant: higher,
    inverseSurface: text,
    onInverseSurface: page,
    inversePrimary: Palette.saffron,
    surfaceTint: Colors.transparent,
  );
  const family = 'Hanken Grotesk';
  TextStyle style(double size, FontWeight weight, {double? height, double spacing = 0, Color? color}) => TextStyle(
    fontFamily: family,
    fontSize: size,
    fontWeight: weight,
    fontVariations: [FontVariation('wght', weight.value.toDouble())],
    height: height,
    letterSpacing: spacing,
    color: color ?? text,
  );
  return ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    brightness: brightness,
    fontFamily: family,
    scaffoldBackgroundColor: page,
    canvasColor: page,
    splashFactory: InkSparkle.splashFactory,
    visualDensity: VisualDensity.standard,
    textTheme: TextTheme(
      displaySmall: style(34, FontWeight.w700, height: 1.1, spacing: -0.8),
      headlineMedium: style(26, FontWeight.w700, height: 1.15, spacing: -0.5),
      headlineSmall: style(22, FontWeight.w700, height: 1.2, spacing: -0.3),
      titleLarge: style(20, FontWeight.w700, height: 1.2, spacing: -0.2),
      titleMedium: style(16, FontWeight.w600, height: 1.3),
      titleSmall: style(14, FontWeight.w600, height: 1.3),
      bodyLarge: style(16, FontWeight.w400, height: 1.4),
      bodyMedium: style(14.5, FontWeight.w400, height: 1.4),
      bodySmall: style(13, FontWeight.w400, height: 1.35, color: quiet),
      labelLarge: style(14.5, FontWeight.w600),
      labelMedium: style(12.5, FontWeight.w600),
      labelSmall: style(11.5, FontWeight.w500),
    ),
    appBarTheme: AppBarTheme(
      backgroundColor: page,
      foregroundColor: text,
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: false,
      titleTextStyle: style(22, FontWeight.w700, spacing: -0.3),
    ),
    navigationBarTheme: NavigationBarThemeData(
      height: 64,
      backgroundColor: raised,
      indicatorColor: scheme.secondaryContainer,
      labelTextStyle: WidgetStatePropertyAll(style(12, FontWeight.w600)),
      iconTheme: WidgetStateProperty.resolveWith(
        (s) => IconThemeData(size: 24, color: s.contains(WidgetState.selected) ? scheme.onSecondaryContainer : quiet),
      ),
    ),
    tabBarTheme: TabBarThemeData(
      labelStyle: style(15, FontWeight.w700),
      unselectedLabelStyle: style(15, FontWeight.w500),
      labelColor: text,
      unselectedLabelColor: quiet,
      indicatorColor: Palette.saffron,
      dividerColor: Colors.transparent,
      tabAlignment: TabAlignment.start,
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: Palette.saffron,
        foregroundColor: Palette.ink,
        disabledBackgroundColor: higher,
        textStyle: style(14.5, FontWeight.w700),
        minimumSize: const Size(64, 46),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        foregroundColor: text,
        side: BorderSide(color: higher, width: 1.5),
        textStyle: style(14.5, FontWeight.w600),
        minimumSize: const Size(64, 46),
      ),
    ),
    switchTheme: SwitchThemeData(
      trackColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? Palette.saffron : higher),
      thumbColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? Palette.ink : quiet),
      trackOutlineColor: const WidgetStatePropertyAll(Colors.transparent),
    ),
    checkboxTheme: CheckboxThemeData(
      fillColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? Palette.saffron : Colors.transparent),
      checkColor: const WidgetStatePropertyAll(Palette.ink),
    ),
    chipTheme: ChipThemeData(
      backgroundColor: Colors.transparent,
      selectedColor: scheme.secondaryContainer,
      side: BorderSide(color: higher),
      labelStyle: style(13.5, FontWeight.w500),
      showCheckmark: false,
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: raised,
      showDragHandle: true,
      constraints: const BoxConstraints(maxWidth: 560),
    ),
    dialogTheme: DialogThemeData(backgroundColor: raised),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: dark ? higher.withValues(alpha: 0.5) : higher.withValues(alpha: 0.6),
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide.none),
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: scheme.inverseSurface,
      contentTextStyle: style(14, FontWeight.w500, color: page),
    ),
    listTileTheme: ListTileThemeData(iconColor: quiet, titleTextStyle: style(15.5, FontWeight.w500), subtitleTextStyle: style(13, FontWeight.w400, color: quiet)),
    sliderTheme: SliderThemeData(
      trackHeight: 4,
      activeTrackColor: Palette.saffron,
      thumbColor: Palette.saffron,
      inactiveTrackColor: quiet.withValues(alpha: 0.3),
      overlayColor: Palette.saffron.withValues(alpha: 0.18),
      thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7),
    ),
    progressIndicatorTheme: ProgressIndicatorThemeData(color: Palette.saffron, linearTrackColor: higher),
    dividerTheme: DividerThemeData(color: higher, space: 1, thickness: 1),
  );
}
