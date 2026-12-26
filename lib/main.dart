import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'ui.dart';

const _bg = Color(0xFF0C0D11);
const _panel = Color(0xFF14151A);
const _ink = Color(0xFFF3F3F8);
const _muted = Color(0xFF9499AB);
const _mint = Color(0xFF6BE7B2);

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  SystemChrome.setSystemUIOverlayStyle(
    const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: Brightness.light,
      systemNavigationBarColor: _panel,
      systemNavigationBarIconBrightness: Brightness.light,
    ),
  );
  ErrorWidget.builder = (details) => const Material(
    color: _bg,
    child: Center(
      child: Padding(
        padding: EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.shield_outlined, color: _mint, size: 34),
            SizedBox(height: 15),
            Text(
              'This view hit an unexpected problem.',
              textAlign: TextAlign.center,
              style: TextStyle(
                color: _ink,
                fontSize: 18,
                fontWeight: FontWeight.w700,
              ),
            ),
            SizedBox(height: 10),
            Text(
              'Your saved stories are safe. Close this view and try again.',
              textAlign: TextAlign.center,
              style: TextStyle(color: _muted, fontSize: 13),
            ),
          ],
        ),
      ),
    ),
  );
  runZonedGuarded(() => runApp(const VamjokeApp()), (error, stack) {
    debugPrint('Vamjoke recovered: $error');
  });
}
