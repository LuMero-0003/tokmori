import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tokmori_core/tokmori_core.dart';

import '../shared/clock_state.dart';
import '../shared/motion.dart';
import '../shared/provider_card.dart';
import '../shared/provider_meta.dart';
import '../shared/refresh_glyph.dart';
import '../shared/theme.dart';
import 'phone_copy.dart';
import 'phone_settings_page.dart';
import 'phone_state.dart';

/// The services' cards in one column, as the PC last uploaded them.
class PhoneDashboard extends ConsumerWidget {
  const PhoneDashboard({super.key});

  static const _ring = 148.0;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final link = ref.watch(phoneLinkProvider);
    final notifier = ref.read(phoneLinkProvider.notifier);
    final showRemaining = ref.watch(
      phoneSettingsProvider.select((s) => s.showRemaining),
    );
    final now = ref.watch(nowProvider).toUtc();
    final payload = link.payload;
    final problem = link.problem;
    final gone = problem == PhoneProblem.gone;

    final children = <Widget>[
      if (gone)
        _Message(
          phoneProblemCopy(PhoneProblem.gone),
          action: '다시 연결하기',
          onAction: () => unawaited(notifier.unlink()),
        )
      else if (payload == null)
        problem == null
            ? const Padding(
                padding: EdgeInsets.only(top: 120),
                child: Center(child: CircularProgressIndicator()),
              )
            : _Message(
                phoneProblemCopy(problem),
                action: '다시 시도',
                onAction: () => unawaited(notifier.refresh()),
              )
      else ...[
        _Updated(uploadedAt: payload.uploadedAt, now: now),
        if (problem != null) _Banner(phoneProblemCopy(problem)),
        if (payload.providers.isEmpty)
          const _Message(
            StatusCopy(
              '보여 줄 서비스가 없어요',
              'PC의 토큰모리 설정에서 서비스를 켜 주세요',
              Icons.inbox_outlined,
            ),
          ),
        for (final (i, e) in payload.providers.entries.indexed)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Opacity(
              key: const ValueKey('phone-cards-dim'),
              opacity: _old(payload.uploadedAt, now) ? 0.6 : 1,
              child: _card(
                phoneSnapshot(e.key, e.value, uploadedAt: payload.uploadedAt),
                now,
                showRemaining: showRemaining,
                index: i,
              ),
            ),
          ),
      ],
    ];

    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            _Header(
              busy: link.busy,
              onRefresh: () => unawaited(notifier.refresh()),
            ),
            Expanded(
              child: RefreshIndicator(
                onRefresh: notifier.refresh,
                child: ListView(
                  physics: const AlwaysScrollableScrollPhysics(),
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
                  children: [
                    for (final c in children)
                      Center(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(
                            maxWidth: maxCardWidth,
                          ),
                          child: c,
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// A [ProviderCard] needs a bounded height: its own content's, whatever
  /// the text size, and at least what fits around the ring.
  Widget _card(
    ProviderSnapshot snap,
    DateTime now, {
    required bool showRemaining,
    required int index,
  }) => ConstrainedBox(
    constraints: const BoxConstraints(minHeight: _ring + 152),
    child: IntrinsicHeight(
      child: ProviderCard(
        key: ValueKey(snap.provider),
        snapshot: snap,
        now: now,
        ringSize: _ring,
        showRemaining: showRemaining,
        fillDelay: Motion.step * index,
        copyOf: phoneStatusCopy,
        resetPassed: phoneResetPassed,
      ),
    ),
  );
}

bool _old(DateTime uploadedAt, DateTime now) =>
    now.difference(uploadedAt) > phoneOldAfter;

class _Header extends StatelessWidget {
  const _Header({required this.busy, required this.onRefresh});

  final bool busy;
  final VoidCallback onRefresh;

  @override
  Widget build(BuildContext context) {
    final palette = TokPalette.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 8, 4),
      child: Row(
        children: [
          Image.asset(
            'assets/app/app_icon.png',
            width: 32,
            height: 32,
            filterQuality: FilterQuality.medium,
            excludeFromSemantics: true,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Text(
                '토큰모리',
                style: TextStyle(
                  fontSize: 24,
                  height: 32 / 24,
                  fontWeight: FontWeight.w800,
                  color: palette.text,
                ),
              ),
            ),
          ),
          IconButton(
            tooltip: busy ? '갱신 중' : '새로고침',
            constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
            onPressed: onRefresh,
            icon: RefreshGlyph(busy: busy, color: palette.text),
          ),
          IconButton(
            tooltip: '설정',
            constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => const PhoneSettingsPage(),
              ),
            ),
            icon: Icon(Icons.settings_outlined, color: palette.text),
          ),
        ],
      ),
    );
  }
}

/// "3분 전 갱신": when the PC uploaded, not when the phone asked.
class _Updated extends StatelessWidget {
  const _Updated({required this.uploadedAt, required this.now});

  final DateTime uploadedAt;
  final DateTime now;

  @override
  Widget build(BuildContext context) {
    final palette = TokPalette.of(context);
    return Align(
      alignment: Alignment.centerLeft,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(4, 0, 4, 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              updatedAgoText(uploadedAt, now),
              style: TextStyle(
                fontSize: 15,
                height: 22 / 15,
                fontWeight: FontWeight.w700,
                color: palette.mutedText,
              ),
            ),
            if (_old(uploadedAt, now))
              Text(
                'PC가 꺼져 있거나 토큰모리가 실행되고 있지 않은 것 같아요',
                style: TextStyle(
                  fontSize: 13,
                  height: 18 / 13,
                  color: palette.mutedText,
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// A problem above cards that stay.
class _Banner extends StatelessWidget {
  const _Banner(this.copy);

  final StatusCopy copy;

  @override
  Widget build(BuildContext context) {
    final palette = TokPalette.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: TokColors.accent.withValues(alpha: 0.16),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(copy.icon, size: 20, color: palette.text),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      copy.title,
                      style: TextStyle(
                        fontSize: 14,
                        height: 20 / 14,
                        fontWeight: FontWeight.w700,
                        color: palette.text,
                      ),
                    ),
                    Text(
                      copy.detail,
                      style: TextStyle(
                        fontSize: 13,
                        height: 18 / 13,
                        color: palette.text,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A state without cards.
class _Message extends StatelessWidget {
  const _Message(this.copy, {this.action, this.onAction});

  final StatusCopy copy;
  final String? action;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final palette = TokPalette.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 96, 12, 24),
      child: Column(
        children: [
          Icon(copy.icon, size: 40, color: palette.mutedText),
          const SizedBox(height: 16),
          Text(
            copy.title,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 18,
              height: 26 / 18,
              fontWeight: FontWeight.w800,
              color: palette.text,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            copy.detail,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 14,
              height: 21 / 14,
              color: palette.mutedText,
            ),
          ),
          if (action != null) ...[
            const SizedBox(height: 20),
            OutlinedButton(
              onPressed: onAction,
              style: OutlinedButton.styleFrom(minimumSize: const Size(0, 48)),
              child: Text(action!),
            ),
          ],
        ],
      ),
    );
  }
}
