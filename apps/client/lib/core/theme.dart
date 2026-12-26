import 'package:flutter/material.dart';

/// Paleta editorial escura do Destilador (`design.md` e §6).
abstract final class DestiladorColors {
  static const Color bg = Color(0xFF101713);
  static const Color surface = Color(0xFF202B24);
  static const Color border = Color(0xFF34463A);
  static const Color text = Color(0xFFEDF4EF);
  static const Color textSecondary = Color(0xFFA4B7AA);
  static const Color action = Color(0xFFA2E4B7);
  static const Color danger = Color(0xFFE57373);
  static const Color warning = Color(0xFFE6B964);
}

/// Espaçamentos e raios compartilhados (`design.md`).
abstract final class DestiladorTokens {
  static const double space1 = 4;
  static const double space2 = 8;
  static const double space3 = 12;
  static const double space4 = 16;
  static const double space6 = 24;

  static const double radiusSm = 12;
  static const double radiusMd = 14;
  static const double radiusLg = 16;

  static const double minTouchTarget = 48;
  static const double desktopBreakpoint = 1100;
  static const double maxReadingWidth = 680;
  static const Duration panelTransition = Duration(milliseconds: 150);

  /// Numerais tabulares para tempos e durações.
  static const List<FontFeature> tabularFigures = <FontFeature>[
    FontFeature.tabularFigures(),
  ];
}

/// Constrói o tema escuro editorial do Destilador.
ThemeData buildDestiladorTheme() {
  const colorScheme = ColorScheme.dark(
    primary: DestiladorColors.action,
    onPrimary: DestiladorColors.bg,
    secondary: DestiladorColors.action,
    onSecondary: DestiladorColors.bg,
    error: DestiladorColors.danger,
    onError: DestiladorColors.bg,
    surface: DestiladorColors.surface,
    onSurface: DestiladorColors.text,
    surfaceContainerLowest: DestiladorColors.bg,
    surfaceContainerLow: Color(0xFF16201A),
    surfaceContainer: DestiladorColors.surface,
    surfaceContainerHigh: Color(0xFF26332B),
    outline: DestiladorColors.border,
    outlineVariant: DestiladorColors.border,
  );

  final textTheme = const TextTheme(
    headlineMedium: TextStyle(
      fontSize: 28,
      height: 1.25,
      fontWeight: FontWeight.w600,
      color: DestiladorColors.text,
      fontFamilyFallback: <String>['Georgia', 'serif'],
    ),
    titleLarge: TextStyle(
      fontSize: 20,
      height: 1.3,
      fontWeight: FontWeight.w600,
      color: DestiladorColors.text,
      fontFamilyFallback: <String>['Georgia', 'serif'],
    ),
    titleMedium: TextStyle(
      fontSize: 16,
      height: 1.35,
      fontWeight: FontWeight.w600,
      color: DestiladorColors.text,
    ),
    bodyLarge: TextStyle(
      fontSize: 16,
      height: 1.5,
      fontWeight: FontWeight.w400,
      color: DestiladorColors.text,
    ),
    bodyMedium: TextStyle(
      fontSize: 14,
      height: 1.45,
      fontWeight: FontWeight.w400,
      color: DestiladorColors.text,
    ),
    labelLarge: TextStyle(
      fontSize: 14,
      height: 1.2,
      fontWeight: FontWeight.w600,
      color: DestiladorColors.text,
    ),
    labelMedium: TextStyle(
      fontSize: 12,
      height: 1.3,
      fontWeight: FontWeight.w500,
      color: DestiladorColors.textSecondary,
    ),
    bodySmall: TextStyle(
      fontSize: 12,
      height: 1.35,
      fontWeight: FontWeight.w400,
      color: DestiladorColors.textSecondary,
    ),
  );

  final shape12 = RoundedRectangleBorder(
    borderRadius: BorderRadius.circular(DestiladorTokens.radiusSm),
  );

  final inputBorder = OutlineInputBorder(
    borderRadius: BorderRadius.circular(DestiladorTokens.radiusSm),
    borderSide: const BorderSide(color: DestiladorColors.border),
  );

  return ThemeData(
    useMaterial3: true,
    brightness: Brightness.dark,
    colorScheme: colorScheme,
    scaffoldBackgroundColor: DestiladorColors.bg,
    canvasColor: DestiladorColors.bg,
    textTheme: textTheme,
    dividerTheme: const DividerThemeData(
      color: DestiladorColors.border,
      thickness: 1,
      space: 1,
    ),
    appBarTheme: const AppBarTheme(
      backgroundColor: DestiladorColors.bg,
      foregroundColor: DestiladorColors.text,
      elevation: 0,
      scrolledUnderElevation: 0,
      surfaceTintColor: Colors.transparent,
    ),
    cardTheme: CardThemeData(
      color: DestiladorColors.surface,
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(DestiladorTokens.radiusLg),
        side: const BorderSide(color: DestiladorColors.border),
      ),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: DestiladorColors.surface,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(DestiladorTokens.radiusLg),
        side: const BorderSide(color: DestiladorColors.border),
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: DestiladorColors.surface,
      hintStyle: const TextStyle(color: DestiladorColors.textSecondary),
      labelStyle: const TextStyle(color: DestiladorColors.textSecondary),
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
      border: inputBorder,
      enabledBorder: inputBorder,
      focusedBorder: inputBorder.copyWith(
        borderSide: const BorderSide(
          color: DestiladorColors.action,
          width: 1.5,
        ),
      ),
      errorBorder: inputBorder.copyWith(
        borderSide: const BorderSide(color: DestiladorColors.danger),
      ),
    ),
    elevatedButtonTheme: ElevatedButtonThemeData(
      style: ElevatedButton.styleFrom(
        backgroundColor: DestiladorColors.action,
        foregroundColor: DestiladorColors.bg,
        disabledBackgroundColor: DestiladorColors.border,
        disabledForegroundColor: DestiladorColors.textSecondary,
        minimumSize: const Size(
          DestiladorTokens.minTouchTarget,
          DestiladorTokens.minTouchTarget,
        ),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        shape: shape12,
        elevation: 0,
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: DestiladorColors.action,
        foregroundColor: DestiladorColors.bg,
        disabledBackgroundColor: DestiladorColors.border,
        disabledForegroundColor: DestiladorColors.textSecondary,
        minimumSize: const Size(
          DestiladorTokens.minTouchTarget,
          DestiladorTokens.minTouchTarget,
        ),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        shape: shape12,
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        foregroundColor: DestiladorColors.text,
        side: const BorderSide(color: DestiladorColors.border),
        minimumSize: const Size(
          DestiladorTokens.minTouchTarget,
          DestiladorTokens.minTouchTarget,
        ),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        shape: shape12,
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        foregroundColor: DestiladorColors.action,
        minimumSize: const Size(
          DestiladorTokens.minTouchTarget,
          DestiladorTokens.minTouchTarget,
        ),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        shape: shape12,
      ),
    ),
    iconButtonTheme: IconButtonThemeData(
      style: IconButton.styleFrom(
        minimumSize: const Size(
          DestiladorTokens.minTouchTarget,
          DestiladorTokens.minTouchTarget,
        ),
      ),
    ),
    chipTheme: ChipThemeData(
      backgroundColor: DestiladorColors.surface,
      selectedColor: const Color(0xFF284231),
      disabledColor: DestiladorColors.bg,
      labelStyle: const TextStyle(color: DestiladorColors.text, fontSize: 12),
      secondaryLabelStyle: const TextStyle(
        color: DestiladorColors.action,
        fontSize: 12,
        fontWeight: FontWeight.w600,
      ),
      side: const BorderSide(color: DestiladorColors.border),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(DestiladorTokens.radiusSm),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
    ),
    checkboxTheme: CheckboxThemeData(
      side: const BorderSide(color: DestiladorColors.textSecondary, width: 1.5),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4)),
      fillColor: WidgetStateProperty.resolveWith<Color>((states) {
        if (states.contains(WidgetState.selected)) {
          return DestiladorColors.action;
        }
        return Colors.transparent;
      }),
      checkColor: WidgetStateProperty.all<Color>(DestiladorColors.bg),
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: DestiladorColors.surface,
      indicatorColor: const Color(0xFF2A4232),
      surfaceTintColor: Colors.transparent,
      labelTextStyle: WidgetStateProperty.resolveWith<TextStyle>((states) {
        final selected = states.contains(WidgetState.selected);
        return TextStyle(
          fontSize: 12,
          fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
          color: selected
              ? DestiladorColors.action
              : DestiladorColors.textSecondary,
        );
      }),
      iconTheme: WidgetStateProperty.resolveWith<IconThemeData>((states) {
        final selected = states.contains(WidgetState.selected);
        return IconThemeData(
          color: selected
              ? DestiladorColors.action
              : DestiladorColors.textSecondary,
        );
      }),
    ),
    navigationRailTheme: const NavigationRailThemeData(
      backgroundColor: DestiladorColors.bg,
      indicatorColor: Color(0xFF2A4232),
      selectedIconTheme: IconThemeData(color: DestiladorColors.action),
      unselectedIconTheme: IconThemeData(color: DestiladorColors.textSecondary),
      selectedLabelTextStyle: TextStyle(
        color: DestiladorColors.action,
        fontSize: 13,
        fontWeight: FontWeight.w600,
      ),
      unselectedLabelTextStyle: TextStyle(
        color: DestiladorColors.textSecondary,
        fontSize: 13,
        fontWeight: FontWeight.w500,
      ),
    ),
    snackBarTheme: SnackBarThemeData(
      backgroundColor: DestiladorColors.surface,
      contentTextStyle: const TextStyle(color: DestiladorColors.text),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(DestiladorTokens.radiusSm),
        side: const BorderSide(color: DestiladorColors.border),
      ),
      behavior: SnackBarBehavior.floating,
    ),
  );
}
