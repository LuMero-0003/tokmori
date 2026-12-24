import 'dart:math' as math;

import 'package:tokmori_core/tokmori_core.dart';

/// What Mori says besides usage: a hamster who keeps tokens in its cheeks.
/// Short (at most two bubble lines), Korean, no emoji. Most lines are said
/// to the user (해요체); [mutter] is Mori talking to itself (반말). Mori
/// knows only how full its cheeks are and the time of day, never what the
/// user is doing.
abstract final class MoriLines {
  /// Now and then, with nothing else to say: to the user.
  static const idle = [
    '오늘도 와 줘서 반가워요',
    '심심하면 저를 눌러 보세요',
    '어깨 한번 쭉 펴 보세요',
    '물 한 잔 마시고 와요. 기다릴게요',
    '눈 좀 쉬어 줘요. 먼 데 한번 봐요',
    '저 여기 있어요! 잊지 마세요',
    '같이 있어서 든든해요',
    '토큰은 제가 볼에 잘 챙겨 둘게요',
    '무리하지 말고 천천히 해요',
    '쉬는 것도 일이에요. 잠깐 쉬어요',
    '모리는 언제나 응원하고 있어요',
    '해바라기씨 하나 나눠 줄까요?',
    '창 밖에 뭐 재밌는 거 있어요?',
    '오늘 기분은 어때요?',
    '한도는 제가 지켜보고 있을게요',
    '제 볼 만져 볼래요? 말랑해요',
    '자세 한번 고쳐 앉아 봐요',
    '숨 한번 크게 쉬어 봐요',
    '오늘도 잘하고 있어요',
    '배고프면 간식 먹고 와요',
    '저 귀엽죠? 알고 있어요',
    '필요하면 언제든 불러요',
    '조용하네요. 옆에 있을게요',
    '버그는 제가 망 볼게요',
    '빨리 말고 천천히 가요',
    '오늘 날씨는 토큰 맑음이에요',
  ];

  /// Mori to itself.
  static const mutter = [
    '볼 주머니 정리 중… 이건 여기',
    '해바라기씨 어디 숨겨 뒀더라…',
    '토큰 하나, 둘, 셋… 다 있다',
    '쳇바퀴 한 바퀴만 돌고 올까…',
    '수염 손질 끝. 오늘도 반짝반짝',
    '으아, 기지개 켜니까 개운해',
    '발바닥이 좀 시리네…',
    '귀 쫑긋! …아무것도 아니었네',
    '낮잠 한 숨만… 아냐, 참자',
    '등 털이 살짝 눌렸네…',
    '창문 구석이 제일 아늑해',
    '꼬리는 짧아도 마음은 길지',
    '물 한 모금… 시원하다',
    '쳇바퀴는 잠시 휴업이야',
    '볼 빵빵 연습… 하나, 둘',
    '해바라기씨는 비상식량이야',
  ];

  /// Idle lines that fit how full the cheeks are.
  static const stage = <MoriStage, List<String>>{
    MoriStage.calm: [
      '볼이 홀쭉해요. 아직 여유 있어요',
      '토큰 넉넉해요. 마음껏 써요',
      '가벼운 볼로 산책 다녀올게요',
    ],
    MoriStage.puffed: [
      '볼이 좀 차올랐어요. 천천히 가요',
      '조금 빵빵해요. 살살 써 줘요',
      '볼이 무거워지고 있어요',
    ],
    MoriStage.bursting: [
      '볼이 터질 것 같아요! 아껴 줘요',
      '더 넣으면 볼이 펑 할지도 몰라요',
      '숨 참는 중이에요. 아껴 써 주세요',
    ],
    MoriStage.asleep: [
      '볼이 꽉 차서 잠깐 잘게요… 쿨쿨',
      '리셋되면 깨워 주세요… 음냐',
      '음냐… 해바라기씨 백 개…',
    ],
  };

  /// By local hour: morning, afternoon, evening, night.
  static const morning = ['좋은 아침이에요! 아침은 먹었어요?', '같이 기지개부터 켜요', '오늘도 잘 부탁해요'];
  static const afternoon = ['점심은 맛있게 먹었어요?', '오후엔 졸리죠? 저도요', '물 한 잔 마시고 해요'];
  static const evening = [
    '저녁이에요. 오늘도 수고 많았어요',
    '저녁은 챙겨 먹었어요?',
    '노을 보면서 같이 쉬어요',
  ];
  static const night = [
    '밤이 깊었어요. 너무 늦게 자지 마요',
    '햄스터는 밤이 제일 신나요',
    '졸리면 내일 해도 괜찮아요',
  ];

  /// After a limit resets; `{name}` is the service.
  static const reset = [
    '{name} 한도가 리셋됐어요. 다시 써도 돼요',
    '{name} 리셋! 볼이 다시 홀쭉해졌어요',
    '{name} 리셋됐어요. 새 토큰 챙겨 왔어요',
  ];

  /// When usage goes up a stage.
  static const rising = [
    '한도가 줄었어요. 살살 써요',
    '볼이 점점 차올라요. 천천히 가요',
    '한도가 줄었어요. 알고 있죠?',
  ];

  /// When the cheeks are full (a limit is used up).
  static const full = ['한도를 다 썼어요. 리셋까지 쉬어 가요', '볼이 꽉 찼어요. 한도를 다 썼어요'];

  /// When usage goes down a stage.
  static const easing = ['여유가 생겼어요. 다시 써도 돼요', '휴, 볼이 가벼워졌어요'];

  /// After the user pets Mori (right click on the dashboard).
  static const petted = [
    '헤헤, 쓰다듬어 줘서 고마워요',
    '기분 좋아요! 또 해 줘요',
    '머리가 쓱쓱, 행복해요',
    '볼까지 말랑해졌어요',
    '오늘 제일 기쁜 순간이에요',
  ];

  /// Added under the summary when Mori is clicked again and again.
  static const poked = [
    '간지러워요!',
    '그만 눌러요, 볼 터져요',
    '히히, 한 번 더 할래요?',
    '제 볼 말랑하죠?',
    '어지러워요… 살살요',
  ];
}

/// Picks Mori's lines: random, but never the same line twice in a row.
/// Pass [random] in tests.
class MoriChatter {
  MoriChatter({math.Random? random}) : _random = random ?? math.Random();

  final math.Random _random;
  String? _last;

  /// Taps on Mori this close together count as "again and again".
  static const pokeWindow = Duration(seconds: 4);

  /// From the third quick tap on.
  static const pokeFrom = 3;

  /// Shortest and longest pause between idle lines.
  static const minIdle = Duration(minutes: 2);
  static const maxIdle = Duration(minutes: 5);

  String pick(List<String> pool) {
    if (pool.isEmpty) return '';
    if (pool.length == 1) return _last = pool.first;
    String line;
    do {
      line = pool[_random.nextInt(pool.length)];
    } while (line == _last);
    return _last = line;
  }

  /// Time-of-day lines for the local [hour].
  static List<String> forHour(int hour) => switch (hour) {
    >= 5 && < 11 => MoriLines.morning,
    >= 11 && < 17 => MoriLines.afternoon,
    >= 17 && < 22 => MoriLines.evening,
    _ => MoriLines.night,
  };

  /// A line for a quiet moment: mostly to the user, sometimes to itself,
  /// about the cheeks ([stage]) or the time of day ([localNow]). The phone
  /// passes [own] lines to say instead of the stage's when it cannot tell
  /// how full the cheeks are, and leaves some [without].
  String idleLine(
    MoriStage stage,
    DateTime localNow, {
    List<String>? own,
    Set<String> without = const {},
  }) {
    final about = own ?? MoriLines.stage[stage]!;
    final roll = _random.nextDouble();
    final pool =
        own != null || stage == MoriStage.asleep || stage == MoriStage.bursting
        // Full cheeks matter more than small talk.
        ? (roll < 0.6
              ? about
              : roll < 0.85
              ? MoriLines.idle
              : MoriLines.mutter)
        : roll < 0.45
        ? MoriLines.idle
        : roll < 0.6
        ? MoriLines.mutter
        : roll < 0.8
        ? about
        : forHour(localNow.hour);
    return pick(
      without.isEmpty
          ? pool
          : [
              for (final l in pool)
                if (!without.contains(l)) l,
            ],
    );
  }

  /// The pause before the next idle line, [minIdle]..[maxIdle].
  Duration nextIdleDelay() {
    final span = maxIdle - minIdle;
    return minIdle +
        Duration(
          milliseconds: (_random.nextDouble() * span.inMilliseconds).round(),
        );
  }

  /// The extra line for the [taps]-th quick tap, or null before
  /// [pokeFrom].
  String? pokeLine(int taps) => taps < pokeFrom ? null : pick(MoriLines.poked);

  String pettedLine() => pick(MoriLines.petted);

  String resetLine(String name) =>
      pick(MoriLines.reset).replaceAll('{name}', name);
  String risingLine() => pick(MoriLines.rising);
  String fullLine() => pick(MoriLines.full);
  String easingLine() => pick(MoriLines.easing);
}
