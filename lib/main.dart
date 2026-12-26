import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'app.dart';
import 'platform/app_bootstrap.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(
    MultiProvider(
      providers: buildAppProviders(),
      child: const KaraokeApp(),
    ),
  );
}
