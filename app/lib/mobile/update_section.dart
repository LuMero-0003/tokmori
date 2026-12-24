import 'dart:async';

import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../app_config.dart';
import '../shared/clock_state.dart';
import '../shared/motion.dart';
import '../shared/theme.dart';
import '../shared/update_button.dart';
import 'native.dart';
import 'phone_update.dart';

/// Updates to the new version; first asks for Android's leave to install
/// apps when this app has none, and goes on once the user is back with it.
Future<void> startPhoneUpdate(BuildContext context, WidgetRef ref) =>
    ref.read(phoneUpdateProvider.notifier).install(() => _leave(context));

Future<InstallLeave> _leave(BuildContext context) async {
  if (await mayInstallApps()) return InstallLeave.given;
  if (!context.mounted) return InstallLeave.notNow;
  final go = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('설치를 허용해 주세요'),
      content: const Text(
        '스토어를 거치지 않는 앱이라 Android의 허용이 필요해요. '
        '다음 화면에서 토큰모리를 허용하고 돌아오면 업데이트를 이어서 해요.',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('취소'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(true),
          child: const Text('설정 열기'),
        ),
      ],
    ),
  );
  if (go != true) return InstallLeave.notNow;
  try {
    return await askToInstallApps() ? InstallLeave.given : InstallLeave.refused;
  } on PlatformException {
    // The phone has no such setting.
    return InstallLeave.refused;
  }
}

/// This app's releases in the browser.
Future<void> showReleasePage(BuildContext context) async {
  try {
    await openReleasePage();
  } on PlatformException {
    // No browser on the phone.
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('브라우저를 열지 못했어요. github.com/$githubOwner/$githubRepo'),
      ),
    );
  }
}

/// The settings' "업데이트": the version, one button as in the PC's settings
/// (확인 → 확인 중 → 업데이트 하기 → 받는 중 → 설치 중) and what came of it.
class PhoneUpdateSection extends ConsumerWidget {
  const PhoneUpdateSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final palette = TokPalette.of(context);
    final s = ref.watch(phoneUpdateProvider);
    final version = ref.watch(phoneVersionProvider).value;
    final kind = phoneUpdateButton(s);
    final line = phoneUpdateLine(s, ref.watch(nowProvider));
    final progress = s.progress;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Below the version where large text leaves no room beside it.
        SizedBox(
          width: double.infinity,
          child: Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 12,
            children: [
              Text('현재 버전 ${version ?? '-'}'),
              UpdateButton(
                kind: kind,
                label: progress == null
                    ? null
                    : '받는 중 ${(progress * 100).round()}%',
                progress: progress,
                onPressed: switch (kind) {
                  UpdateButtonKind.check => () => unawaited(
                    ref.read(phoneUpdateProvider.notifier).checkNow(),
                  ),
                  UpdateButtonKind.install => () => unawaited(
                    startPhoneUpdate(context, ref),
                  ),
                  _ => null,
                },
              ),
            ],
          ),
        ),
        const SizedBox(height: 4),
        AnimatedSwitcher(
          duration: Motion.of(context, Motion.base),
          switchInCurve: Motion.enter,
          switchOutCurve: Motion.blend,
          layoutBuilder: (current, previous) => Stack(
            children: [
              for (final p in previous)
                Positioned.fill(child: ExcludeSemantics(child: p)),
              ?current,
            ],
          ),
          child: SizedBox(
            key: ValueKey(line.key),
            width: double.infinity,
            child: Text(
              line.text,
              style: TextStyle(
                fontSize: 13,
                height: 19 / 13,
                color: line.problem ? TokColors.red : palette.mutedText,
              ),
            ),
          ),
        ),
        if (s.available != null) ...[
          const SizedBox(height: 4),
          // What Android answers then is not known: said beforehand.
          Text(
            '갤럭시에서 설치가 막히면 설정 → 보안 및 개인정보 보호 → '
            '보안 위험 자동 차단을 잠시 꺼 주세요.',
            style: TextStyle(
              fontSize: 13,
              height: 19 / 13,
              color: palette.mutedText,
            ),
          ),
          const ReleasePageLink(),
        ],
      ],
    );
  }
}

class ReleasePageLink extends StatelessWidget {
  const ReleasePageLink({super.key});

  @override
  Widget build(BuildContext context) => TextButton(
    onPressed: () => unawaited(showReleasePage(context)),
    style: TextButton.styleFrom(
      minimumSize: const Size(0, 48),
      padding: EdgeInsets.zero,
    ),
    child: const Text('GitHub에서 보기'),
  );
}
