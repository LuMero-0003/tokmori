import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tokmori_core/tokmori_core.dart';

import '../shared/clock_state.dart';
import '../shared/mori.dart';
import '../shared/mori_lines.dart';
import '../shared/mori_reaction.dart';
import '../shared/provider_meta.dart';
import '../shared/usage_lines.dart';
import 'phone_copy.dart';
import 'phone_state.dart';

/// What Mori can go by on the phone. Only with [current] values does it
/// talk about usage; every other state has [lines] of its own, the first
/// of which answers a tap.
enum PhoneMoriState {
  unlinked(['안녕하세요, 모리예요! PC와 연결해 주세요', 'PC의 토큰모리에서 연결 코드를 보여 줄 거예요']),
  gone(['PC와 연결이 끊어졌어요. 다시 이어 주세요', 'PC 소식이 끊겼어요. 다시 만나고 싶어요']),
  loading(['PC 소식을 가져오는 중이에요']),
  offline(['인터넷이 끊겨서 새 소식을 못 받아요', '인터넷이 돌아오면 다시 가져올게요']),
  rateLimited(['GitHub가 잠깐 쉬래요. 조금 뒤에 가져올게요', '서두르지 말고 잠깐 기다려요']),
  newer(['앱을 업데이트해야 PC 소식을 읽을 수 있어요', 'PC가 저보다 새 버전이에요. 저도 바꿔 주세요']),
  unreadable(['PC가 보낸 소식을 못 읽었어요', '조금 뒤에 다시 읽어 볼게요']),
  old([
    'PC 소식이 뜸해요. 지금 값은 저도 몰라요',
    'PC가 켜져 있는지 봐 줄래요?',
    '이전 값만 들고 있어요. 새 소식 기다려요',
  ]),

  /// The PC is there, but got no new values itself.
  stale(['PC도 새 값을 못 받았어요. 이전 값만 있어요', 'PC가 새 값을 받으면 알려 줄게요']),
  waiting(['리셋 시각이 지났어요. PC 소식을 기다려요', 'PC가 갱신하면 새 값이 보여요']),
  empty(['PC에서 받은 사용량이 아직 없어요']),
  current([]);

  const PhoneMoriState(this.lines);
  final List<String> lines;
}

PhoneMoriState phoneMoriState(PhoneLinkState s, DateTime now) {
  if (s.link == null) return PhoneMoriState.unlinked;
  switch (s.problem) {
    case PhoneProblem.gone:
      return PhoneMoriState.gone;
    case PhoneProblem.offline:
      return PhoneMoriState.offline;
    case PhoneProblem.rateLimited:
      return PhoneMoriState.rateLimited;
    case PhoneProblem.newer:
      return PhoneMoriState.newer;
    case PhoneProblem.unreadable:
      return PhoneMoriState.unreadable;
    // The values are there all the same.
    case PhoneProblem.unsaved || null:
  }
  final payload = s.payload;
  if (payload == null) return PhoneMoriState.loading;
  if (phoneIsOld(payload.uploadedAt, now)) return PhoneMoriState.old;
  final snaps = _snapshots(payload).values;
  final windows = [
    for (final s in snaps)
      if (_current(s)) ...s.windows,
  ];
  if (windows.isEmpty) {
    return snaps.any((s) => _readable(s) && s.windows.isNotEmpty)
        ? PhoneMoriState.stale
        : PhoneMoriState.empty;
  }
  return windows.any((w) => _passed(w, now))
      ? PhoneMoriState.waiting
      : PhoneMoriState.current;
}

/// The PC's rule (`moriStageFor`) for what still holds at [now]: nothing of
/// old values (the upload's, or a service's that the PC got no new ones
/// of), and no limit whose reset has passed. Nothing left: calm.
/// The home-screen widget follows it too (`WidgetRules.mood`).
MoriStage phoneMoriStage(
  Iterable<ProviderSnapshot> snaps,
  DateTime now, {
  required DateTime uploadedAt,
}) => phoneIsOld(uploadedAt, now)
    ? MoriStage.calm
    : moriStageFor([
        for (final s in snaps)
          if (_current(s)) _ahead(s, now),
      ]);

/// What Mori says when a card is tapped: as on the PC, of the limits whose
/// reset is still ahead. An old value is told as on the card, and named so
/// ("이전 값").
String phoneCardLine(
  ProviderSnapshot snap,
  DateTime now, {
  required DateTime uploadedAt,
  bool showRemaining = false,
}) {
  var s = _ahead(snap, now);
  if (_readable(s)) {
    if (s.windows.isEmpty && snap.windows.isNotEmpty) {
      return '${providerName(s.provider)} 리셋 시각이 지났어요 · $phoneResetPassed';
    }
    // Says "이전 값".
    if (phoneIsOld(uploadedAt, now)) {
      s = s.copyWith(status: SnapshotStatus.stale);
    }
  }
  return providerSummary(
    s.provider,
    s,
    now,
    showRemaining: showRemaining,
    copyOf: phoneStatusCopy,
  );
}

bool _readable(ProviderSnapshot s) =>
    s.status == SnapshotStatus.ok || s.status == SnapshotStatus.stale;

/// Its values are the PC's latest.
bool _current(ProviderSnapshot s) => s.status == SnapshotStatus.ok;

bool _passed(UsageWindow w, DateTime now) =>
    formatCountdown(w.resetAt, now) == resetPassedText;

ProviderSnapshot _ahead(ProviderSnapshot s, DateTime now) => s.copyWith(
  windows: [
    for (final w in s.windows)
      if (!_passed(w, now)) w,
  ],
);

Map<ProviderId, ProviderSnapshot> _snapshots(SyncPayload? payload) => {
  if (payload != null)
    for (final MapEntry(key: id, value: e) in payload.providers.entries)
      id: phoneSnapshot(id, e, uploadedAt: payload.uploadedAt),
};

/// Idle lines that are not for the phone: Mori does not watch the limits
/// here, has no window corner, and cannot be petted.
const phoneMoriSkips = {
  '한도는 제가 지켜보고 있을게요',
  '창문 구석이 제일 아늑해',
  '제 볼 만져 볼래요? 말랑해요',
};

/// Idle lines that sound as if Mori knew how many tokens are left.
const phoneMoriSkipsWithoutNumbers = {'오늘 날씨는 토큰 맑음이에요', '토큰 하나, 둘, 셋… 다 있다'};

/// The PC dashboard's Mori, in a row of the phone's list.
class PhoneMori extends ConsumerStatefulWidget {
  const PhoneMori({super.key});

  @override
  ConsumerState<PhoneMori> createState() => PhoneMoriRow();
}

class PhoneMoriRow extends ConsumerState<PhoneMori> {
  static const _height = 72.0;

  final _chatter = MoriChatter();
  late final _reactions = MoriReactions(chatter: _chatter);
  MoriReaction? _reaction;
  MoriSay? _say;
  int _sayIds = 0;
  Timer? _idle;

  /// At the next reset: until the clock's next tick Mori would still quote
  /// a limit that has just passed.
  Timer? _reset;

  @override
  void initState() {
    super.initState();
    _reactions.update(
      _snapshots(ref.read(phoneLinkProvider).payload),
      ref.read(clockProvider)().toUtc(),
      suppressed: true,
    );
  }

  @override
  void dispose() {
    _idle?.cancel();
    _reset?.cancel();
    super.dispose();
  }

  PhoneMoriState _state(DateTime now) =>
      phoneMoriState(ref.read(phoneLinkProvider), now);

  /// At least half of Mori is in the list's view, and the [whole] row with
  /// the bubble's room when asked: a bubble would otherwise not be seen.
  bool _inView({bool whole = false}) {
    final row = context.findRenderObject();
    final list = Scrollable.maybeOf(context)?.context.findRenderObject();
    if (row is! RenderBox || list is! RenderBox) return false;
    final top = row.localToGlobal(Offset.zero, ancestor: list).dy;
    final middle = top + row.size.height - _height / 2;
    return (whole ? top >= 0 : middle > 0) && middle < list.size.height;
  }

  /// Tells the tapped card's usage.
  void tell(ProviderSnapshot snap) {
    final payload = ref.read(phoneLinkProvider).payload;
    if (payload == null || !_inView()) return;
    setState(
      () => _say = MoriSay(
        ++_sayIds,
        phoneCardLine(
          snap,
          ref.read(clockProvider)().toUtc(),
          uploadedAt: payload.uploadedAt,
          showRemaining: ref.read(phoneSettingsProvider).showRemaining,
        ),
        userAsked: true,
      ),
    );
  }

  void _onLink(PhoneLinkState? before, PhoneLinkState s) {
    if (identical(before?.payload, s.payload)) return;
    final now = ref.read(clockProvider)().toUtc();
    final r = _reactions.update(
      _snapshots(s.payload),
      now,
      suppressed:
          !ref.read(appVisibleProvider) ||
          !_inView(whole: true) ||
          phoneMoriState(s, now) != PhoneMoriState.current,
    );
    if (r != null) setState(() => _reaction = r);
  }

  void _syncIdle(bool visible) {
    if (!visible) {
      _idle?.cancel();
      _idle = null;
      return;
    }
    if (_idle?.isActive ?? false) return;
    _idle = Timer(_chatter.nextIdleDelay(), () {
      _idle = null;
      if (!mounted) return;
      if (_inView(whole: true)) say(_idleLine());
      _syncIdle(ref.read(appVisibleProvider));
    });
  }

  void _syncReset(Iterable<ProviderSnapshot> snaps, DateTime now) {
    _reset?.cancel();
    final soon = now.add(NowTicker.period);
    final next = [
      for (final s in snaps)
        for (final w in s.windows)
          if (w.resetAt case final at?
              when at.isAfter(now) && !at.isAfter(soon))
            at,
    ];
    if (next.isEmpty) return;
    final at = next.reduce((a, b) => a.isBefore(b) ? a : b);
    _reset = Timer(at.difference(now), () {
      if (mounted) setState(() {});
    });
  }

  void say(String line) => setState(() => _say = MoriSay(++_sayIds, line));

  String _idleLine() {
    final now = ref.read(clockProvider)();
    final state = _state(now.toUtc());
    final current = state == PhoneMoriState.current;
    final payload = ref.read(phoneLinkProvider).payload;
    return _chatter.idleLine(
      payload == null
          ? MoriStage.calm
          : phoneMoriStage(
              _snapshots(payload).values,
              now.toUtc(),
              uploadedAt: payload.uploadedAt,
            ),
      now.toLocal(),
      own: current ? null : state.lines,
      without: {
        ...phoneMoriSkips,
        if (!current) ...phoneMoriSkipsWithoutNumbers,
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(phoneLinkProvider, _onLink);
    _syncIdle(ref.watch(appVisibleProvider));
    final link = ref.watch(phoneLinkProvider);
    ref.watch(nowProvider);
    final now = ref.read(clockProvider)().toUtc();
    final payload = link.payload;
    final snaps = _snapshots(payload);
    _syncReset(snaps.values, now);
    final state = phoneMoriState(link, now);
    final showRemaining = ref.watch(
      phoneSettingsProvider.select((s) => s.showRemaining),
    );
    // Without cards to go by there is no mood either.
    final shown = payload != null && state != PhoneMoriState.gone;
    final old = shown && phoneIsOld(payload.uploadedAt, now);
    return Semantics(
      button: true,
      label: '모리',
      child: Mori(
        stage: shown
            ? phoneMoriStage(snaps.values, now, uploadedAt: payload.uploadedAt)
            : MoriStage.calm,
        summary: state == PhoneMoriState.current
            ? moriSummary(
                {
                  for (final e in snaps.entries)
                    if (_current(e.value)) e.key: e.value,
                },
                now,
                showRemaining: showRemaining,
              )
            : state.lines.first,
        height: _height,
        bubbleRoom: true,
        opacity: old ? 0.6 : 1,
        lookUpKey: latestFetch(snaps.values),
        reaction: _reaction,
        say: _say,
        pokeLine: _chatter.pokeLine,
      ),
    );
  }
}
