import 'dart:math' as math;

import 'package:tokmori_core/tokmori_core.dart';

/// What Mori says besides usage: a hamster who keeps tokens in its cheeks.
/// Short (at most two bubble lines), Korean, no emoji.
abstract final class MoriLines {
  /// Now and then, with nothing else to say.
  static const idle = [
    '볼 주머니 정리 중이에요',
    '토큰은 볼에 넣어 두면 든든해요',
    '해바라기씨 하나만 더 있으면 좋겠어요',
    '오늘도 볼이 말랑말랑해요',
    '쳇바퀴 한 바퀴 돌고 올게요',
    '수염 손질 끝! 반짝반짝해요',
    '여기 따뜻해서 좋아요',
    '토큰 하나, 둘, 셋… 다 있어요',
    '창문 구석이 제일 아늑해요',
    '꼬리는 짧아도 마음은 길어요',
    '심심하면 저를 눌러 보세요',
    '볼 빵빵 연습 중이에요',
    '오늘 코드는 잘 돌아가나요?',
    '버그는 제가 망 볼게요',
    '방금 기지개 켰어요',
    '조용하네요. 잠깐 졸아도 될까요?',
    '해바라기씨는 비상식량이에요',
    '토큰 냄새가 솔솔 나요',
    '발바닥이 좀 시려요',
    '귀 쫑긋! 뭔가 들렸어요',
    '모리는 세상에서 제일 작은 경비원이에요',
    '오늘의 목표는 볼 반만 채우기예요',
    '열심히 일하는 모습 멋져요',
    '물 한 모금 마시고 왔어요',
    '저 지금 귀여운 척하는 중이에요',
    '터미널 소리가 자장가 같아요',
    '빨리 감기 말고 천천히 가요',
    '쉬는 것도 일이에요',
    '토큰은 모으는 맛이에요',
    '등 털이 살짝 눌렸어요',
    '창 밖에 뭐 재밌는 거 있어요?',
    '킁킁, 새 커밋 냄새가 나요',
    '저 여기 있어요! 잊지 마세요',
    '볼이 무거우면 잠깐 쉬어 가요',
    '오늘도 무사히 굴러가는 중이에요',
    '해바라기씨 숨겨 둔 곳 비밀이에요',
    '쳇바퀴는 잠시 휴업이에요',
    '눈 깜빡깜빡, 화면 잘 보고 있어요',
    '어깨 한번 펴 보세요',
    '모리는 응원 담당이에요',
    '작은 볼에 큰 꿈을 담아요',
    '오늘 날씨는 토큰 맑음이에요',
  ];

  /// Idle lines that fit how full the cheeks are.
  static const stage = <MoriStage, List<String>>{
    MoriStage.calm: ['볼이 홀쭉해서 아직 여유로워요', '토큰 넉넉해요. 마음껏 써요', '가벼운 볼로 산책 중이에요'],
    MoriStage.puffed: ['볼이 좀 차올랐어요', '조금 빵빵해요. 천천히 가요', '볼이 무거워지기 시작했어요'],
    MoriStage.bursting: [
      '볼이 터질 것 같아요!',
      '더 넣으면 볼이 펑 할지도 몰라요',
      '숨 참는 중이에요. 아껴 써 주세요',
    ],
    MoriStage.asleep: [
      '볼이 꽉 차서 잠깐 잘게요… 쿨쿨',
      '리셋되면 깨워 주세요… 음냐',
      '꿈에서 해바라기씨를 세고 있어요',
    ],
  };

  /// By local hour: morning, afternoon, evening, night.
  static const morning = [
    '좋은 아침이에요! 볼 스트레칭부터 해요',
    '아침엔 해바라기씨 한 알이 최고예요',
    '오늘도 잘 부탁해요',
  ];
  static const afternoon = ['점심은 맛있게 먹었어요?', '오후엔 살짝 졸려요', '물 한 잔 마시고 해요'];
  static const evening = [
    '저녁이에요. 오늘도 수고했어요',
    '노을 보면서 볼 정리 중이에요',
    '저녁엔 쳇바퀴가 잘 돌아가요',
  ];
  static const night = [
    '밤이 깊었어요. 너무 늦게 자지 마요',
    '햄스터는 밤이 제일 신나요',
    '야행성 모리 출동이에요',
  ];

  /// After a limit resets; `{name}` is the service.
  static const reset = [
    '{name} 한도가 리셋됐어요',
    '{name} 리셋! 볼이 다시 홀쭉해요',
    '{name} 리셋됐어요. 새 토큰 냠냠',
  ];

  /// When usage goes up a stage.
  static const rising = ['한도가 줄었어요', '볼이 점점 차올라요', '한도가 줄었어요. 살살 써요'];

  /// When the cheeks are full (a limit is used up).
  static const full = ['한도를 다 썼어요', '볼이 꽉 찼어요. 한도를 다 썼어요'];

  /// When usage goes down a stage.
  static const easing = ['여유가 생겼어요', '휴, 볼이 좀 가벼워졌어요'];

  /// Added under the summary when Mori is clicked again and again.
  static const poked = [
    '간지러워요!',
    '그만 눌러요, 볼 터져요',
    '히히, 한 번 더?',
    '저 말랑하죠?',
    '어지러워요…',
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

  /// A line for a quiet moment: mostly idle chatter, sometimes about the
  /// cheeks ([stage]) or the time of day ([localNow]).
  String idleLine(MoriStage stage, DateTime localNow) {
    final roll = _random.nextDouble();
    final pool = stage == MoriStage.asleep || stage == MoriStage.bursting
        // Full cheeks matter more than small talk.
        ? (roll < 0.6 ? MoriLines.stage[stage]! : MoriLines.idle)
        : roll < 0.6
        ? MoriLines.idle
        : roll < 0.8
        ? MoriLines.stage[stage]!
        : forHour(localNow.hour);
    return pick(pool);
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

  String resetLine(String name) =>
      pick(MoriLines.reset).replaceAll('{name}', name);
  String risingLine() => pick(MoriLines.rising);
  String fullLine() => pick(MoriLines.full);
  String easingLine() => pick(MoriLines.easing);
}
