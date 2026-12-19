import 'dart:async';

import 'package:flutter/foundation.dart' show describeIdentity;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tokmori_core/tokmori_core.dart';

import '../app_state.dart';
import '../opencode_state.dart';
import '../settings.dart';
import '../shared/theme.dart';
import 'secret_store.dart';

/// Under the OpenCode row while it is on: turning it on is the consent.
const openCodeOnNote = '켜져 있는 동안 저장한 키(없으면 환경 변수 $openCodeGoKeyVariable)를 읽어요';

const openCodeKeyHelp =
    'OpenCode 콘솔(opencode.ai/console)에서 워크스페이스를 고른 뒤 '
    '계정 메뉴 → API keys → Create API key로 개인 키를 만들 수 있어요. '
    '키는 만들 때 한 번만 보여요.';

const openCodeKeyUse = '이 PC에만 암호화해 저장하고 OpenCode Go 사용량 조회에만 씁니다.';

/// What the dialog says after the check.
String openCodeCheckText(OpenCodeGoCheck c) => switch (c) {
  OpenCodeGoCheck.connected => '연결됨',
  OpenCodeGoCheck.rejected => '키가 거절됐어요. 키를 확인해 주세요.',
  OpenCodeGoCheck.notSubscribed => 'Go 구독이 필요해요. 구독하면 이 키로 연결돼요.',
  OpenCodeGoCheck.failed => '확인하지 못했어요. 잠시 뒤 다시 시도하거나 그래도 저장할 수 있어요.',
};

/// Opens the key dialog. True when a key was saved (the service is then
/// on).
Future<bool> showOpenCodeKeyDialog(BuildContext context) async =>
    await showDialog<bool>(
      context: context,
      builder: (_) => const OpenCodeKeyDialog(),
    ) ==
    true;

/// Asks, then deletes the saved key. True when it is gone.
Future<bool> deleteOpenCodeKey(BuildContext context, WidgetRef ref) async {
  final ok = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('저장된 키 지우기'),
      content: const Text('이 PC에 저장된 OpenCode 키를 지울까요? 지운 키는 되살릴 수 없어요.'),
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
  if (ok != true) return false;
  final gone = ref.read(openCodeKeyProvider.notifier).delete();
  if (!gone && context.mounted) {
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      const SnackBar(content: Text('키를 지우지 못했어요. 잠시 뒤 다시 시도해 주세요')),
    );
  }
  return gone;
}

/// The key dialog: an obscured field (no suggestions, paste allowed), where
/// to get a key and what the app does with it. Saving checks the key once:
/// it is kept when it works, or when the user chooses "그래도 저장" after
/// "Go 구독이 필요해요" or "확인하지 못했어요". A refused key is not kept.
class OpenCodeKeyDialog extends ConsumerStatefulWidget {
  const OpenCodeKeyDialog({super.key});

  @override
  ConsumerState<OpenCodeKeyDialog> createState() => _OpenCodeKeyDialogState();
}

/// Its text is the key: never part of [toString] (diagnostics, error
/// reports, `debugDumpApp`).
class _SecretController extends TextEditingController {
  @override
  String toString() => '${describeIdentity(this)}(hidden)';
}

class _OpenCodeKeyDialogState extends ConsumerState<OpenCodeKeyDialog> {
  final _field = _SecretController();

  /// Completed when the dialog closes (any way) or goes away: the check
  /// under way is aborted and its answer ignored.
  final _cancel = Completer<void>();
  bool _checking = false;
  bool _storing = false;

  /// Bumped by every check and every edit: an answer for an older one is
  /// ignored.
  int _attempt = 0;

  /// The trimmed key the shown [_result] is for; what "그래도 저장" keeps.
  String? _checkedKey;
  OpenCodeGoCheck? _result;
  String? _error;

  bool get _closed => _cancel.isCompleted;

  void _close() {
    if (!_cancel.isCompleted) _cancel.complete();
  }

  @override
  void dispose() {
    _close();
    _checkedKey = null;
    _field.clear();
    _field.dispose();
    super.dispose();
  }

  Future<void> _check() async {
    if (_checking || _storing || _closed) return;
    final key = _field.text;
    if (!isPlausibleOpenCodeGoKey(key)) {
      setState(() => _error = '키 형식을 확인해 주세요. 공백 없이 붙여 넣어 주세요.');
      return;
    }
    final attempt = ++_attempt;
    final trimmed = key.trim();
    setState(() {
      _checking = true;
      _error = null;
      _result = null;
      _checkedKey = null;
    });
    final result = await ref
        .read(openCodeGoCollectorProvider)
        .check(trimmed, cancel: _cancel.future);
    if (!mounted || _closed || attempt != _attempt) return;
    if (result == OpenCodeGoCheck.connected) {
      await _store(trimmed);
      return;
    }
    setState(() {
      _checking = false;
      _result = result;
      _checkedKey = trimmed;
    });
  }

  /// Keeps [key] (the one that was checked) and turns the service on, then
  /// closes. Only once, and never after the dialog was closed. While it
  /// finishes, the dialog cannot be closed (no 취소, Esc or tap outside), so
  /// its own close is the only one and pops nothing else.
  Future<void> _store(String key) async {
    if (_storing || _closed || !mounted) return;
    final route = ModalRoute.of(context);
    if (route == null || !route.isCurrent) return;
    final navigator = Navigator.of(context);
    setState(() => _storing = true);
    final saved = ref.read(openCodeKeyProvider.notifier).save(key);
    if (!saved) {
      setState(() {
        _storing = false;
        _checking = false;
        _error = '키를 저장하지 못했어요.';
      });
      return;
    }
    // Closing now: nothing later can save again.
    _close();
    await ref
        .read(settingsProvider.notifier)
        .update(
          (s) => s.copyWith(enabled: {...s.enabled, ProviderId.opencodeGo}),
        );
    // Something else may have closed the dialog meanwhile (the app's own
    // navigation): then there is nothing to pop.
    if (route.isCurrent) {
      navigator.pop(true);
    } else if (route.isActive) {
      navigator.removeRoute(route, true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = TokPalette.of(context);
    final muted = TextStyle(fontSize: 13, color: palette.mutedText);
    final result = _result;
    final canKeepAnyway =
        _checkedKey != null &&
        (result == OpenCodeGoCheck.notSubscribed ||
            result == OpenCodeGoCheck.failed);
    // Esc, a tap outside and 취소 all end the check at once.
    return PopScope<bool>(
      canPop: !_storing,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) _close();
      },
      child: AlertDialog(
        title: const Text('OpenCode Go 키 입력'),
        // Large text or a small window: the content scrolls.
        scrollable: true,
        content: SizedBox(
          width: 420,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(openCodeKeyHelp, style: muted),
              const SizedBox(height: 6),
              Text(openCodeKeyUse, style: muted),
              const SizedBox(height: 12),
              TextField(
                key: const ValueKey('opencode-key-field'),
                controller: _field,
                obscureText: true,
                autocorrect: false,
                enableSuggestions: false,
                enableIMEPersonalizedLearning: false,
                autofillHints: null,
                enabled: !_checking,
                autofocus: true,
                decoration: InputDecoration(
                  labelText: '개인 키',
                  errorText: _error,
                  border: const OutlineInputBorder(),
                ),
                onChanged: (_) {
                  if (_result != null || _error != null) {
                    _attempt++;
                    setState(() {
                      _result = null;
                      _checkedKey = null;
                      _error = null;
                    });
                  }
                },
                onSubmitted: (_) => _checking ? null : unawaited(_check()),
              ),
              if (_checking) ...[
                const SizedBox(height: 12),
                const LinearProgressIndicator(),
              ],
              if (result != null) ...[
                const SizedBox(height: 12),
                Text(
                  openCodeCheckText(result),
                  key: const ValueKey('opencode-key-result'),
                  style: TextStyle(fontSize: 13, color: palette.text),
                ),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: _storing
                ? null
                : () {
                    _close();
                    Navigator.of(context).pop(false);
                  },
            child: const Text('취소'),
          ),
          if (canKeepAnyway)
            TextButton(
              onPressed: _checking || _storing
                  ? null
                  : () => unawaited(_store(_checkedKey!)),
              child: const Text('그래도 저장'),
            ),
          FilledButton(
            onPressed: _checking || _storing ? null : () => unawaited(_check()),
            child: const Text('확인하고 저장'),
          ),
        ],
      ),
    );
  }
}

/// [키 입력] without a saved key, [바꾸기] [지우기] with one.
class OpenCodeKeyButtons extends ConsumerWidget {
  const OpenCodeKeyButtons({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final saved = ref.watch(openCodeKeyProvider).saved;
    const dense = ButtonStyle(
      visualDensity: VisualDensity.compact,
      padding: WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: 8)),
    );
    if (saved == SavedKey.none) {
      return TextButton(
        style: dense,
        onPressed: () => unawaited(showOpenCodeKeyDialog(context)),
        child: const Text('키 입력'),
      );
    }
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        TextButton(
          style: dense,
          onPressed: () => unawaited(showOpenCodeKeyDialog(context)),
          child: const Text('바꾸기'),
        ),
        TextButton(
          style: dense,
          onPressed: () => unawaited(deleteOpenCodeKey(context, ref)),
          child: const Text('지우기'),
        ),
      ],
    );
  }
}
