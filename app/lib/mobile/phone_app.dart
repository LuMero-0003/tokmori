import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../shared/clock_state.dart';
import '../shared/theme.dart';
import 'background_job.dart';
import 'home_widget_host.dart';
import 'link_page.dart';
import 'phone_dashboard.dart';
import 'phone_state.dart';
import 'phone_update.dart';

/// Root of the phone app: the link page until it is linked, then the
/// dashboard. It only reads what the PC uploaded.
class TokmoriPhoneApp extends ConsumerStatefulWidget {
  const TokmoriPhoneApp({super.key});

  @override
  ConsumerState<TokmoriPhoneApp> createState() => _TokmoriPhoneAppState();
}

class _TokmoriPhoneAppState extends ConsumerState<TokmoriPhoneApp>
    with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (ref.read(phoneLinkProvider).link != null) {
        unawaited(ref.read(phoneJobProvider).start());
      }
      _updateWidget();
      _refreshIfDue();
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) =>
      ref.read(appVisibleProvider.notifier).setLifecycle(state);

  void _updateWidget() => unawaited(
    ref.read(homeWidgetProvider)(
      ref.read(phoneSyncProvider),
      ref.read(phoneSettingsProvider),
    ),
  );

  void _refreshIfDue() {
    if (!mounted || !ref.read(appVisibleProvider)) return;
    unawaited(ref.read(phoneUpdateProvider.notifier).checkIfDue());
    unawaited(ref.read(phoneLinkProvider.notifier).refreshIfDue());
  }

  @override
  Widget build(BuildContext context) {
    // Back on screen, and with each tick of the clock while there.
    ref.listen(appVisibleProvider, (_, _) => _refreshIfDue());
    ref.listen(nowProvider, (_, _) => _refreshIfDue());
    ref.listen(phoneLinkProvider, (_, s) {
      if (!s.busy) _updateWidget();
    });
    ref.listen(phoneLinkProvider.select((s) => s.link != null), (_, linked) {
      final job = ref.read(phoneJobProvider);
      unawaited(linked ? job.start() : job.stop());
    });
    // Not before they are saved: the widget reads one of them itself.
    ref.listen(phoneSettingsProvider, (_, _) async {
      await ref.read(phoneSettingsProvider.notifier).saved;
      if (mounted) _updateWidget();
    });
    final linked = ref.watch(phoneLinkProvider.select((s) => s.link != null));
    return MaterialApp(
      title: '토큰모리',
      debugShowCheckedModeBanner: false,
      theme: tokTheme(Brightness.light),
      darkTheme: tokTheme(Brightness.dark),
      themeMode: ref.watch(phoneSettingsProvider.select((s) => s.themeMode)),
      themeAnimationDuration: Duration.zero,
      builder: (context, child) => AnnotatedRegion<SystemUiOverlayStyle>(
        value: Theme.of(context).brightness == Brightness.dark
            ? SystemUiOverlayStyle.light
            : SystemUiOverlayStyle.dark,
        child: child!,
      ),
      home: linked ? const PhoneDashboard() : const PhoneLinkPage(),
    );
  }
}
