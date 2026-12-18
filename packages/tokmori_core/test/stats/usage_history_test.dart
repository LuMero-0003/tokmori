import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:tokmori_core/tokmori_core.dart';

ProviderSnapshot snap(
  double fiveH, {
  double week = 10,
  SnapshotStatus status = SnapshotStatus.ok,
  DateTime? reset,
}) => ProviderSnapshot(
  provider: ProviderId.claude,
  plan: 'max_5x',
  windows: [
    UsageWindow(
      id: '5h',
      label: '5시간',
      usedPercent: fiveH,
      resetAt: reset ?? DateTime.utc(2026, 12, 1, 5),
    ),
    UsageWindow(id: '7d', label: '주간', usedPercent: week),
  ],
  fetchedAt: DateTime.utc(2026, 12, 1),
  status: status,
  message: 'user@example.com',
);

void main() {
  late Directory tmp;
  late UsageHistory h;
  final t0 = DateTime.utc(2026, 12, 1);
  setUp(() {
    tmp = Directory.systemTemp.createTempSync('tokmori_hist_');
    h = UsageHistory(p.join(tmp.path, 'stats'));
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  test('writes a window when it changed or 10 minutes passed', () {
    expect(h.record(snap(5), t0), 2);
    expect(h.record(snap(5), t0.add(const Duration(minutes: 5))), 0);
    expect(h.record(snap(6), t0.add(const Duration(minutes: 6))), 1);
    expect(h.record(snap(6), t0.add(const Duration(minutes: 10))), 1);
    expect(h.record(snap(6), t0.add(const Duration(minutes: 16))), 1);
    final all = h.readAll();
    expect(all.length, 5);
    expect(all.first.window, '5h');
    expect(all.first.resetAt, DateTime.utc(2026, 12, 1, 5));
  });

  test('a new reset time is written even with the same value', () {
    h.record(snap(5), t0);
    expect(
      h.record(
        snap(5, reset: DateTime.utc(2026, 12, 1, 10)),
        t0.add(const Duration(minutes: 1)),
      ),
      1,
    );
  });

  test('ignores failed polls and keeps no account details', () {
    expect(h.record(snap(5, status: SnapshotStatus.error), t0), 0);
    h.record(snap(5), t0);
    final text = File(p.join(tmp.path, 'stats', UsageHistory.fileName))
        .readAsStringSync();
    expect(text, isNot(contains('example.com')));
    expect(text, isNot(contains('max_5x')));
  });

  test('picks up where an earlier run left off', () {
    h.record(snap(5), t0);
    final again = UsageHistory(h.dir);
    expect(again.record(snap(5), t0.add(const Duration(minutes: 3))), 0);
  });

  test('skips corrupt lines and prunes lines older than 90 days', () {
    h.record(snap(5), t0.subtract(const Duration(days: 91)));
    h.record(snap(7), t0);
    final f = File(p.join(h.dir, UsageHistory.fileName));
    f.writeAsStringSync(
      '{"t":"2026-12-01T00:00:00Z","p":"cl\n',
      mode: FileMode.append,
    );
    f.writeAsStringSync('not json\n', mode: FileMode.append);
    expect(h.readAll().length, 4);
    h.prune(t0);
    final all = h.readAll();
    expect(all.length, 2);
    expect(all.every((s) => s.time == t0), isTrue);
    expect(f.readAsLinesSync().length, 2);
  });

  test('reset forgets the last values after the folder was emptied', () {
    h.record(snap(5), t0);
    Directory(h.dir).deleteSync(recursive: true);
    h.reset();
    expect(h.record(snap(5), t0.add(const Duration(minutes: 1))), 2);
  });

  test('adopts the newest samples read elsewhere', () {
    h.record(snap(5), t0);
    final other = UsageHistory(h.dir)..adopt(UsageHistory(h.dir).latest());
    expect(other.latest().length, 2);
    expect(other.record(snap(5), t0.add(const Duration(minutes: 1))), 0);
  });
}
