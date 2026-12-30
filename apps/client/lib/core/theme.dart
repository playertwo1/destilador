// ignore_for_file: deprecated_member_use_from_same_package

import 'package:flutter/material.dart';

/// Paleta editorial escura padrão do Destilador (`design.md` e §6),
/// com contraste WCAG 2.1 AA para texto (>= 4.5:1) e controles (>= 3.0:1).
@Deprecated('Use DestiladorThemeColors.of(context) instead.')
abstract final class DestiladorColors {
  static const Color bg = Color(0xFF101713);
  static const Color surface = Color(0xFF202B24);

  /// Borda de controles interativos (WCAG 1.4.11: 4.89:1 sobre `#101713`,
  /// 3.94:1 sobre `#202B24`).
  static const Color border = Color(0xFF6F8B78);

  /// Divisor estritamente decorativo (não usar em bordas interativas).
  static const Color divider = Color(0xFF34463A);

  static const Color text = Color(0xFFEDF4EF);
  static const Color textSecondary = Color(0xFFA4B7AA);
  static const Color action = Color(0xFFA2E4B7);
  static const Color onAction = Color(0xFF101713);

  /// Anel de foco quente distinto do preenchimento `#A2E4B7` com halo interno
  /// de 2 px em `#101713`.
  static const Color focusRing = Color(0xFFF2D06B);
  static const Color focusHalo = Color(0xFF101713);

  static const Color danger = Color(0xFFE57373);
  static const Color warning = Color(0xFFE6B964);
}

/// Espaçamentos, raios e breakpoints compartilhados (`design.md`).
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
  static const double tabletBreakpoint = 600;
  static const double desktopBreakpoint = 1100;
  static const double desktopListColumnWidth = 360;
  static const double minDesktopReadingWidth = 520;
  static const double autoCollapseTextScale = 1.5;
  static const double maxReadingWidth = 680;
  static const double focusRingWidth = 2;
  static const double focusHaloWidth = 2;
  static const Duration panelTransition = Duration(milliseconds: 150);

  /// Numerais tabulares para tempos e durações.
  static const List<FontFeature> tabularFigures = <FontFeature>[
    FontFeature.tabularFigures(),
  ];
}

/// Extensão de tema com tokens semânticos WCAG 2.1 AA para os modos escuro,
/// claro e alto contraste.
@immutable
class DestiladorThemeColors extends ThemeExtension<DestiladorThemeColors> {
  const DestiladorThemeColors({
    required this.bg,
    required this.surface,
    required this.surfaceLow,
    required this.surfaceHigh,
    required this.border,
    required this.divider,
    required this.text,
    required this.textSecondary,
    required this.action,
    required this.onAction,
    required this.focusRing,
    required this.focusHalo,
    required this.danger,
    required this.warning,
    required this.dangerSurface,
    required this.warningSurface,
    required this.accentSurface,
    required this.onDanger,
    required this.selectedSurface,
    required this.navIndicator,
  });

  final Color bg;
  final Color surface;
  final Color surfaceLow;
  final Color surfaceHigh;
  final Color border;
  final Color divider;
  final Color text;
  final Color textSecondary;
  final Color action;
  final Color onAction;
  final Color focusRing;
  final Color focusHalo;
  final Color danger;
  final Color warning;
  final Color dangerSurface;
  final Color warningSurface;
  final Color accentSurface;
  final Color onDanger;
  final Color selectedSurface;
  final Color navIndicator;

  /// Paleta botânica escura padrão.
  static const DestiladorThemeColors dark = DestiladorThemeColors(
    bg: DestiladorColors.bg,
    surface: DestiladorColors.surface,
    surfaceLow: Color(0xFF16201A),
    surfaceHigh: Color(0xFF26332B),
    border: DestiladorColors.border,
    divider: DestiladorColors.divider,
    text: DestiladorColors.text,
    textSecondary: DestiladorColors.textSecondary,
    action: DestiladorColors.action,
    onAction: DestiladorColors.onAction,
    focusRing: DestiladorColors.focusRing,
    focusHalo: DestiladorColors.focusHalo,
    danger: DestiladorColors.danger,
    warning: DestiladorColors.warning,
    dangerSurface: Color(0xFF2D1E1E),
    warningSurface: Color(0xFF2B2518),
    accentSurface: Color(0xFF1A2D21),
    onDanger: Color(0xFF101713),
    selectedSurface: Color(0xFF1C2E23),
    navIndicator: Color(0xFF2A4232),
  );

  /// Paleta editorial clara WCAG 2.1 AA.
  static const DestiladorThemeColors light = DestiladorThemeColors(
    bg: Color(0xFFF6FAF7),
    surface: Color(0xFFFFFFFF),
    surfaceLow: Color(0xFFEDF4EF),
    surfaceHigh: Color(0xFFE1ECE5),
    border: Color(0xFF4A6554),
    divider: Color(0xFFC8D6CD),
    text: Color(0xFF101713),
    textSecondary: Color(0xFF3B5243),
    action: Color(0xFF146B3A),
    onAction: Color(0xFFFFFFFF),
    focusRing: Color(0xFF8C5A00),
    focusHalo: Color(0xFFFFFFFF),
    danger: Color(0xFFB3261E),
    warning: Color(0xFF8A5300),
    dangerSurface: Color(0xFFFDECEA),
    warningSurface: Color(0xFFFEF6E4),
    accentSurface: Color(0xFFE7F4EC),
    onDanger: Color(0xFFFFFFFF),
    selectedSurface: Color(0xFFE2F1E8),
    navIndicator: Color(0xFFD0E8D9),
  );

  /// Paleta escura de alto contraste (WCAG AAA / sistema).
  static const DestiladorThemeColors highContrastDark = DestiladorThemeColors(
    bg: Color(0xFF000000),
    surface: Color(0xFF0B120E),
    surfaceLow: Color(0xFF060A08),
    surfaceHigh: Color(0xFF142119),
    border: Color(0xFFC4DEC9),
    divider: Color(0xFF6F8B78),
    text: Color(0xFFFFFFFF),
    textSecondary: Color(0xFFD7E7DC),
    action: Color(0xFFB8FFD0),
    onAction: Color(0xFF000000),
    focusRing: Color(0xFFFFE066),
    focusHalo: Color(0xFF000000),
    danger: Color(0xFFFF9E9E),
    warning: Color(0xFFFFD166),
    dangerSurface: Color(0xFF260B0B),
    warningSurface: Color(0xFF241A00),
    accentSurface: Color(0xFF0C2416),
    onDanger: Color(0xFF000000),
    selectedSurface: Color(0xFF16291E),
    navIndicator: Color(0xFF1E3A2A),
  );

  /// Paleta clara de alto contraste (WCAG AAA / sistema).
  static const DestiladorThemeColors highContrastLight = DestiladorThemeColors(
    bg: Color(0xFFFFFFFF),
    surface: Color(0xFFF4F8F5),
    surfaceLow: Color(0xFFEBF2ED),
    surfaceHigh: Color(0xFFDAE6DF),
    border: Color(0xFF101713),
    divider: Color(0xFF3B5243),
    text: Color(0xFF000000),
    textSecondary: Color(0xFF1B2B21),
    action: Color(0xFF0B4D29),
    onAction: Color(0xFFFFFFFF),
    focusRing: Color(0xFF6B4100),
    focusHalo: Color(0xFFFFFFFF),
    danger: Color(0xFF8C0009),
    warning: Color(0xFF6B3E00),
    dangerSurface: Color(0xFFFFF0F1),
    warningSurface: Color(0xFFFFF8E6),
    accentSurface: Color(0xFFE6F5EC),
    onDanger: Color(0xFFFFFFFF),
    selectedSurface: Color(0xFFD8EBDF),
    navIndicator: Color(0xFFC2E0CE),
  );

  static DestiladorThemeColors of(BuildContext context) {
    return Theme.of(context).extension<DestiladorThemeColors>() ?? dark;
  }

  @override
  DestiladorThemeColors copyWith({
    Color? bg,
    Color? surface,
    Color? surfaceLow,
    Color? surfaceHigh,
    Color? border,
    Color? divider,
    Color? text,
    Color? textSecondary,
    Color? action,
    Color? onAction,
    Color? focusRing,
    Color? focusHalo,
    Color? danger,
    Color? warning,
    Color? dangerSurface,
    Color? warningSurface,
    Color? accentSurface,
    Color? onDanger,
    Color? selectedSurface,
    Color? navIndicator,
  }) {
    return DestiladorThemeColors(
      bg: bg ?? this.bg,
      surface: surface ?? this.surface,
      surfaceLow: surfaceLow ?? this.surfaceLow,
      surfaceHigh: surfaceHigh ?? this.surfaceHigh,
      border: border ?? this.border,
      divider: divider ?? this.divider,
      text: text ?? this.text,
      textSecondary: textSecondary ?? this.textSecondary,
      action: action ?? this.action,
      onAction: onAction ?? this.onAction,
      focusRing: focusRing ?? this.focusRing,
      focusHalo: focusHalo ?? this.focusHalo,
      danger: danger ?? this.danger,
      warning: warning ?? this.warning,
      dangerSurface: dangerSurface ?? this.dangerSurface,
      warningSurface: warningSurface ?? this.warningSurface,
      accentSurface: accentSurface ?? this.accentSurface,
      onDanger: onDanger ?? this.onDanger,
      selectedSurface: selectedSurface ?? this.selectedSurface,
      navIndicator: navIndicator ?? this.navIndicator,
    );
  }

  @override
  DestiladorThemeColors lerp(
    covariant ThemeExtension<DestiladorThemeColors>? other,
    double t,
  ) {
    if (other is! DestiladorThemeColors) return this;
    return DestiladorThemeColors(
      bg: Color.lerp(bg, other.bg, t) ?? bg,
      surface: Color.lerp(surface, other.surface, t) ?? surface,
      surfaceLow: Color.lerp(surfaceLow, other.surfaceLow, t) ?? surfaceLow,
      surfaceHigh: Color.lerp(surfaceHigh, other.surfaceHigh, t) ?? surfaceHigh,
      border: Color.lerp(border, other.border, t) ?? border,
      divider: Color.lerp(divider, other.divider, t) ?? divider,
      text: Color.lerp(text, other.text, t) ?? text,
      textSecondary:
          Color.lerp(textSecondary, other.textSecondary, t) ?? textSecondary,
      action: Color.lerp(action, other.action, t) ?? action,
      onAction: Color.lerp(onAction, other.onAction, t) ?? onAction,
      focusRing: Color.lerp(focusRing, other.focusRing, t) ?? focusRing,
      focusHalo: Color.lerp(focusHalo, other.focusHalo, t) ?? focusHalo,
      danger: Color.lerp(danger, other.danger, t) ?? danger,
      warning: Color.lerp(warning, other.warning, t) ?? warning,
      dangerSurface:
          Color.lerp(dangerSurface, other.dangerSurface, t) ?? dangerSurface,
      warningSurface:
          Color.lerp(warningSurface, other.warningSurface, t) ?? warningSurface,
      accentSurface:
          Color.lerp(accentSurface, other.accentSurface, t) ?? accentSurface,
      onDanger: Color.lerp(onDanger, other.onDanger, t) ?? onDanger,
      selectedSurface:
          Color.lerp(selectedSurface, other.selectedSurface, t) ??
          selectedSurface,
      navIndicator:
          Color.lerp(navIndicator, other.navIndicator, t) ?? navIndicator,
    );
  }
}

/// Decora um controle ou linha de lista com o anel de foco quente (`focusRing`)
/// e halo interno de 2 px (`focusHalo`) quando [focused] está ativo.
class DestiladorFocusRing extends StatelessWidget {
  const DestiladorFocusRing({
    super.key,
    required this.focused,
    required this.child,
    this.borderRadius = DestiladorTokens.radiusSm,
  });

  final bool focused;
  final Widget child;
  final double borderRadius;

  @override
  Widget build(BuildContext context) {
    final palette = DestiladorThemeColors.of(context);
    if (!focused) return child;
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(borderRadius + 2),
        border: Border.all(
          color: palette.focusRing,
          width: DestiladorTokens.focusRingWidth,
        ),
        boxShadow: <BoxShadow>[
          BoxShadow(
            color: palette.focusHalo,
            spreadRadius: DestiladorTokens.focusHaloWidth,
            blurRadius: 0,
          ),
        ],
      ),
      child: Padding(
        padding: const EdgeInsets.all(DestiladorTokens.focusHaloWidth),
        child: child,
      ),
    );
  }
}

/// Constrói o tema escuro editorial padrão do Destilador.
ThemeData buildDestiladorTheme() =>
    _buildThemeFromPalette(DestiladorThemeColors.dark, Brightness.dark);

/// Constrói o tema claro editorial WCAG 2.1 AA do Destilador.
ThemeData buildDestiladorLightTheme() =>
    _buildThemeFromPalette(DestiladorThemeColors.light, Brightness.light);

/// Constrói o tema escuro de alto contraste do Destilador.
ThemeData buildDestiladorHighContrastDarkTheme() => _buildThemeFromPalette(
  DestiladorThemeColors.highContrastDark,
  Brightness.dark,
  highContrast: true,
);

/// Constrói o tema claro de alto contraste do Destilador.
ThemeData buildDestiladorHighContrastLightTheme() => _buildThemeFromPalette(
  DestiladorThemeColors.highContrastLight,
  Brightness.light,
  highContrast: true,
);

ThemeData _buildThemeFromPalette(
  DestiladorThemeColors palette,
  Brightness brightness, {
  bool highContrast = false,
}) {
  final colorScheme = brightness == Brightness.dark
      ? ColorScheme.dark(
          primary: palette.action,
          onPrimary: palette.onAction,
          secondary: palette.focusRing,
          onSecondary: palette.focusHalo,
          error: palette.danger,
          onError: palette.bg,
          surface: palette.surface,
          onSurface: palette.text,
          onSurfaceVariant: palette.textSecondary,
          surfaceContainerLowest: palette.bg,
          surfaceContainerLow: palette.surfaceLow,
          surfaceContainer: palette.surface,
          surfaceContainerHigh: palette.surfaceHigh,
          outline: palette.border,
          outlineVariant: palette.divider,
        )
      : ColorScheme.light(
          primary: palette.action,
          onPrimary: palette.onAction,
          secondary: palette.focusRing,
          onSecondary: palette.focusHalo,
          error: palette.danger,
          onError: palette.onAction,
          surface: palette.surface,
          onSurface: palette.text,
          onSurfaceVariant: palette.textSecondary,
          surfaceContainerLowest: palette.bg,
          surfaceContainerLow: palette.surfaceLow,
          surfaceContainer: palette.surface,
          surfaceContainerHigh: palette.surfaceHigh,
          outline: palette.border,
          outlineVariant: palette.divider,
        );

  final textTheme = TextTheme(
    headlineMedium: TextStyle(
      fontSize: 28,
      height: 1.25,
      fontWeight: FontWeight.w600,
      color: palette.text,
      fontFamilyFallback: const <String>['Georgia', 'serif'],
    ),
    titleLarge: TextStyle(
      fontSize: 20,
      height: 1.3,
      fontWeight: FontWeight.w600,
      color: palette.text,
      fontFamilyFallback: const <String>['Georgia', 'serif'],
    ),
    titleMedium: TextStyle(
      fontSize: 16,
      height: 1.35,
      fontWeight: FontWeight.w600,
      color: palette.text,
    ),
    bodyLarge: TextStyle(
      fontSize: 16,
      height: 1.5,
      fontWeight: FontWeight.w400,
      color: palette.text,
    ),
    bodyMedium: TextStyle(
      fontSize: 14,
      height: 1.45,
      fontWeight: FontWeight.w400,
      color: palette.text,
    ),
    labelLarge: TextStyle(
      fontSize: 14,
      height: 1.2,
      fontWeight: FontWeight.w600,
      color: palette.text,
    ),
    labelMedium: TextStyle(
      fontSize: 12,
      height: 1.3,
      fontWeight: FontWeight.w500,
      color: palette.textSecondary,
    ),
    bodySmall: TextStyle(
      fontSize: 12,
      height: 1.35,
      fontWeight: FontWeight.w400,
      color: palette.textSecondary,
    ),
  );

  final borderWidth = highContrast ? 1.5 : 1.0;
  final shape12 = RoundedRectangleBorder(
    borderRadius: BorderRadius.circular(DestiladorTokens.radiusSm),
  );

  final inputBorder = OutlineInputBorder(
    borderRadius: BorderRadius.circular(DestiladorTokens.radiusSm),
    borderSide: BorderSide(color: palette.border, width: borderWidth),
  );

  WidgetStateProperty<BorderSide?> focusableSide({
    required BorderSide? unfocused,
  }) {
    return WidgetStateProperty.resolveWith<BorderSide?>((states) {
      if (states.contains(WidgetState.focused)) {
        return BorderSide(
          color: palette.focusRing,
          width: DestiladorTokens.focusRingWidth + 0.5,
        );
      }
      return unfocused;
    });
  }

  return ThemeData(
    useMaterial3: true,
    brightness: brightness,
    colorScheme: colorScheme,
    scaffoldBackgroundColor: palette.bg,
    canvasColor: palette.bg,
    focusColor: palette.focusRing.withValues(alpha: 0.22),
    textTheme: textTheme,
    extensions: <ThemeExtension<dynamic>>[palette],
    dividerTheme: DividerThemeData(
      color: palette.divider,
      thickness: 1,
      space: 1,
    ),
    appBarTheme: AppBarTheme(
      backgroundColor: palette.bg,
      foregroundColor: palette.text,
      elevation: 0,
      scrolledUnderElevation: 0,
      surfaceTintColor: Colors.transparent,
    ),
    cardTheme: CardThemeData(
      color: palette.surface,
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(DestiladorTokens.radiusLg),
        side: BorderSide(color: palette.border, width: borderWidth),
      ),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: palette.surface,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(DestiladorTokens.radiusLg),
        side: BorderSide(color: palette.border, width: borderWidth),
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: palette.surface,
      hintStyle: TextStyle(color: palette.textSecondary),
      labelStyle: TextStyle(color: palette.textSecondary),
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
      border: inputBorder,
      enabledBorder: inputBorder,
      focusedBorder: inputBorder.copyWith(
        borderSide: BorderSide(
          color: palette.focusRing,
          width: DestiladorTokens.focusRingWidth,
        ),
      ),
      errorBorder: inputBorder.copyWith(
        borderSide: BorderSide(color: palette.danger, width: borderWidth),
      ),
      focusedErrorBorder: inputBorder.copyWith(
        borderSide: BorderSide(
          color: palette.focusRing,
          width: DestiladorTokens.focusRingWidth,
        ),
      ),
    ),
    elevatedButtonTheme: ElevatedButtonThemeData(
      style: ElevatedButton.styleFrom(
        backgroundColor: palette.action,
        foregroundColor: palette.onAction,
        disabledBackgroundColor: palette.divider,
        disabledForegroundColor: palette.textSecondary,
        minimumSize: const Size(
          DestiladorTokens.minTouchTarget,
          DestiladorTokens.minTouchTarget,
        ),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        shape: shape12,
        elevation: 0,
      ).copyWith(side: focusableSide(unfocused: BorderSide.none)),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: palette.action,
        foregroundColor: palette.onAction,
        disabledBackgroundColor: palette.divider,
        disabledForegroundColor: palette.textSecondary,
        minimumSize: const Size(
          DestiladorTokens.minTouchTarget,
          DestiladorTokens.minTouchTarget,
        ),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        shape: shape12,
      ).copyWith(side: focusableSide(unfocused: BorderSide.none)),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style:
          OutlinedButton.styleFrom(
            foregroundColor: palette.text,
            side: BorderSide(color: palette.border, width: borderWidth),
            minimumSize: const Size(
              DestiladorTokens.minTouchTarget,
              DestiladorTokens.minTouchTarget,
            ),
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            shape: shape12,
          ).copyWith(
            side: focusableSide(
              unfocused: BorderSide(color: palette.border, width: borderWidth),
            ),
          ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        foregroundColor: palette.action,
        minimumSize: const Size(
          DestiladorTokens.minTouchTarget,
          DestiladorTokens.minTouchTarget,
        ),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        shape: shape12,
      ).copyWith(side: focusableSide(unfocused: BorderSide.none)),
    ),
    iconButtonTheme: IconButtonThemeData(
      style: IconButton.styleFrom(
        foregroundColor: palette.text,
        minimumSize: const Size(
          DestiladorTokens.minTouchTarget,
          DestiladorTokens.minTouchTarget,
        ),
        shape: shape12,
      ).copyWith(side: focusableSide(unfocused: BorderSide.none)),
    ),
    chipTheme: ChipThemeData(
      backgroundColor: palette.surface,
      selectedColor: palette.selectedSurface,
      disabledColor: palette.bg,
      labelStyle: TextStyle(color: palette.text, fontSize: 12),
      secondaryLabelStyle: TextStyle(
        color: palette.action,
        fontSize: 12,
        fontWeight: FontWeight.w600,
      ),
      side: WidgetStateBorderSide.resolveWith((states) {
        if (states.contains(WidgetState.focused)) {
          return BorderSide(
            color: palette.focusRing,
            width: DestiladorTokens.focusRingWidth,
          );
        }
        return BorderSide(color: palette.border, width: borderWidth);
      }),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(DestiladorTokens.radiusSm),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
    ),
    checkboxTheme: CheckboxThemeData(
      side: BorderSide(color: palette.border, width: 1.5),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4)),
      fillColor: WidgetStateProperty.resolveWith<Color>((states) {
        if (states.contains(WidgetState.selected)) {
          return palette.action;
        }
        return Colors.transparent;
      }),
      checkColor: WidgetStateProperty.all<Color>(palette.onAction),
    ),
    listTileTheme: ListTileThemeData(
      shape: shape12,
      selectedTileColor: palette.selectedSurface,
      iconColor: palette.textSecondary,
      textColor: palette.text,
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: palette.surface,
      indicatorColor: palette.navIndicator,
      surfaceTintColor: Colors.transparent,
      labelTextStyle: WidgetStateProperty.resolveWith<TextStyle>((states) {
        final selected = states.contains(WidgetState.selected);
        return TextStyle(
          fontSize: 12,
          fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
          color: selected ? palette.action : palette.textSecondary,
        );
      }),
      iconTheme: WidgetStateProperty.resolveWith<IconThemeData>((states) {
        final selected = states.contains(WidgetState.selected);
        return IconThemeData(
          color: selected ? palette.action : palette.textSecondary,
        );
      }),
    ),
    navigationRailTheme: NavigationRailThemeData(
      backgroundColor: palette.bg,
      indicatorColor: palette.navIndicator,
      selectedIconTheme: IconThemeData(color: palette.action),
      unselectedIconTheme: IconThemeData(color: palette.textSecondary),
      selectedLabelTextStyle: TextStyle(
        color: palette.action,
        fontSize: 13,
        fontWeight: FontWeight.w600,
      ),
      unselectedLabelTextStyle: TextStyle(
        color: palette.textSecondary,
        fontSize: 13,
        fontWeight: FontWeight.w500,
      ),
    ),
    snackBarTheme: SnackBarThemeData(
      backgroundColor: palette.surface,
      contentTextStyle: TextStyle(color: palette.text),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(DestiladorTokens.radiusSm),
        side: BorderSide(color: palette.border, width: borderWidth),
      ),
      behavior: SnackBarBehavior.floating,
    ),
  );
}
