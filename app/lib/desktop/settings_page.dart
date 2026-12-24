import 'dart:io';

import 'package:flutter/foundation.dart' show SynchronousFuture;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tokmori_core/tokmori_core.dart';

import '../app_state.dart';
import '../settings.dart';
import 'deepseek_ui.dart';
import 'diagnostics_section.dart';
import 'mobile_link_section.dart';
import 'opencode_ui.dart';
import 'secret_store.dart';
import '../shared/fold_section.dart';
import '../shared/choice_bar.dart';
import '../shared/motion.dart';
import '../shared/provider_meta.dart';
import '../shared/theme.dart';
import '../opencode_state.dart';
import '../stats_state.dart';

const thresholdChoices = [50, 60, 70, 80, 90, 95, 100];

/// The app bar's back button, its tooltip naming the Esc shortcut; none
/// on a page that cannot go back.
Widget? escBackButton(BuildContext context) =>
    ModalRoute.of(context)?.impliesAppBarDismissal ?? false
    ? Localizations.override(
        context: context,
        delegates: const [_EscBackDelegate()],
        child: const BackButton(),
      )
    : null;

class _EscBackLocalizations extends DefaultMaterialLocalizations {
  const _EscBackLocalizations();
  @override
  String get backButtonTooltip => '뒤로 (Esc)';
}

class _EscBackDelegate extends LocalizationsDelegate<MaterialLocalizations> {
  const _EscBackDelegate();
  @override
  bool isSupported(Locale locale) => true;
  @override
  Future<MaterialLocalizations> load(Locale locale) =>
      SynchronousFuture(const _EscBackLocalizations());
  @override
  bool shouldReload(_EscBackDelegate old) => false;
}

/// The settings page slides in 16 px from the right and fades in; on the way
/// back it moves 12 px right and fades out. The page behind stays still.
/// Esc goes back. Reduced motion pushes and pops at once.
Route<void> settingsRoute({
  required WidgetBuilder builder,
  bool reduced = false,
}) => PageRouteBuilder<void>(
  transitionDuration: reduced ? Duration.zero : Motion.change,
  reverseTransitionDuration: reduced ? Duration.zero : Motion.base,
  pageBuilder: (context, _, _) => CallbackShortcuts(
    bindings: {
      const SingleActivator(
        LogicalKeyboardKey.escape,
        includeRepeats: false,
      ): () => Navigator.of(context)
          .maybePop(),
    },
    child: FocusScope(autofocus: true, child: builder(context)),
  ),
  transitionsBuilder: (context, animation, _, child) {
    final curved = CurvedAnimation(
      parent: animation,
      curve: Motion.enter,
      reverseCurve: Motion.exit,
    );
    return AnimatedBuilder(
      animation: curved,
      child: child,
      builder: (context, child) {
        final back = animation.status == AnimationStatus.reverse;
        final dx = (back ? 12.0 : 16.0) * (1 - curved.value);
        return Opacity(
          opacity: curved.value.clamp(0.0, 1.0),
          child: Transform.translate(offset: Offset(dx, 0), child: child),
        );
      },
    );
  },
);

/// Every [Settings] field. Changes are saved immediately; the app root
/// applies them (poll interval, providers, autostart, pin, theme).
class SettingsPage extends ConsumerWidget {
  const SettingsPage({
    super.key,
    this.onSwitchToWidget,
    this.onResetPlaces,
    this.extra,
  });

  final VoidCallback? onSwitchToWidget;

  /// "창 위치 초기화" through the window controller, so that places still
  /// being written are dropped too; without one the settings are cleared
  /// directly.
  final VoidCallback? onResetPlaces;

  /// Extra section at the bottom (update status, version).
  final Widget? extra;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(settingsProvider);
    final notifier = ref.read(settingsProvider.notifier);
    void change(Settings Function(Settings) f) => notifier.update(f);
    final palette = TokPalette.of(context);

    final titleStyle = TextStyle(
      fontSize: 14,
      height: 20 / 14,
      fontWeight: FontWeight.w700,
      color: palette.mutedText,
    );

    Widget card(Widget child) => Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: palette.card,
          borderRadius: BorderRadius.circular(16),
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: child,
        ),
      ),
    );

    Widget section(String title, List<Widget> children) => card(
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(title, style: titleStyle),
          const SizedBox(height: 6),
          ...children,
        ],
      ),
    );

    const labelStyle = TextStyle(
      fontSize: 14,
      height: 20 / 14,
      fontWeight: FontWeight.w600,
    );

    // The control moves under the label when both do not fit on one line.
    Widget row(String label, Widget control) => ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 44),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          runSpacing: 4,
          children: [
            Padding(
              padding: const EdgeInsets.only(right: 12),
              child: Text(label, style: labelStyle),
            ),
            control,
          ],
        ),
      ),
    );

    // The whole row is one click and focus target.
    Widget toggle(String label, bool value, ValueChanged<bool> onChanged) =>
        MergeSemantics(
          child: InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: () => onChanged(!value),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 44),
              child: Row(
                children: [
                  Expanded(child: Text(label, style: labelStyle)),
                  ExcludeFocus(
                    child: Switch(value: value, onChanged: onChanged),
                  ),
                ],
              ),
            ),
          ),
        );

    return Scaffold(
      appBar: AppBar(
        leading: escBackButton(context),
        title: Text(
          '설정',
          style: TextStyle(
            fontSize: 22,
            height: 28 / 22,
            fontWeight: FontWeight.w800,
            color: palette.text,
          ),
        ),
        backgroundColor: palette.background,
        surfaceTintColor: Colors.transparent,
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 20),
        children: [
          section('갱신', [
            row(
              '갱신 주기',
              ChoiceBar<int>(
                choices: [for (final m in allowedPollMinutes) (m, '$m분')],
                value: s.pollMinutes,
                onChanged: (v) => change((s) => s.copyWith(pollMinutes: v)),
              ),
            ),
            row(
              '표시 방식',
              ChoiceBar<bool>(
                choices: const [(false, '사용한 양'), (true, '남은 양')],
                value: s.showRemaining,
                onChanged: (v) => change((s) => s.copyWith(showRemaining: v)),
              ),
            ),
          ]),
          section('서비스', [
            for (final id in ProviderId.values)
              _ServiceRow(
                provider: id,
                on: s.enabled.contains(id),
                onChanged: (on) {
                  if (id == ProviderId.deepseek) {
                    on ? turnDeepSeekOn(context, ref) : turnDeepSeekOff(ref);
                    return;
                  }
                  change((s) {
                    final next = {...s.enabled};
                    on ? next.add(id) : next.remove(id);
                    return s.copyWith(enabled: next);
                  });
                },
              ),
          ]),
          section('알림', [
            toggle(
              '한도 알림',
              s.notifications,
              (v) => change((s) => s.copyWith(notifications: v)),
            ),
            const SizedBox(height: 4),
            Text(
              '알림 기준',
              style: TextStyle(fontSize: 13, color: palette.mutedText),
            ),
            const SizedBox(height: 4),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final t in thresholdChoices)
                  FilterChip(
                    label: Text('$t%'),
                    selected: s.thresholds.contains(t),
                    onSelected: (on) => change((s) {
                      final next = {...s.thresholds};
                      on ? next.add(t) : next.remove(t);
                      if (next.isEmpty) return s;
                      return s.copyWith(thresholds: next.toList()..sort());
                    }),
                  ),
              ],
            ),
            const SizedBox(height: 6),
          ]),
          section('화면', [
            row(
              '테마',
              ChoiceBar<ThemeMode>(
                choices: const [
                  (ThemeMode.system, '시스템'),
                  (ThemeMode.light, '라이트'),
                  (ThemeMode.dark, '다크'),
                ],
                value: s.themeMode,
                onChanged: (v) => change((s) => s.copyWith(themeMode: v)),
              ),
            ),
            toggle(
              '모리 보이기',
              s.showMori,
              (v) => change((s) => s.copyWith(showMori: v)),
            ),
            toggle(
              '대시보드를 닫으면 위젯으로 전환',
              s.closeToWidget,
              (v) => change((s) => s.copyWith(closeToWidget: v)),
            ),
          ]),
          section('위젯', [
            row(
              '고정 방식',
              ChoiceBar<WidgetPin>(
                choices: const [
                  (WidgetPin.desktop, '바탕화면에 붙이기'),
                  (WidgetPin.alwaysOnTop, '항상 위'),
                ],
                value: s.widgetPin,
                onChanged: (v) => change((s) => s.copyWith(widgetPin: v)),
              ),
            ),
            toggle(
              '가장자리에 붙이기',
              s.snapEdges,
              (v) => change((s) => s.copyWith(snapEdges: v)),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Wrap(
                spacing: 8,
                children: [
                  if (onSwitchToWidget != null)
                    OutlinedButton(
                      onPressed: onSwitchToWidget,
                      child: const Text('위젯 모드로 전환'),
                    ),
                  OutlinedButton(
                    onPressed: s.bounds.isEmpty && s.layoutBounds.isEmpty
                        ? null
                        : onResetPlaces ??
                              () => change(
                                (s) => s.copyWith(
                                  bounds: const {},
                                  layoutBounds: const {},
                                ),
                              ),
                    child: const Text('창 위치 초기화'),
                  ),
                ],
              ),
            ),
          ]),
          section('통계', [
            toggle(
              '사용량 통계',
              s.statsEnabled,
              (v) => change((s) => s.copyWith(statsEnabled: v)),
            ),
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Text(
                '사용률을 기록하고, 통계 화면을 여는 동안 이 PC의 Claude Code·Codex 기록에서 토큰 양만 읽어요.',
                style: TextStyle(fontSize: 13, color: palette.mutedText),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Align(
                alignment: Alignment.centerLeft,
                child: OutlinedButton(
                  onPressed: () => confirmClearStats(context, ref),
                  child: const Text('통계 기록 지우기'),
                ),
              ),
            ),
          ]),
          section('시스템', [
            toggle(
              'Windows 시작 시 자동 실행',
              s.launchAtStartup,
              (v) => change((s) => s.copyWith(launchAtStartup: v)),
            ),
            // Only with auto-start: a launch at sign-in opens the widget.
            AnimatedSize(
              duration: Motion.of(context, Motion.base),
              curve: Motion.blend,
              alignment: Alignment.topCenter,
              child: s.launchAtStartup
                  ? Padding(
                      padding: const EdgeInsets.only(left: 20),
                      child: toggle(
                        '위젯으로 실행하기',
                        s.launchWidgetAtStartup,
                        (v) =>
                            change((s) => s.copyWith(launchWidgetAtStartup: v)),
                      ),
                    )
                  : const SizedBox(width: double.infinity),
            ),
            row(
              '업데이트',
              ChoiceBar<UpdatePolicy>(
                choices: const [
                  (UpdatePolicy.auto, '자동 설치'),
                  (UpdatePolicy.notifyOnly, '알림만'),
                ],
                value: s.updatePolicy,
                onChanged: (v) => change((s) => s.copyWith(updatePolicy: v)),
              ),
            ),
            ?extra,
          ]),
          // Both folded by default; while folded nothing of them is built.
          card(
            FoldSection(
              title: '모바일 연결',
              titleStyle: titleStyle,
              expanded: s.mobileLinkExpanded,
              onChanged: (v) =>
                  change((s) => s.copyWith(mobileLinkExpanded: v)),
              builder: (_) => const MobileLinkSection(),
            ),
          ),
          card(
            FoldSection(
              title: '진단',
              titleStyle: titleStyle,
              expanded: s.diagnosticsExpanded,
              onChanged: (v) =>
                  change((s) => s.copyWith(diagnosticsExpanded: v)),
              builder: (_) => const DiagnosticsSection(),
            ),
          ),
        ],
      ),
    );
  }
}

/// Asks, then removes the statistics files (the logs of the tools are
/// never touched).
Future<void> confirmClearStats(BuildContext context, WidgetRef ref) async {
  final ok = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('통계 기록을 지울까요?'),
      content: const Text(
        '모아 둔 사용률 기록과 토큰 집계를 지워요. 되돌릴 수 없어요.\n'
        'Claude Code·Codex의 기록 파일은 그대로 두고, 토큰 집계는 다음에 통계를 열 때 다시 읽어요.',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('취소'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(true),
          child: const Text('지우기'),
        ),
      ],
    ),
  );
  if (ok != true || !context.mounted) return;
  final messenger = ScaffoldMessenger.maybeOf(context);
  try {
    await ref.read(statsProvider.notifier).clear();
    messenger?.showSnackBar(const SnackBar(content: Text('통계 기록을 지웠어요')));
  } on FileSystemException catch (e) {
    stderr.writeln('stats: clear failed (${e.osError?.message})');
    messenger?.showSnackBar(
      const SnackBar(content: Text('일부 파일을 지우지 못했어요. 잠시 뒤 다시 시도해 주세요')),
    );
  }
}

/// The connection status under a service's name in settings.
String connectionLabel(
  ProviderId id,
  ProviderSnapshot? snap, {
  bool on = true,
  DeepSeekHint hint = DeepSeekHint.none,
  SavedKey saved = SavedKey.none,
}) {
  if (id == ProviderId.opencodeGo) return _openCodeLabel(snap, on, saved);
  if (id == ProviderId.deepseek && !on) {
    // Never fetched while off: only whether a setup exists is known.
    return switch (hint) {
      DeepSeekHint.found => '연결할 수 있어요',
      DeepSeekHint.declined => '설정 파일이 복잡해 읽지 않았어요',
      DeepSeekHint.none => '설정을 찾지 못했어요',
    };
  }
  if (snap == null) return '확인하고 있어요';
  return switch (snap.status) {
    SnapshotStatus.ok => '연결됨',
    SnapshotStatus.stale when snap.hasValues => '연결됨 · 이전 값',
    SnapshotStatus.notInstalled => '설치가 필요해요',
    SnapshotStatus.needsLogin
        when id == ProviderId.deepseek &&
            snap.message == deepSeekDeclinedMessage =>
      '설정 파일이 복잡해 읽지 않았어요',
    SnapshotStatus.needsLogin when id == ProviderId.deepseek => '키를 찾지 못했어요',
    SnapshotStatus.needsLogin => '로그인이 필요해요',
    SnapshotStatus.rejected => '키가 거절됐어요',
    SnapshotStatus.stale || SnapshotStatus.error => '확인하지 못했어요',
  };
}

/// OpenCode Go is never asked while off: only whether a key is saved.
String _openCodeLabel(ProviderSnapshot? snap, bool on, SavedKey saved) {
  if (!on) {
    return switch (saved) {
      SavedKey.none => '개인 키를 입력하면 연결돼요',
      SavedKey.saved => '키가 저장돼 있어요',
      SavedKey.unreadable => openCodeGoReenterMessage,
    };
  }
  if (snap == null) return '확인하고 있어요';
  return switch (snap.status) {
    SnapshotStatus.ok => '연결됨',
    SnapshotStatus.stale when snap.hasValues => '연결됨 · 이전 값',
    SnapshotStatus.needsLogin => switch (snap.message) {
      openCodeGoReenterMessage => openCodeGoReenterMessage,
      openCodeGoNotSubscribedMessage => openCodeGoNotSubscribedMessage,
      _ => openCodeGoNoKeyMessage,
    },
    SnapshotStatus.rejected => openCodeGoRejectedMessage,
    SnapshotStatus.stale => openCodeGoRetryMessage,
    SnapshotStatus.error || SnapshotStatus.notInstalled => '확인하지 못했어요',
  };
}

class _ServiceRow extends ConsumerWidget {
  const _ServiceRow({
    required this.provider,
    required this.on,
    required this.onChanged,
  });

  final ProviderId provider;
  final bool on;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final palette = TokPalette.of(context);
    final balance = isBalanceProvider(provider);
    final openCode = provider == ProviderId.opencodeGo;
    final live = ref.watch(snapshotsProvider).value?[provider];
    // A service that is off is asked once while settings are open; one
    // that is on waits for the poller (no second collection). DeepSeek
    // never: its key is read only with consent.
    final snap =
        live ??
        (on || balance
            ? null
            : ref.watch(connectionProbeProvider(provider)).value);
    final label = connectionLabel(
      provider,
      on || !balance ? snap : null,
      on: on,
      hint: balance
          ? ref.watch(deepSeekHintProvider).value ?? DeepSeekHint.none
          : DeepSeekHint.none,
      saved: openCode ? ref.watch(openCodeKeyProvider).saved : SavedKey.none,
    );
    final small = TextStyle(
      fontSize: 12,
      height: 16 / 12,
      fontWeight: FontWeight.w600,
      color: palette.mutedText,
    );
    return MergeSemantics(
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: () => onChanged(!on),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 52),
          child: Row(
            children: [
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          ProviderIcon(provider, size: providerIconTitle),
                          const SizedBox(width: 6),
                          Text(
                            providerName(provider),
                            style: const TextStyle(
                              fontSize: 14,
                              height: 20 / 14,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          if (isExperimentalProvider(provider)) ...[
                            const SizedBox(width: 6),
                            ExperimentalChip(
                              style: small,
                              border: palette.divider,
                            ),
                          ],
                        ],
                      ),
                      Text(
                        balance && on ? '$label · 잔액만 보여요' : label,
                        style: small,
                      ),
                      if (openCode && on) Text(openCodeOnNote, style: small),
                      if (openCode) const OpenCodeKeyButtons(),
                    ],
                  ),
                ),
              ),
              ExcludeFocus(
                child: Switch(
                  key: ValueKey('switch-${provider.name}'),
                  value: on,
                  onChanged: onChanged,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
