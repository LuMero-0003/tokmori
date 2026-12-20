import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tokmori_core/tokmori_core.dart';

import '../app_state.dart';
import '../opencode_state.dart';
import '../settings.dart';
import '../shared/diagnostics.dart';
import '../shared/provider_meta.dart';
import '../shared/theme.dart';

/// The body of Settings' "진단" section (review A8): per enabled provider
/// where its values come from, the latest success and attempt, the
/// failure and the next try; and a button that copies the same with the
/// recent collections as text. Rebuilt on each collection and each
/// minute tick; nothing is written anywhere.
class DiagnosticsSection extends ConsumerStatefulWidget {
  const DiagnosticsSection({super.key});

  @override
  ConsumerState<DiagnosticsSection> createState() => _DiagnosticsSectionState();
}

class _DiagnosticsSectionState extends ConsumerState<DiagnosticsSection> {
  Timer? _copiedReset;
  bool _copied = false;

  @override
  void dispose() {
    _copiedReset?.cancel();
    super.dispose();
  }

  Future<void> _copy(String text) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    _copiedReset?.cancel();
    setState(() => _copied = true);
    _copiedReset = Timer(const Duration(seconds: 2), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(snapshotsProvider);
    // The 30 s tick only rebuilds; times are read now, when "next try in"
    // is (and again when copying), so they never point into the past.
    ref.watch(nowProvider);
    final clock = ref.read(clockProvider);
    final now = clock().toUtc();
    final poller = ref.watch(pollerProvider);
    final enabled = ref.watch(settingsProvider.select((s) => s.enabled));
    final providers = [
      for (final id in ProviderId.values)
        if (enabled.contains(id)) id,
    ];
    final palette = TokPalette.of(context);
    final muted = TextStyle(
      fontSize: 13,
      height: 18 / 13,
      fontWeight: FontWeight.w500,
      color: palette.mutedText,
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (providers.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Text('켜진 서비스가 없어요', style: muted),
          ),
        for (final id in providers)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  providerName(id),
                  style: const TextStyle(
                    fontSize: 14,
                    height: 20 / 14,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                for (final line in diagnosticsLines(
                  id,
                  poller.diagnostics(id),
                  now,
                ))
                  SelectableText(line, style: muted),
              ],
            ),
          ),
        Padding(
          padding: const EdgeInsets.only(top: 4, bottom: 4),
          child: Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton.icon(
              onPressed: () => _copy(
                diagnosticsText(
                  version: ref.read(userAgentProvider),
                  providers: providers,
                  diagnostics: poller.diagnostics,
                  events: poller.events,
                  now: clock().toUtc(),
                ),
              ),
              icon: Icon(
                _copied ? Icons.check_rounded : Icons.copy_rounded,
                size: 18,
              ),
              label: Text(_copied ? '복사했어요' : '진단 정보 복사'),
            ),
          ),
        ),
      ],
    );
  }
}
