import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

abstract final class C {
  static const bg = Color(0xFF04050D);
  static const surface = Color(0xFF0C0F20);
  static const line = Color(0xFF20264A);
  static const text = Color(0xFFE9ECFF);
  static const dim = Color(0xFF959CC6);
  static const accent = Color(0xFF8EA2FF);
  static const violet = Color(0xFFB08CFF);
  static const danger = Color(0xFFFF8FA3);
  static const ok = Color(0xFF7FE3C4);
}

/// Las pruebas lo desactivan: google_fonts descarga la tipografía la primera vez.
bool brandFont = true;

/// Tipografía de marca. Cada peso es un archivo distinto, por eso los titulares la piden explícitamente.
TextStyle outfit({double? size, FontWeight? weight, Color? color, double? spacing, double? height, List<Shadow>? shadows}) {
  final s = TextStyle(
      fontSize: size, fontWeight: weight, color: color, letterSpacing: spacing, height: height, shadows: shadows);
  return brandFont ? GoogleFonts.outfit(textStyle: s) : s;
}

/// Espera a la tipografía para que el nombre no cambie de forma a mitad de la animación de inicio.
Future<void> loadFonts() async {
  if (!brandFont) return;
  for (final w in const [FontWeight.w200, FontWeight.w300, FontWeight.w400, FontWeight.w500, FontWeight.w600]) {
    outfit(weight: w);
  }
  await GoogleFonts.pendingFonts().timeout(const Duration(seconds: 2));
}

ThemeData orvianTheme() {
  final base = ThemeData(
    useMaterial3: true,
    brightness: Brightness.dark,
    scaffoldBackgroundColor: C.bg,
    colorScheme: const ColorScheme.dark(
      primary: C.accent, onPrimary: C.bg, secondary: C.violet, surface: C.surface, onSurface: C.text, error: C.danger,
      outline: C.line, onSurfaceVariant: C.dim,
    ),
  );
  final round = RoundedRectangleBorder(borderRadius: BorderRadius.circular(16));
  OutlineInputBorder border(Color c) =>
      OutlineInputBorder(borderRadius: BorderRadius.circular(16), borderSide: BorderSide(color: c));
  return base.copyWith(
    textTheme: base.textTheme.apply(fontFamily: outfit().fontFamily, bodyColor: C.text, displayColor: C.text),
    appBarTheme: AppBarTheme(
      backgroundColor: Colors.transparent, elevation: 0, scrolledUnderElevation: 0, centerTitle: true,
      titleTextStyle: outfit(size: 17, color: C.text),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        minimumSize: const Size.fromHeight(54), shape: round,
        textStyle: outfit(size: 16, weight: FontWeight.w500),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(48, 48), shape: round, foregroundColor: C.text, side: const BorderSide(color: C.line),
        textStyle: outfit(size: 15),
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true, fillColor: C.surface, hintStyle: const TextStyle(color: C.dim),
      labelStyle: const TextStyle(color: C.dim),
      contentPadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
      border: border(C.line), enabledBorder: border(C.line), focusedBorder: border(C.accent), errorBorder: border(C.danger),
      focusedErrorBorder: border(C.danger),
    ),
    dividerTheme: const DividerThemeData(color: C.line, thickness: .6),
    bottomSheetTheme: const BottomSheetThemeData(
        backgroundColor: C.surface, surfaceTintColor: Colors.transparent, showDragHandle: true),
    dialogTheme: const DialogThemeData(backgroundColor: C.surface, surfaceTintColor: Colors.transparent),
    snackBarTheme: const SnackBarThemeData(
        backgroundColor: C.surface, contentTextStyle: TextStyle(color: C.text), behavior: SnackBarBehavior.floating),
  );
}
