import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'desktop/dashboard_page.dart';
import 'shared/theme.dart';

void main() {
  runApp(const ProviderScope(child: TokmoriApp()));
}

class TokmoriApp extends StatelessWidget {
  const TokmoriApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: '토큰모리',
      debugShowCheckedModeBanner: false,
      theme: tokTheme(Brightness.light),
      darkTheme: tokTheme(Brightness.dark),
      themeMode: ThemeMode.system,
      home: const DashboardPage(),
    );
  }
}
