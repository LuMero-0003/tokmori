import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tokmori/shared/mori_reaction.dart';
import 'package:tokmori_core/tokmori_core.dart';

import 'support/fixtures.dart';

Map<ProviderId, ProviderSnapshot> snaps({
  double codex = 30,
  double claude = 20,
  Duration? codexReset = const Duration(minutes: 35),
  SnapshotStatus claudeStatus = SnapshotStatus.ok,
}) => {
  ProviderId.claude: claudeSnap(
    fiveHour: claude,
    week: claude,
    fable: 0,
    status: claudeStatus,
  ),
  ProviderId.codex: ProviderSnapshot(
    provider: ProviderId.codex,
    windows: [win('5h', '5시간', codex, resetIn: codexReset)],
    fetchedAt: fixedNow,
    status: SnapshotStatus.ok,
  ),
};

void main() {
  test('nothing on the first sample', () {
    final r = MoriReactions();
    expect(r.update(snaps(codex: 90), fixedNow), isNull);
  });

  test('stage up, to 100 %, and down', () {
    final r = MoriReactions();
    var now = fixedNow;
    r.update(snaps(codex: 30), now);
    now = now.add(const Duration(seconds: 10));
    final up = r.update(snaps(codex: 60), now)!;
    expect(up.text, '한도가 줄었어요');
    expect(up.icon, Icons.priority_high_rounded);
    now = now.add(const Duration(seconds: 10));
    expect(r.update(snaps(codex: 100), now)!.text, '한도를 다 썼어요');
    now = now.add(const Duration(seconds: 10));
    final down = r.update(snaps(codex: 85), now)!;
    expect(down.text, '여유가 생겼어요');
    expect(down.icon, Icons.auto_awesome_rounded);
  });

  test('a reset after its time beats the stage change, once', () {
    final r = MoriReactions();
    var now = fixedNow;
    r.update(snaps(codex: 85), now);
    // Past the old reset time, usage dropped.
    now = now.add(const Duration(minutes: 40));
    final reset = r.update(
      snaps(codex: 2, codexReset: const Duration(hours: 6)),
      now,
    )!;
    expect(reset.text, 'Codex 한도가 리셋됐어요');
    now = now.add(const Duration(seconds: 10));
    expect(
      r.update(snaps(codex: 2, codexReset: const Duration(hours: 6)), now),
      isNull,
    );
  });

  test('without a reset time a 20 point drop counts as a reset', () {
    final r = MoriReactions();
    var now = fixedNow;
    r.update(snaps(codex: 40, codexReset: null), now);
    now = now.add(const Duration(seconds: 10));
    expect(
      r.update(snaps(codex: 15, codexReset: null), now)!.text,
      'Codex 한도가 리셋됐어요',
    );
  });

  test('5 s quiet time after an automatic reaction', () {
    final r = MoriReactions();
    var now = fixedNow;
    r.update(snaps(codex: 30), now);
    now = now.add(const Duration(seconds: 1));
    expect(r.update(snaps(codex: 60), now), isNotNull);
    now = now.add(const Duration(seconds: 2));
    expect(r.update(snaps(codex: 85), now), isNull);
  });

  test('stale samples, service changes and suppression never react', () {
    final r = MoriReactions();
    var now = fixedNow;
    r.update(snaps(codex: 30), now);
    now = now.add(const Duration(seconds: 10));
    expect(
      r.update(snaps(codex: 60, claudeStatus: SnapshotStatus.stale), now),
      isNull,
    );
    now = now.add(const Duration(seconds: 10));
    expect(
      r.update({ProviderId.codex: snaps(codex: 90)[ProviderId.codex]!}, now),
      isNull,
    );
    now = now.add(const Duration(seconds: 10));
    expect(r.update(snaps(codex: 10), now, suppressed: true), isNull);
  });
}
