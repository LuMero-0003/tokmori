import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tokmori_core/tokmori_core.dart';

import '../shared/theme.dart';
import 'phone_copy.dart';
import 'phone_state.dart';
import 'qr_scanner.dart';

/// First run (or after unlinking): scan, paste or type the PC's code.
class PhoneLinkPage extends ConsumerStatefulWidget {
  const PhoneLinkPage({super.key});

  @override
  ConsumerState<PhoneLinkPage> createState() => _PhoneLinkPageState();
}

class _PhoneLinkPageState extends ConsumerState<PhoneLinkPage> {
  final _field = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _field.dispose();
    super.dispose();
  }

  Future<void> _link(String text) async {
    if (_busy) return;
    final id = gistIdFromLink(text);
    if (id == null) {
      setState(() => _error = '코드 형식이 맞지 않아요. PC에 보이는 코드를 그대로 붙여 넣어 주세요.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    PhoneProblem? problem;
    try {
      problem = await ref.read(phoneLinkProvider.notifier).link(id);
    } finally {
      // Linked: the app has replaced this page.
      if (mounted) {
        setState(() {
          _busy = false;
          _error = problem == null ? null : phoneLinkError(problem);
        });
      }
    }
  }

  Future<void> _paste() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text;
    if (!mounted || text == null) return;
    setState(() {
      _field.text = text.trim();
      _error = null;
    });
  }

  Future<void> _scan() async {
    final text = await ref.read(qrScannerProvider).scan(context);
    if (!mounted || text == null) return;
    _field.text = text;
    await _link(text);
  }

  @override
  Widget build(BuildContext context) {
    final palette = TokPalette.of(context);
    final body = TextStyle(
      fontSize: 15,
      height: 22 / 15,
      color: palette.mutedText,
    );
    final scanner = ref.watch(qrScannerProvider);
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 480),
            child: ListView(
              padding: const EdgeInsets.fromLTRB(24, 48, 24, 24),
              children: [
                Align(
                  alignment: Alignment.centerLeft,
                  child: Image.asset(
                    'assets/app/app_icon.png',
                    width: 72,
                    height: 72,
                    filterQuality: FilterQuality.medium,
                    excludeFromSemantics: true,
                  ),
                ),
                const SizedBox(height: 20),
                Text(
                  'PC의 토큰모리와 연결하기',
                  style: TextStyle(
                    fontSize: 24,
                    height: 32 / 24,
                    fontWeight: FontWeight.w800,
                    color: palette.text,
                  ),
                ),
                const SizedBox(height: 12),
                Text(
                  'PC에서 설정 → 모바일 연결 → 연결을 누르면 QR 코드와 연결 코드가 보여요.',
                  style: body,
                ),
                const SizedBox(height: 24),
                if (scanner.available) ...[
                  FilledButton.icon(
                    onPressed: _busy ? null : _scan,
                    style: _filled,
                    icon: const Icon(Icons.qr_code_scanner_rounded),
                    label: const Text('QR 코드 찍기'),
                  ),
                  const SizedBox(height: 20),
                ],
                TextField(
                  controller: _field,
                  enabled: !_busy,
                  autocorrect: false,
                  enableSuggestions: false,
                  keyboardType: TextInputType.visiblePassword,
                  textInputAction: TextInputAction.done,
                  onSubmitted: _link,
                  onChanged: (_) {
                    if (_error != null) setState(() => _error = null);
                  },
                  decoration: InputDecoration(
                    labelText: '연결 코드',
                    hintText: 'tokenmori://link?g=…',
                    errorText: _error,
                    errorMaxLines: 6,
                    border: const OutlineInputBorder(
                      borderRadius: BorderRadius.all(Radius.circular(12)),
                    ),
                    suffixIcon: IconButton(
                      tooltip: '붙여 넣기',
                      onPressed: _busy ? null : _paste,
                      icon: const Icon(Icons.content_paste_rounded),
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                FilledButton(
                  onPressed: _busy ? null : () => _link(_field.text),
                  style: _filled,
                  child: Text(_busy ? '연결하는 중…' : '연결'),
                ),
                const SizedBox(height: 24),
                Text(
                  '이 앱은 PC가 올린 사용률만 읽어요. 각 서비스에 로그인하지 않아요.',
                  style: body.copyWith(fontSize: 13, height: 19 / 13),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  static final _filled = FilledButton.styleFrom(
    minimumSize: const Size.fromHeight(48),
    foregroundColor: TokColors.onAccent,
  );
}
