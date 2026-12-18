# Tokenmori 모리 픽셀 애니메이션 보고서

**4단계 23클립, 원본 102프레임과 호환용 8개를 배율별로 만들었습니다.** 세 단계 모두 걸음 6개 전환에서 머리·몸통·발이 독립적으로 움직였습니다. 불투명 픽셀 수의 최대 편차는 3.03%입니다.

[보고서 원본](design/codex_pixel_anim_report.md) · [전체 포즈 시트](design/mori_pixel/contact_sheet.png)

| 단계 | 애니메이션 미리보기 | 걸음 잔상 |
|---|---|---|
| calm | [쇼릴 GIF](design/mori_pixel/preview/calm_showreel.gif) | [Onion skin](design/mori_pixel/preview/onion_calm_walk.png) |
| puffed | [쇼릴 GIF](design/mori_pixel/preview/puffed_showreel.gif) | [Onion skin](design/mori_pixel/preview/onion_puffed_walk.png) |
| bursting | [쇼릴 GIF](design/mori_pixel/preview/bursting_showreel.gif) | [Onion skin](design/mori_pixel/preview/onion_bursting_walk.png) |
| asleep | [쇼릴 GIF](design/mori_pixel/preview/asleep_showreel.gif) | — |

## 1. 원인과 구조

기존에는 머리부터 가슴까지 한 장으로 움직이고 아래 다섯 줄만 바뀌었습니다. 대기는 한 장이었고 수면도 몸 전체를 옮겼습니다.

`design/mori_pixel/build_sprites.py`에서 손으로 쓴 행 데이터를 몸통·머리·양쪽 귀·단계별 볼·앞발·양쪽 뒷발·눈·흰 줄·반짝임·기호로 나눴습니다.

프레임마다 형태, 좌표, 시간, 보정 픽셀을 지정합니다. 먼 귀와 먼 발부터 몸통, 앞발, 머리, 볼, 가까운 귀와 발을 합성하고 얼굴 세부를 넣은 뒤 외곽선과 땀·Z를 그립니다. `compose()`가 검사용 부위 마스크도 반환합니다.

## 2. 최종 포즈와 시간

표는 재생 순서입니다. 좌표는 오른쪽·아래가 양수이고 생략한 부위는 기본형 (0,0)입니다.

시간 세 값은 calm / puffed / bursting 순입니다. bursting은 머리·눈·귀가 기본 1px 낮고 가까운 귀가 1px 오른쪽입니다. 한 앞발의 기본 위치 보정은 각각 (0,0), (-3,1), (-6,3), 모은 두 발은 (0,0), (-2,1), (-4,2)입니다.

### 걷기

| walk 반복 | ms | 몸통 | 머리 / 눈 y | 양 귀 / 볼 y | 앞발 | 뒷발 근·원 x |
|---|---|---|---|---|---|---|
| 접지 A | 100/110/140 | 중립 | (0,0) / 0 | 뒤 +1 / +1 | (1,-1) | 10·16 |
| 하강 A | 90/110/120 | 압축 | (1,0) / 0 | 앞 0 / 반동 0 | (0,0) | 7↑·14 |
| 통과 A | 140/150/190 | 신장 | (1,1) / 1 | 기본 / 0 | (-1,0) | 9↑·12 |
| 접지 B | 100/110/140 | 중립 | (0,0) / 0 | 뒤 +1 / +1 | (-1,0) | 16·10 |
| 하강 B | 90/110/120 | 압축 | (1,0) / 0 | 앞 0 / 반동 0 | (0,0) | 14·7↑ |
| 통과 B | 140/160/190 | 신장 | (1,1) / 1 | 기본 / 0 | (1,-1) | 12·10↑ |

↑는 들린 발입니다. 접지한 발끝은 매 장 2px 후퇴하고 x=10에서 뒤꿈치를 폅니다.

몸통 폭은 17→18→16px, 머리는 몸보다 한 장 늦게 내려갑니다. 큰 볼은 홍조까지 2px 출렁이고 땀의 y는 0·0·1·1·2·2입니다.

| 단계 | 한 바퀴 | 평균 프레임 시간 |
|---|---:|---:|
| calm | 660ms | 110ms |
| puffed | 750ms | 125ms |
| bursting | 900ms | 150ms |

### 나머지 클립

| 클립 | 장수·재생 | 프레임별 ms | 부위별 변화 |
|---|---|---|---|
| idle | 6 반복 | 300 180 200 280 180 180 | 몸 기본·중간·흡기·흡기·중간·기본. 머리와 눈 y 0 0 0 -1 -1 0. 양 귀는 5번째, 가까운 귀는 6번째까지 -1. 끝에 코 한 칸 색 변화 |
| blink | 3 단발 | 60 90 60 | idle 0에서 반감기·감기·반감기 |
| fidget | 8 단발 | 70 100 60 120 80 70 100 180 | 가까운 귀 뒤 +1·앞 -1 두 번. 코 y 0 0 0 0 -1 0 -1 0 |
| lookup_in | 3 단발 | 80 100 130 | 몸 압축·중간·신장. 머리 y +1 -1 0, 마지막은 코를 3px 올린 새 그림. 눈 y +1 -1 -2, 볼 y 0 -1 -2. 앞발 기본·-1·모음, 귀 기본·뒤·뒤 -1 |
| lookup_hold | 2 반복 | 360 300 | 신장·흡기, 위쪽 눈 (-1,-2)과 반짝임 1칸·2칸, 귀 뒤, 볼 -2, 두 앞발 모음 |
| lookup_out | 2 단발 | 110 180 | 중간 몸, 위쪽 머리 +1, 눈 (-1,-1), 볼 -1, 모은 발 +1에서 idle 0 복귀 |
| sleep | 8 반복 | 420 300 280 300 420 300 280 260 | 등 낮음·중간·높음·높음·높음·중간·중간·낮음. 귀 y 0 0 0 -1 -1 -1 0 0. Z 세 개는 (1,-1)씩 이동하며 3·4·5px로 성장 후 재생성 |
| sleep_twitch | 4 단발 | 80 100 90 180 | 귀 y +1 -1 0 0, 가까운 발 x 0 0 -1 0. sleep 0 복귀 |

## 3. 검토와 수정

**1차 — 외곽선과 볼 연결**

첫 렌더의 큰 볼과 코 사이 틈을 메우고 귀 밑의 두꺼운 선을 정리했습니다. Z와 땀이 몸에 붙지 않게 간격을 조정하고 큰 볼 위로 들숨이 보이게 등을 다시 그렸습니다.

**2차 — 시선과 동작 가독성**

1배에서 흰 줄에 묻힌 눈빛을 분리하고 위를 보는 눈을 왼쪽으로 한 칸 옮겼습니다. 두 앞발을 모으고 통과 자세의 들린 발을 드러냈습니다. 대기 끝에서 양 귀가 차례로 내려오게 했습니다.

**3차 — 접지와 최종 보정**

접지 마지막에 발이 7px 밀리는 오류를 고쳤습니다. 발끝을 기준으로 다시 맞추고 뒤꿈치를 따로 그렸습니다. 수면 발과 등 경계도 정리했습니다.

## 4. 검증

지정 venv의 Store Python 경로가 없어 로컬 Python 3.12.14와 Pillow 13.0.0을 사용했습니다.

```text
C:\Users\<user>\.cache\codex-runtimes\codex-primary-runtime\dependencies\python\python.exe
```

`verify.py` 최종 출력입니다.

```text
calm walk: 6/6 non-rigid, head [7, 7, 8, 7, 7, 8], torso [13, 14, 12, 13, 14, 12], step -2
puffed walk: 6/6 non-rigid, head [7, 7, 8, 7, 7, 8], torso [13, 14, 12, 13, 14, 12], step -2
bursting walk: 6/6 non-rigid, head [8, 8, 9, 8, 8, 9], torso [13, 14, 12, 13, 14, 12], step -2
PASS: 23 clips, 102 frames + 8 aliases per scale, exact x8, 11 colors, binary alpha, y=30, outlines, clusters, volume 3.03% max, eyes, feet, seams, loops, manifests, sheets, 31 GIFs, 5 icon sets.
```

기존 4장 고정 높이·시간 검사는 새 부위별 높이와 매니페스트 시간으로 교체했습니다. 수면은 Z가 세 개라 몸 포함 4개 연결 요소를 검사합니다.

올려다보기의 단발 경계는 실제로 이어지는 `idle → in → hold → out → idle` 기준입니다. GIF에서 같은 그림이 연속되면 합산 시간을 검사합니다.

## 5. 앱 연동

### 파일

- [native/manifest.json](design/mori_pixel/native/manifest.json) — 32×32 원본
- [x8/manifest.json](design/mori_pixel/x8/manifest.json) — 256×256 확대본
- [build_sprites.py](design/mori_pixel/build_sprites.py) — 생성 코드
- [verify.py](design/mori_pixel/verify.py) — 자동 검증
- [ANIMATION.md](design/mori_pixel/ANIMATION.md) — 작화 전 포즈 계획과 수정 기록

두 매니페스트의 `clips[stage][clip].frames`에서 같은 폴더의 `file`과 `ms`를 순서대로 읽습니다.

**walk 파일 번호는 `0, 4, 1, 2, 5, 3` 순서입니다.** 기존 0~3 파일이 새 포즈 0·2·3·5를 유지하도록 정했습니다. 추가한 `aliases`에는 단계별 idle과 asleep_walk 0~3이 있습니다.

### 권장 상태 머신

| 동작 | 재생 조건 |
|---|---|
| idle | 기본 반복 |
| blink | 3~6초 무작위 간격 |
| fidget | 12~25초 무작위 간격 |
| lookup | 30~60초 무작위 간격 또는 사용량 갱신 |
| walk | 배회 중 반복 |
| sleep | 수면 중 반복 |
| sleep_twitch | 수면 중 가끔 단발 재생 |

대기 중 단발 동작은 루프 경계에서 시작합니다. `lookup_hold`를 원하는 만큼 반복한 뒤 `lookup_out`으로 복귀합니다.

## 6. 남은 확인 사항

자동 검증은 통과했습니다. 실제 앱 재생은 확인하지 않았습니다.

특히 다음 두 가지는 사람 눈으로 최종 확인이 필요합니다.

- 1배 크기에서 큰 볼 위의 시선과 모은 앞발이 충분히 구분되는지
- 프레임 시간이 달라도 앱이 매 장 2px씩 전진해 발이 미끄러지지 않는지

`app/`, `packages/`, 기존 트레이·앱 아이콘은 변경하지 않았으며 Git 작업도 수행하지 않았습니다.