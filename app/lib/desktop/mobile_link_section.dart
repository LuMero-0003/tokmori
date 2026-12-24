import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:tokmori_core/tokmori_core.dart';

import '../mobile_link_state.dart';
import '../shared/diagnostics.dart' show clockSeconds;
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
    final id = link.gistId;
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

    if (id == null) {
      final busy = link.work == LinkWork.linking;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          text(
            '연결하면 이 PC의 사용량을 내 GitHub의 비밀 Gist에 올리고, 폰의 토큰모리가 그것을 읽어요. '
            'GitHub CLI(gh)의 로그인을 쓰고, 토큰모리는 GitHub 토큰을 보지 않아요.',
          ),
          text('올리는 것: 서비스별 사용률과 리셋 시각, 요금제 이름, 상태, 갱신 시각'),
          text('올리지 않는 것: 로그인 정보와 키, 이메일, DeepSeek 잔액, 통계, PC 이름'),
          text('Gist 주소를 아는 사람은 누구나 이 사용률을 볼 수 있어요.'),
          if (failure != null) _FailureNote(gistFailureCopy(failure)),
          button(
            OutlinedButton(
              onPressed: busy
                  ? null
                  : () => ref.read(mobileLinkProvider.notifier).link(),
              child: Text(busy ? '연결하는 중…' : '연결'),
            ),
          ),
        ],
      );
    }

    final code = syncLink(id);
    final at = link.uploadedAt;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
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
        text(
          at == null
              ? '이번 실행에서는 아직 올리지 않았어요'
              : '마지막으로 올린 시각: ${clockSeconds(at)}',
        ),
        if (failure != null) ...[
          _FailureNote(gistFailureCopy(failure)),
          button(
            OutlinedButton(
              onPressed: () => ref.read(mobileLinkProvider.notifier).retry(),
              child: const Text('다시 시도'),
            ),
          ),
        ],
        button(
          OutlinedButton(
            onPressed: link.work != null
                ? null
                : () => confirmUnlinkMobile(context, ref),
            child: Text(link.work != null ? '해제하는 중…' : '연결 해제'),
          ),
        ),
      ],
    );
  }
}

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

/// Asks, then deletes the Gist; when that fails the link stays.
Future<void> confirmUnlinkMobile(BuildContext context, WidgetRef ref) async {
  final ok = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('모바일 연결을 해제할까요?'),
      content: const Text(
        'GitHub에 올린 Gist를 지워요. 폰에서는 더 이상 새 사용량을 볼 수 없고, '
        '다시 보려면 새로 연결해야 해요.',
      ),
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
  final messenger = ScaffoldMessenger.maybeOf(context);
  final failure = await ref.read(mobileLinkProvider.notifier).unlink();
  if (failure == null) {
    messenger?.showSnackBar(const SnackBar(content: Text('모바일 연결을 해제했어요')));
    return;
  }
  final copy = gistFailureCopy(failure);
  messenger?.showSnackBar(
    SnackBar(
      content: Text(
        [
          'Gist를 지우지 못해 연결을 그대로 뒀어요. ${copy.title}.',
          '${copy.detail}${copy.command == null ? '.' : ': ${copy.command}'}',
        ].join('\n'),
      ),
      duration: const Duration(seconds: 8),
    ),
  );
}
