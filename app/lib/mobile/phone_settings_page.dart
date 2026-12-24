import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../shared/choice_bar.dart';
import '../settings.dart' show WidgetPeriod;
import '../shared/theme.dart';
import '../shared/usage_period.dart';
import 'phone_state.dart';

class PhoneSettingsPage extends ConsumerWidget {
  const PhoneSettingsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final palette = TokPalette.of(context);
    final s = ref.watch(phoneSettingsProvider);
    final notifier = ref.read(phoneSettingsProvider.notifier);

    final noteStyle = TextStyle(
      fontSize: 13,
      height: 19 / 13,
      color: palette.mutedText,
    );

    Widget section(String title, Widget child) => Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: palette.card,
          borderRadius: BorderRadius.circular(16),
        ),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: TextStyle(
                  fontSize: 14,
                  height: 20 / 14,
                  fontWeight: FontWeight.w700,
                  color: palette.mutedText,
                ),
              ),
              const SizedBox(height: 10),
              child,
            ],
          ),
        ),
      ),
    );

    return Scaffold(
      appBar: AppBar(
        title: Text(
          '설정',
          style: TextStyle(
            fontSize: 22,
            fontWeight: FontWeight.w800,
            color: palette.text,
          ),
        ),
        backgroundColor: palette.background,
        surfaceTintColor: Colors.transparent,
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
          children: [
            section(
              '테마',
              ChoiceBar<ThemeMode>(
                choices: const [
                  (ThemeMode.system, '시스템'),
                  (ThemeMode.light, '라이트'),
                  (ThemeMode.dark, '다크'),
                ],
                value: s.themeMode,
                onChanged: (v) =>
                    notifier.update((s) => s.copyWith(themeMode: v)),
              ),
            ),
            section(
              '표시 방식',
              ChoiceBar<bool>(
                choices: const [(false, '사용한 양'), (true, '남은 양')],
                value: s.showRemaining,
                onChanged: (v) =>
                    notifier.update((s) => s.copyWith(showRemaining: v)),
              ),
            ),
            section(
              '위젯에 처음 보일 사용량',
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  ChoiceBar<WidgetPeriod>(
                    choices: [
                      for (final p in WidgetPeriod.values) (p, periodLabel(p)),
                    ],
                    value: s.widgetPeriod,
                    onChanged: (v) =>
                        notifier.update((s) => s.copyWith(widgetPeriod: v)),
                  ),
                  const SizedBox(height: 10),
                  Text(
                    '위젯의 "5시간"이나 "주간"을 누르면 그 위젯만 바뀌고, '
                    '그 뒤로는 이 설정을 따르지 않아요.',
                    style: noteStyle,
                  ),
                ],
              ),
            ),
            section(
              'PC 연결',
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '연결을 해제하면 이 폰에 저장된 연결과 사용량을 지워요. '
                    'PC가 올리는 것을 멈추려면 PC의 설정 → 모바일 연결에서 해제해 주세요.',
                    style: noteStyle,
                  ),
                  const SizedBox(height: 12),
                  OutlinedButton(
                    onPressed: () => _confirmUnlink(context, ref),
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size(0, 48),
                    ),
                    child: const Text('연결 해제'),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

Future<void> _confirmUnlink(BuildContext context, WidgetRef ref) async {
  final ok = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('연결을 해제할까요?'),
      content: const Text('다시 보려면 PC의 코드로 새로 연결해야 해요.'),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('취소'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(true),
          child: const Text('해제하기'),
        ),
      ],
    ),
  );
  if (ok != true || !context.mounted) return;
  Navigator.of(context).popUntil((r) => r.isFirst);
  await ref.read(phoneLinkProvider.notifier).unlink();
}
