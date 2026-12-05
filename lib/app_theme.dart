import 'package:flutter/material.dart';

abstract final class AppColors {
  static const background = Color(0xFF101114);
  static const panel = Color(0xFF1A1C22);
  static const line = Color(0xFF2C303A);
  static const text = Color(0xFFF3EFE6);
  static const muted = Color(0xFF9A958C);
  static const amber = Color(0xFFE6A23C);
  static const blue = Color(0xFF7EAEFF);
  static const green = Color(0xFF7DCEA0);
}

ThemeData buildAppTheme() {
  const scheme = ColorScheme.dark(
    surface: AppColors.background,
    primary: AppColors.amber,
    onPrimary: Color(0xFF1C1408),
    secondary: AppColors.blue,
    onSecondary: Color(0xFF101114),
    onSurface: AppColors.text,
  );

  return ThemeData(
    useMaterial3: true,
    brightness: Brightness.dark,
    colorScheme: scheme,
    scaffoldBackgroundColor: AppColors.background,
    fontFamily: 'Segoe UI',
    visualDensity: VisualDensity.adaptivePlatformDensity,
    appBarTheme: const AppBarTheme(
      backgroundColor: AppColors.background,
      foregroundColor: AppColors.text,
      elevation: 0,
      scrolledUnderElevation: 0,
    ),
    dialogTheme: const DialogThemeData(backgroundColor: AppColors.panel),
    snackBarTheme: const SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: AppColors.panel,
      contentTextStyle: TextStyle(color: AppColors.text, fontSize: 14),
    ),
    sliderTheme: const SliderThemeData(
      activeTrackColor: AppColors.amber,
      inactiveTrackColor: AppColors.line,
      thumbColor: AppColors.amber,
      overlayColor: Color(0x33E6A23C),
      trackHeight: 3,
    ),
    tooltipTheme: const TooltipThemeData(
      waitDuration: Duration(milliseconds: 450),
    ),
  );
}
