import 'package:tokmori_core/tokmori_core.dart';

import 'provider_meta.dart';

/// Where a provider's values come from, for the diagnostics.
String providerSource(ProviderId id) => switch (id) {
  ProviderId.claude => 'Claude Code 로그인 · 사용량 API',
  ProviderId.codex => 'Codex CLI · 사용량 API',
  ProviderId.antigravity => 'Antigravity CLI(agy)',
  ProviderId.deepseek => 'DeepSeek API 키 · 잔액 API',
  ProviderId.opencodeGo => 'OpenCode 개인 키 · Go 사용량 API',
};

String _two(int v) => v.toString().padLeft(2, '0');

/// "14:05:09" in local time.
String clockSeconds(DateTime t) {
  final l = t.toLocal();
  return '${_two(l.hour)}:${_two(l.minute)}:${_two(l.second)}';
}

/// "0.8초", "12초", "2분 5초".
String durationText(Duration d) {
  if (d < const Duration(seconds: 10)) {
    return '${(d.inMilliseconds / 1000).toStringAsFixed(1)}초';
  }
  if (d < const Duration(minutes: 1)) return '${d.inSeconds}초';
  final s = d.inSeconds % 60;
  return s == 0 ? '${d.inMinutes}분' : '${d.inMinutes}분 $s초';
}

/// The lines the diagnostics show for one provider: source, last success,
/// last attempt (with its duration), the failure and what comes next.
/// Only times, counts, fixed wording and HTTP status codes: never a
/// message, body, header, path, key or account.
List<String> diagnosticsLines(
  ProviderId id,
  ProviderDiagnostics d,
  DateTime now,
) {
  final attempt = d.lastAttemptAt;
  final success = d.lastSuccessAt;
  final next = d.nextAttemptIn;
  final failure = d.failure;
  return [
    '출처: ${providerSource(id)}',
    '마지막 성공: ${success == null ? '없음' : clockSeconds(success)}',
    '마지막 시도: ${attempt == null ? '아직 없음' : clockSeconds(attempt)}'
        '${d.lastDuration == null ? '' : ' (${durationText(d.lastDuration!)})'}',
    if (failure != null)
      '실패: ${failureCopy(failure, id).title}'
          '${d.httpStatus == null ? '' : ' (HTTP ${d.httpStatus})'}'
          ' · 연속 ${d.failures}회',
    if (next != null)
      '다음 시도: ${clockSeconds(now.add(next))}'
          '${d.coolingDown ? ' (요청 제한 대기 중)' : ''}',
  ];
}

/// "14:05:09 Claude 성공 0.8초" / "… Claude 요청이 잠시 제한됐어요 HTTP 429
/// 0.3초".
String eventLine(PollEvent e) {
  final f = e.failure;
  return [
    clockSeconds(e.at),
    providerName(e.provider),
    f == null ? '성공' : failureCopy(f, e.provider).title,
    if (e.httpStatus != null) 'HTTP ${e.httpStatus}',
    durationText(e.took),
  ].join(' ');
}

/// Everything the diagnostics section shows, as text for the clipboard:
/// the app version, each provider's lines and the recent events (newest
/// last).
String diagnosticsText({
  required String version,
  required List<ProviderId> providers,
  required ProviderDiagnostics Function(ProviderId) diagnostics,
  required List<PollEvent> events,
  required DateTime now,
}) {
  final out = <String>['토큰모리 진단 · $version · ${clockSeconds(now)}', ''];
  for (final id in providers) {
    out.add('[${providerName(id)}]');
    for (final line in diagnosticsLines(id, diagnostics(id), now)) {
      out.add('  $line');
    }
  }
  out
    ..add('')
    ..add('최근 기록 (${events.length})');
  for (final e in events) {
    out.add('  ${eventLine(e)}');
  }
  return out.join('\n');
}
