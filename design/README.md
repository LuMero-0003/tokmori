# Tokmori 디자인 시안

[라이트 대시보드](mockups/dashboard_light.png) · [다크 대시보드](mockups/dashboard_dark.png) · [안드로이드](mockups/android_app.png)

내장 ImageGen으로 캐릭터, 아이콘, 화면과 위젯의 기본 이미지를 생성했다. 시트에서 개별 프레임을 분리하고 크기와 기준선을 맞췄다. 링과 수치, 카드 범례는 별도로 조판했다. 사용량과 리셋 시간은 예시다. 가장 높은 사용량이 Codex 87%여서 모리는 3단계다. 생성된 배경과 장식의 색상은 지정한 색과 약간 다를 수 있다.

## 캐릭터 시트

- [mori/concept_A.png](mori/concept_A.png) — 둥근 윤곽과 두 줄무늬로 구분한 플랫 스타일 4단계
- [mori/concept_B.png](mori/concept_B.png) — 부드러운 명암의 치비 스타일 4단계. 3단계 볼에 붉은 선이 보인다.
- [mori/concept_C.png](mori/concept_C.png) — 픽셀 아트풍 4단계. 픽셀 격자 간격은 균일하지 않다.

## A안 스프라이트

256×256 투명 PNG. 오른쪽을 바라본다. walk_0부터 walk_3까지 순서대로 반복한다. 발밑 기준선을 맞췄지만 프레임마다 볼과 발 모양이 조금씩 달라진다. 정지 자세도 발을 약간 벌리고 있다. 실제 앱에서 재생 검증은 하지 않았다.

- [mori/sprites_A/calm_idle.png](mori/sprites_A/calm_idle.png) — 평소 · 정지 자세
- [mori/sprites_A/calm_walk_0.png](mori/sprites_A/calm_walk_0.png) — 평소 · 큰 보폭
- [mori/sprites_A/calm_walk_1.png](mori/sprites_A/calm_walk_1.png) — 평소 · 두 발이 모이는 순간. 앞발이 몸에 가려진다.
- [mori/sprites_A/calm_walk_2.png](mori/sprites_A/calm_walk_2.png) — 평소 · 다음 보폭
- [mori/sprites_A/calm_walk_3.png](mori/sprites_A/calm_walk_3.png) — 평소 · 발을 들어 올리는 순간
- [mori/sprites_A/puffed_idle.png](mori/sprites_A/puffed_idle.png) — 볼이 빵빵한 상태 · 정지 자세
- [mori/sprites_A/puffed_walk_0.png](mori/sprites_A/puffed_walk_0.png) — 볼이 빵빵한 상태 · 큰 보폭
- [mori/sprites_A/puffed_walk_1.png](mori/sprites_A/puffed_walk_1.png) — 볼이 빵빵한 상태 · 두 발이 모이는 순간. 앞발이 몸에 가려진다.
- [mori/sprites_A/puffed_walk_2.png](mori/sprites_A/puffed_walk_2.png) — 볼이 빵빵한 상태 · 다음 보폭
- [mori/sprites_A/puffed_walk_3.png](mori/sprites_A/puffed_walk_3.png) — 볼이 빵빵한 상태 · 발을 들어 올리는 순간
- [mori/sprites_A/bursting_idle.png](mori/sprites_A/bursting_idle.png) — 땀을 흘리며 뒤뚱거리는 상태 · 정지 자세
- [mori/sprites_A/bursting_walk_0.png](mori/sprites_A/bursting_walk_0.png) — 땀을 흘리며 뒤뚱거리는 상태 · 큰 보폭
- [mori/sprites_A/bursting_walk_1.png](mori/sprites_A/bursting_walk_1.png) — 땀을 흘리며 뒤뚱거리는 상태 · 두 발이 모이는 순간. 앞발이 몸에 가려진다.
- [mori/sprites_A/bursting_walk_2.png](mori/sprites_A/bursting_walk_2.png) — 땀을 흘리며 뒤뚱거리는 상태 · 다음 보폭
- [mori/sprites_A/bursting_walk_3.png](mori/sprites_A/bursting_walk_3.png) — 땀을 흘리며 뒤뚱거리는 상태 · 발을 들어 올리는 순간
- [mori/sprites_A/asleep_idle.png](mori/sprites_A/asleep_idle.png) — 잠든 상태 · 웅크린 정지 자세
- [mori/sprites_A/asleep_walk_0.png](mori/sprites_A/asleep_walk_0.png) — 잠든 상태 · 호흡 시작
- [mori/sprites_A/asleep_walk_1.png](mori/sprites_A/asleep_walk_1.png) — 잠든 상태 · 숨을 들이쉼
- [mori/sprites_A/asleep_walk_2.png](mori/sprites_A/asleep_walk_2.png) — 잠든 상태 · 숨을 내쉼
- [mori/sprites_A/asleep_walk_3.png](mori/sprites_A/asleep_walk_3.png) — 잠든 상태 · 몸이 낮아짐

## 앱과 트레이 아이콘

- [icon/app_icon_A.png](icon/app_icon_A.png) — 1024×1024 주황 바탕에 볼을 부풀린 모리
- [icon/app_icon_B.png](icon/app_icon_B.png) — 1024×1024 크림 바탕에 주황 게이지를 두른 모리
- [icon/tray_calm.png](icon/tray_calm.png) — 256×256 투명 얼굴 · 평소
- [icon/tray_puffed.png](icon/tray_puffed.png) — 256×256 투명 얼굴 · 볼이 빵빵한 상태
- [icon/tray_bursting.png](icon/tray_bursting.png) — 256×256 투명 얼굴 · 땀을 흘리며 뒤뚱거리는 상태. 16px에서 땀방울이 작게 보인다.
- [icon/tray_asleep.png](icon/tray_asleep.png) — 256×256 투명 얼굴 · 잠든 상태. 16px에서는 z가 희미하다.

## 화면과 위젯

- [mockups/dashboard_light.png](mockups/dashboard_light.png) — 1800×1120 라이트 화면. 바깥은 5시간, 안쪽은 주간이며 Antigravity는 주간만 표시한다.
- [mockups/dashboard_dark.png](mockups/dashboard_dark.png) — 1800×1120 같은 사용량을 표시한 다크 화면
- [mockups/desktop_widget.png](mockups/desktop_widget.png) — 640×240 반투명 위젯. C, X, A는 Claude, Codex, Antigravity 순서다.
- [mockups/android_app.png](mockups/android_app.png) — 911×1726 세로 카드 3개와 모리를 배치한 앱 화면
- [mockups/android_widget_small.png](mockups/android_widget_small.png) — 540×540 홈 화면 2×2 위젯. 각 서비스의 대표 수치만 표시한다.
- [mockups/android_widget_wide.png](mockups/android_widget_wide.png) — 1080×540 홈 화면 4×2 위젯. 서비스 이름과 주간 링을 함께 표시한다.

<details>
<summary>ImageGen 생성 프롬프트</summary>

A안을 캐릭터 참조로 사용했다. 다크 화면과 안드로이드 앱은 라이트 화면을 참조했다. 빈 카드 영역은 그래프 조판을 위해 확보했다.

**A**

Wide 3:1 horizontal character model sheet on plain warm ivory. Exactly FOUR same-size full-body poses in ONE evenly spaced horizontal row, side view facing RIGHT. Center a single dark brown numeral directly below each pose, 1 2 3 4 in order. No other writing except two z above sleeping hamster. 1 relaxed normal cheeks walking mid-step, 2 round cheeks stuffed FULL like balloons, 3 even more massive bulging cheek about to burst, squeezed shut eye, blue sweat drops and wobble marks waddling, 4 curled up asleep eyes closed with z z. Same hamster throughout. Mori, a tiny golden apricot orange and cream Syrian hamster, bean shaped body and head as one, two little round ears with salmon pink centers, two short chestnut brown stripes on rump, cream muzzle and belly, dark chocolate dot eye, tiny feet, thick smooth espresso outlines. Minimal flat Japanese stationery vector mascot, no gradients.

**B**

Wide 3:1 horizontal character model sheet on plain warm ivory. Exactly FOUR same-size full-body poses in ONE evenly spaced horizontal row, side view facing RIGHT. Center a single dark brown numeral directly below each pose, 1 2 3 4 in order. No other writing except two z above sleeping hamster. 1 relaxed normal cheeks walking mid-step, 2 round cheeks stuffed FULL like balloons, 3 even more massive bulging cheek about to burst, squeezed shut eye, blue sweat drops and wobble marks waddling, 4 curled up asleep eyes closed with z z. Same hamster throughout. Charming pastel soft chibi kawaii illustration. Golden honey hamster with soft fluffy quiff, cream tummy, peach blush, shiny expressive chocolate eyes. Soft gouache shading and luminous rim light, plush volume. Three quarter view.

**C**

Wide 3:1 horizontal character model sheet on plain warm ivory. Exactly FOUR same-size full-body poses in ONE evenly spaced horizontal row, side view facing RIGHT. Center a single dark brown numeral directly below each pose, 1 2 3 4 in order. No other writing except two z above sleeping hamster. 1 relaxed normal cheeks walking mid-step, 2 round cheeks stuffed FULL like balloons, 3 even more massive bulging cheek about to burst, squeezed shut eye, blue sweat drops and wobble marks waddling, 4 curled up asleep eyes closed with z z. Same hamster throughout. Authentic low-res retro pixel art, chunky square visible pixels with stepped edges and limited 8 colour palette, dark purple-brown 1 pixel outline, cinnamon orange and vanilla hamster with white forehead blaze and rosy cheeks, handheld console RPG sprite art.

**sheet**

Use reference as exact character model. Produce transparent PNG GAME SPRITE ATLAS 5 columns × 4 rows = exactly TWENTY isolated little hamsters. Landscape 5:4. Equal square cells invisible grid, centered with generous transparent gutters, no shadows, NO numbers NO text except sleeping z. Copy each reference hamster into a row of FIVE poses each. Every single hamster is side view facing RIGHT. Same size, colors, markings. Column 1 standing idle, column 2 feet striding wide, column 3 feet together passing, column 4 opposite stride, column 5 passing up with front paw raised. Row 1 all FIVE normal calm like reference 1. Row 2 all FIVE puffed big white cheeks like 2. Row 3 all FIVE huge bursting cheeks squeezed eyes with blue sweat like 3. Row 4 all FIVE curled up sleeping like 4, breathing in then out gently, two tiny z over each. No overlaps. Mori, a tiny golden apricot orange and cream Syrian hamster, bean shaped body and head as one, two little round ears with salmon pink centers, two short chestnut brown stripes on rump, cream muzzle and belly, dark chocolate dot eye, tiny feet, thick smooth espresso outlines. Minimal flat Japanese stationery vector mascot, no gradients.

**tray**

Square artwork. Mori the hamster in reference seen FRONT facing, face ONLY with huge puffed cream cheeks, little pinched mouth, dark dot eyes, apricot fur, salmon ear centers. Bold simple flat vector shapes with thick chocolate outlines, perfectly symmetrical, friendly. No typography, no text, no shadows. Transparent 2x2 atlas of FOUR distinct separated faces, equal quadrants with wide padding. Designed for 16px. Top left relaxed smile normal small round head. Top right puffed cheeks much wider face. Bottom left about to explode cheeks, squeezed >< eyes with large blue sweat drop. Bottom right sleeping closed eyes with z z. No paws or bodies.

**iA**

Square artwork. Mori the hamster in reference seen FRONT facing, face ONLY with huge puffed cream cheeks, little pinched mouth, dark dot eyes, apricot fur, salmon ear centers. Bold simple flat vector shapes with thick chocolate outlines, perfectly symmetrical, friendly. No typography, no text, no shadows. Single full bleed app icon on solid bright tangerine #F2994A background, face fills 86% of width, generous even margins. No frame.

**iB**

Square artwork. Mori the hamster in reference seen FRONT facing, face ONLY with huge puffed cream cheeks, little pinched mouth, dark dot eyes, apricot fur, salmon ear centers. Bold simple flat vector shapes with thick chocolate outlines, perfectly symmetrical, friendly. No typography, no text, no shadows. Single full bleed app icon on warm pale vanilla background #FFF8EC. Center face surrounded by a slim circular gauge track in pale biscuit with a 72% orange arc with rounded endpoints from noon clockwise, minimal and elegant. No frame.

**light**

Use case: ui-mockup. A polished flat full-bleed screenshot of Tokmori, friendly Korean AI quota monitor. No device or surrounding frame. Minimal cream #FFF8EC canvas, brown #4A3728 bold rounded sans, orange #F2994A accents. Small brand icon of hamster face beside bold "Tokmori" upper left. Refresh and gear line icons upper right. Three perfectly aligned identical softly elevated white cards with large rounded corners. Titles left aligned with elegant small distinctive service glyphs. In order "Claude · Pro", "Codex · Plus", "Antigravity". IMPORTANT leave the entire interior of each card below title PURE SOLID BLANK white for later typesetting of charts and legends. No graphs or placeholders. Below cards near bottom left show small sweating waddling hamster pose 3 from reference with a little dotted trail of footprints. Bottom right "3분 전 갱신". No other text. Desktop landscape 16:10. Three equal large tall cards in ONE horizontal row, filling most of window. Add minimize and close controls.

**dark**

Recolor this exact screenshot to a premium cozy dark theme. Maintain all positions dimensions icons typography and blank interiors exactly. Very deep charcoal espresso background, slightly lighter warm charcoal cards, ivory text, orange service icons, preserve mascot colors. No new elements.

**phone**

Use case: ui-mockup. A polished flat full-bleed screenshot of Tokmori, friendly Korean AI quota monitor. No device or surrounding frame. Minimal cream #FFF8EC canvas, brown #4A3728 bold rounded sans, orange #F2994A accents. Small brand icon of hamster face beside bold "Tokmori" upper left. Refresh and gear line icons upper right. Three perfectly aligned identical softly elevated white cards with large rounded corners. Titles left aligned with elegant small distinctive service glyphs. In order "Claude · Pro", "Codex · Plus", "Antigravity". IMPORTANT leave the entire interior of each card below title PURE SOLID BLANK white for later typesetting of charts and legends. No graphs or placeholders. Below cards near bottom left show small sweating waddling hamster pose 3 from reference with a little dotted trail of footprints. Bottom right "3분 전 갱신". No other text. Adapt the supplied desktop UI to a tall 9:19 Android phone screen. Exactly three white wide cards stacked VERTICALLY one below another. Keep card headings upper left. Android status bar and gesture bar. No window controls.

**desk**

UI mockup for Tokmori. Single isolated rounded cream #FFF8EC widget on transparent background. Smooth large corner radius. Flat straight on, no shadows or perspective. Fill canvas edge to edge. Use ONLY the third sweating, huge puffed hamster from reference facing right. No numbers from reference. Chocolate brown rounded bold type. Leave empty negative space for chart overlay. Very wide landscape 8:3 desktop strip. Hamster anchored at far left, occupies leftmost 20% of width. Far right small orange clock above Korean "리셋 35분". Entire middle 55% of width completely blank. No other text.

**small**

UI mockup for Tokmori. Single isolated rounded cream #FFF8EC widget on transparent background. Smooth large corner radius. Flat straight on, no shadows or perspective. Fill canvas edge to edge. Use ONLY the third sweating, huge puffed hamster from reference facing right. No numbers from reference. Chocolate brown rounded bold type. Leave empty negative space for chart overlay. Square Android widget. Top row small hamster face at top left beside title "Tokmori". Bottom centered orange clock glyph beside Korean "리셋 35분". Entire middle half completely blank cream. No other text.

**wide**

UI mockup for Tokmori. Single isolated rounded cream #FFF8EC widget on transparent background. Smooth large corner radius. Flat straight on, no shadows or perspective. Fill canvas edge to edge. Use ONLY the third sweating, huge puffed hamster from reference facing right. No numbers from reference. Chocolate brown rounded bold type. Leave empty negative space for chart overlay. Wide 2:1 horizontal Android widget. Top header only: left small hamster face beside "Tokmori", right orange clock glyph beside Korean "리셋 35분". Leave entire lower 70% completely blank cream for data. No other text.

</details>
