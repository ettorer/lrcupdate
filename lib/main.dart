import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';

import 'app_theme.dart';
import 'lyrics_page.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();
  runApp(const SyncedLyricsApp());
}

class SyncedLyricsApp extends StatelessWidget {
  const SyncedLyricsApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Synced Lyrics',
      debugShowCheckedModeBanner: false,
      theme: buildAppTheme(),
      home: const LyricsPage(),
    );
  }
}
