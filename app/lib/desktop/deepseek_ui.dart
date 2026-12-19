import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tokmori_core/tokmori_core.dart';

import '../app_state.dart';
import '../settings.dart';
import '../shared/theme.dart';

const deepSeekConsentText =
    '잔액을 조회하려고 이 PC에 저장된 DeepSeek API 키를 읽습니다. '
    '키는 저장하거나 기록하지 않고 DeepSeek 잔액 조회에만 씁니다.';

/// The dashboard offers DeepSeek: a setup exists ([hint]), it is off and
/// the notice was not closed.
bool deepSeekNoticeShown(Settings s, {required bool hint}) =>
    hint &&
    !s.enabled.contains(ProviderId.deepseek) &&
    !s.deepseekHintDismissed;

/// Asks for consent, then turns DeepSeek on. Returns whether it is on.
Future<bool> turnDeepSeekOn(BuildContext context, WidgetRef ref) async {
  final ok = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('DeepSeek 잔액 연결'),
      content: const Text(deepSeekConsentText),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('취소'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(true),
          child: const Text('동의하고 켜기'),
        ),
      ],
    ),
  );
  if (ok != true || !context.mounted) return false;
  await ref
      .read(settingsProvider.notifier)
      .update(
        (s) => s.copyWith(
          deepseekConsent: true,
          enabled: {...s.enabled, ProviderId.deepseek},
        ),
      );
  return true;
}

/// Turns DeepSeek off and withdraws the consent: no key is read anymore.
Future<void> turnDeepSeekOff(WidgetRef ref) => ref
    .read(settingsProvider.notifier)
    .update(
      (s) => s.copyWith(
        deepseekConsent: false,
        enabled: {...s.enabled}..remove(ProviderId.deepseek),
      ),
    );

/// "DeepSeek을 연결할 수 있어요" with [연결] [닫기], shown once until closed.
class DeepSeekNotice extends ConsumerWidget {
  const DeepSeekNotice({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(settingsProvider);
    // The files are looked at only while the offer could still show.
    if (!deepSeekNoticeShown(s, hint: true) ||
        !deepSeekNoticeShown(
          s,
          hint: ref.watch(deepSeekHintProvider).value == DeepSeekHint.found,
        )) {
      return const SizedBox.shrink();
    }
    final palette = TokPalette.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: palette.card,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: palette.cardOutline),
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 6, 6, 6),
          child: Row(
            children: [
              const Icon(
                Icons.account_balance_wallet_outlined,
                size: 18,
                color: TokColors.accent,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'DeepSeek을 연결할 수 있어요',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: palette.text,
                  ),
                ),
              ),
              TextButton(
                onPressed: () => unawaited(turnDeepSeekOn(context, ref)),
                child: const Text('연결'),
              ),
              TextButton(
                onPressed: () => unawaited(
                  ref
                      .read(settingsProvider.notifier)
                      .update((s) => s.copyWith(deepseekHintDismissed: true)),
                ),
                child: const Text('닫기'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
