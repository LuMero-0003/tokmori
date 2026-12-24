import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:tokmori_core/tokmori_core.dart';

import '../mobile_link_state.dart';
import '../shared/clock_state.dart';
import '../shared/theme.dart';

/// The body of Settings' "모바일 연결": what linking does and its button,
/// or the QR code and address of the link with the state of the uploads.
class MobileLinkSection extends ConsumerStatefulWidget {
  const MobileLinkSection({super.key});

  @override
  ConsumerState<MobileLinkSection> createState() => _MobileLinkSectionState();
}

class _MobileLinkSectionState extends ConsumerState<MobileLinkSection> {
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
    final link = ref.watch(mobileLinkProvider);
    final notifier = ref.read(mobileLinkProvider.notifier);
    final palette = TokPalette.of(context);
    final muted = TextStyle(
      fontSize: 13,
      height: 18 / 13,
      color: palette.mutedText,
    );
    Widget text(String s) => Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Text(s, style: muted),
    );
    Widget button(Widget child) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Align(alignment: Alignment.centerLeft, child: child),
    );
    final failure = link.failure;
    final notes = [
      if (failure != null) _FailureNote(gistFailureCopy(failure)),
      if (link.unsaved)
        _FailureNote(
          link.phase == LinkPhase.unlinking ? _unlinkUnsavedCopy : _unsavedCopy,
        ),
    ];
    final retry = button(
      OutlinedButton(
        onPressed: link.busy ? null : notifier.retry,
        // Looks for a Gist that may have been made.
        child: Text(
          link.phase != LinkPhase.linked && link.gistId == null
              ? '다시 확인'
              : '다시 시도',
        ),
      ),
    );
    final dropHere = button(
      OutlinedButton(
        onPressed: link.busy ? null : () => confirmDropMobile(context, ref),
        child: const Text('이 PC에서만 연결 끊기'),
      ),
    );

    final children = switch (link.phase) {
      null => [
        text(
          '연결하면 이 PC의 사용량을 내 GitHub의 비밀 Gist에 올리고, 폰의 토큰모리가 그것을 읽어요. '
          'GitHub CLI(gh)의 로그인을 쓰고, 토큰모리는 GitHub 토큰을 보지 않아요.',
        ),
        text('올리는 것: 서비스별 사용률과 리셋 시각, 요금제 이름, 상태, 갱신 시각'),
        text('올리지 않는 것: 로그인 정보와 키, 이메일, DeepSeek 잔액, 통계, PC 이름'),
        text('Gist 주소를 아는 사람은 누구나 이 사용률을 볼 수 있어요.'),
        ...notes,
        button(
          OutlinedButton(
            onPressed: link.busy ? null : notifier.link,
            child: Text(link.busy ? '연결하는 중…' : '연결'),
          ),
        ),
      ],
      LinkPhase.creating when link.busy => [text('연결하는 중…')],
      LinkPhase.creating => [
        text('연결을 마치지 못했어요. GitHub에 Gist가 이미 만들어졌을 수 있어요.'),
        ...notes,
        retry,
        button(
          OutlinedButton(
            onPressed: () => confirmStartOverMobile(context, ref),
            child: const Text('새로 연결'),
          ),
        ),
        button(
          OutlinedButton(
            onPressed: notifier.unlink,
            child: const Text('연결 취소'),
          ),
        ),
      ],
      LinkPhase.linked => [
        ..._code(syncLink(link.gistId!), palette, text, button),
        text(switch (link.uploadedAt) {
          null => '아직 올리지 않았어요',
          final at =>
            '마지막으로 올린 시각: ${resetClockLabel(at, ref.read(clockProvider)())}',
        }),
        ...notes,
        if (failure != null) retry,
        if (failure == GistFailure.notOurs)
          dropHere
        else
          button(
            OutlinedButton(
              onPressed: () => confirmUnlinkMobile(context, ref),
              child: const Text('연결 해제'),
            ),
          ),
      ],
      LinkPhase.unlinking => [
        text(switch (link) {
          MobileLinkState(busy: true) => '연결을 해제하는 중이에요. 사용량은 더 이상 올리지 않아요.',
          MobileLinkState(gistId: null) =>
            '사용량은 올리지 않지만, 연결하다 만 Gist가 GitHub에 있는지 확인하지 못했어요.',
          _ => '사용량은 더 이상 올리지 않지만, GitHub의 Gist를 아직 지우지 못했어요.',
        }),
        ...notes,
        if (!link.busy) ...[retry, dropHere],
      ],
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: children,
    );
  }

  List<Widget> _code(
    String code,
    TokPalette palette,
    Widget Function(String) text,
    Widget Function(Widget) button,
  ) => [
    text(
      '폰의 토큰모리에서 이 QR 코드를 찍거나 아래 코드를 입력해 주세요. '
      '이 코드를 아는 사람은 누구나 사용률을 볼 수 있어요.',
    ),
    Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Align(
        alignment: Alignment.centerLeft,
        child: DecoratedBox(
          // Dark on white in both themes: some scanners read no other.
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(12),
          ),
          child: QrImageView(
            data: code,
            size: 184,
            padding: const EdgeInsets.all(16),
            semanticsLabel: '연결 QR 코드',
          ),
        ),
      ),
    ),
    SelectableText(
      code,
      style: TextStyle(
        fontSize: 13,
        height: 18 / 13,
        fontWeight: FontWeight.w600,
        color: palette.text,
      ),
    ),
    button(
      OutlinedButton.icon(
        onPressed: () => _copy(code),
        icon: Icon(
          _copied ? Icons.check_rounded : Icons.copy_rounded,
          size: 18,
        ),
        label: Text(_copied ? '복사했어요' : '코드 복사'),
      ),
    ),
  ];
}

const GistFailureCopy _unsavedCopy = (
  title: '연결 상태를 저장하지 못했어요',
  detail: '디스크 공간과 권한을 확인하고 다시 시도해 주세요. 토큰모리를 다시 켜면 이전 상태로 돌아가요',
  command: null,
);

const GistFailureCopy _unlinkUnsavedCopy = (
  title: '연결 해제를 저장하지 못했어요',
  detail:
      '토큰모리를 다시 시작하면 올리기가 재개될 수 있어요. 디스크 공간과 권한을 확인하고 '
      '다시 시도해 주세요',
  command: null,
);

class _FailureNote extends StatelessWidget {
  const _FailureNote(this.copy);

  final GistFailureCopy copy;

  @override
  Widget build(BuildContext context) {
    final palette = TokPalette.of(context);
    final command = copy.command;
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Icon(
              Icons.error_outline_rounded,
              size: 16,
              color: palette.link,
            ),
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  copy.title,
                  style: TextStyle(
                    fontSize: 14,
                    height: 20 / 14,
                    fontWeight: FontWeight.w600,
                    color: palette.text,
                  ),
                ),
                Text(
                  copy.detail,
                  style: TextStyle(
                    fontSize: 13,
                    height: 18 / 13,
                    color: palette.mutedText,
                  ),
                ),
                if (command != null)
                  SelectableText(
                    command,
                    style: TextStyle(
                      fontSize: 13,
                      height: 20 / 13,
                      fontFamily: 'Consolas',
                      fontWeight: FontWeight.w600,
                      color: palette.text,
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Asks, then deletes the Gist. When that fails the section says so and
/// goes on trying.
Future<void> confirmUnlinkMobile(BuildContext context, WidgetRef ref) async {
  final ok = await _confirm(
    context,
    title: '모바일 연결을 해제할까요?',
    detail:
        'GitHub에 올린 Gist를 지워요. 폰에서는 더 이상 새 사용량을 볼 수 없고, '
        '다시 보려면 새로 연결해야 해요.',
    action: '해제하기',
  );
  if (!ok || !context.mounted) return;
  final messenger = ScaffoldMessenger.maybeOf(context);
  if (await ref.read(mobileLinkProvider.notifier).unlink()) {
    messenger?.showSnackBar(const SnackBar(content: Text('모바일 연결을 해제했어요')));
  }
}

/// Asks, then links anew and leaves alone what an earlier try may have
/// made.
Future<void> confirmStartOverMobile(BuildContext context, WidgetRef ref) async {
  final ok = await _confirm(
    context,
    title: '새로 연결할까요?',
    detail:
        '이전 연결 시도로 만들어진 Gist가 GitHub에 남아 있을 수 있어요. '
        'gist.github.com에서 "$gistDescription"를 찾아 직접 지워 주세요.',
    action: '새로 연결',
  );
  if (ok && context.mounted) {
    await ref.read(mobileLinkProvider.notifier).startOver();
  }
}

/// Asks, then forgets the link without touching the Gist.
Future<void> confirmDropMobile(BuildContext context, WidgetRef ref) async {
  final ok = await _confirm(
    context,
    title: '이 PC에서만 연결을 끊을까요?',
    detail:
        'GitHub의 Gist는 지우지 않아요. 주소를 아는 사람은 마지막으로 올린 사용률을 계속 볼 수 있으니, '
        'gist.github.com에서 직접 확인해 주세요.',
    action: '끊기',
  );
  if (ok && context.mounted) {
    await ref.read(mobileLinkProvider.notifier).dropHere();
  }
}

Future<bool> _confirm(
  BuildContext context, {
  required String title,
  required String detail,
  required String action,
}) async =>
    await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: Text(detail),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('취소'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(action),
          ),
        ],
      ),
    ) ??
    false;
