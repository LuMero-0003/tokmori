# 토큰모리 (Tokenmori)

AI 코딩 에이전트의 사용량 한도를 한 화면에서 보는 Windows 데스크톱 앱입니다. PC의 사용량을 Android 폰에서도 볼 수 있습니다. Claude, Codex, Gemini(Antigravity), OpenCode Go의 남은 한도와 DeepSeek 잔액을 원형 그래프로 보여주고, 햄스터 마스코트 **모리**가 사용량에 따라 볼이 빵빵해집니다.

![대시보드](docs/screenshots/readme_dashboard.png)

| 바탕화면 위젯 | 트레이 메뉴 |
|---|---|
| ![위젯](docs/screenshots/readme_widget.png) | ![트레이 메뉴](docs/screenshots/readme_tray_menu.png) |

화면의 숫자는 모두 예시 데이터입니다.

## 기능

### 대시보드

- 서비스마다 카드 하나. 짧은 한도(5시간)는 바깥 링, 그다음 한도(주간)는 안쪽 링, 나머지(월간, 모델별)는 아래 작은 줄로 표시합니다.
- 한도마다 리셋까지 남은 시간을 보여줍니다. "사용한 양"과 "남은 양" 중 보는 방식을 고를 수 있습니다.
- 서비스 이름에 마우스를 올리면 전체 이름이 나옵니다 (예: Gemini → Gemini Antigravity).
- 밝은 테마와 어두운 테마를 지원합니다.

![어두운 테마](docs/screenshots/readme_dashboard_dark.png)

### 바탕화면 위젯과 트레이

- 작은 위젯으로 전환해 바탕화면에 붙이거나 항상 위에 띄울 수 있습니다. 위치 고정과 크기 조절을 지원합니다.
- 트레이 아이콘을 우클릭하면 사용량 요약과 함께 새로고침, 통계, 설정, 위젯 고정 방식, 알림 1시간 끄기를 바로 쓸 수 있습니다.
- 한도의 80%와 95%에 도달하면 알림을 보냅니다.

### 통계

- 한도 여유 추이: 기간별(오늘, 7일, 30일)로 한도가 어떻게 찼는지 보여주고, 지금 속도로 쓰면 언제 한도에 닿는지 예측합니다.
- 프로젝트·모델별 토큰 사용량과 환산 금액, 시간대별 사용 분포를 보여줍니다 (Claude, Codex).
- 통계는 이 PC의 CLI 사용 기록에서 토큰 수만 집계합니다. 대화 내용과 전체 경로는 저장하지 않고, 프로젝트는 폴더 이름만 표시합니다.

![통계](docs/screenshots/readme_stats.png)

### 자동 업데이트

- 시작할 때와 1시간마다 새 버전을 확인합니다.
- 기본 설정("자동 설치")에서는 앱이 트레이에 숨어 있을 때, 또는 위젯 상태에서 PC를 10분 이상 쓰지 않을 때 스스로 설치하고 원래 상태로 다시 켜집니다. 대시보드를 보고 있는 동안에는 설치하지 않고 알림 띠만 보여줍니다.
- "알림만"으로 바꾸면 알리기만 하고, 메뉴의 "업데이트 설치"를 눌렀을 때 설치합니다.

### 모바일 (Android)

PC의 토큰모리가 올린 사용률을 폰 앱과 홈 화면 위젯(4×2)으로 봅니다. 폰은 각 서비스에 로그인하지 않고, PC가 켜져 있을 때의 값만 받아 옵니다.

- **PC에 필요한 것:** [GitHub CLI](https://cli.github.com)(`gh`)가 설치되어 있고 `gh auth login`으로 로그인되어 있어야 합니다. Gist 권한이 없으면 `gh auth refresh -s gist`를 한 번 실행합니다.
- **연결:** PC의 설정 → 모바일 연결 → "연결"을 누르면 내 GitHub 계정에 비밀 Gist가 하나 만들어지고 QR 코드와 연결 코드가 나옵니다. 폰 앱에서 QR을 찍거나 코드를 입력합니다.
- **올라가는 것:** 요금제 이름, 한도별 사용률과 초기화 시각, 갱신 시각, 서비스 상태뿐입니다. 토큰, 키, 이메일, 계정 ID, DeepSeek 잔액, 통계는 올라가지 않습니다.
- **알아둘 점:** 비밀 Gist는 주소를 아는 사람이면 읽을 수 있습니다. 연결 코드를 다른 사람에게 보여주지 마세요. PC에서 "연결 해제"를 누르면 Gist가 삭제됩니다.
- 값은 바뀔 때와 15분마다 올라가고, 폰은 앱을 보는 동안 3분마다, 닫혀 있을 때는 약 15분마다 받아 옵니다(절전 상태에서는 더 늦을 수 있습니다). 30분 넘게 새 값이 없으면 흐리게 표시합니다.
- 폰 앱이 접속하는 곳은 GitHub뿐이고, 권한은 인터넷과 카메라(QR을 찍을 때만)입니다.

## 지원 서비스

| 서비스 | 보여주는 것 | 필요한 것 |
|---|---|---|
| Claude | 5시간·주간 한도, 모델별 주간 한도 | Claude Code 로그인 |
| Codex | 5시간·주간 한도 | Codex CLI 로그인 |
| Gemini | Antigravity 사용량 한도 | Antigravity CLI(`agy`) 로그인 |
| OpenCode Go (실험적) | 5시간·주간·월간 한도 | OpenCode 콘솔의 개인 API 키 |
| DeepSeek (실험적) | 선불 잔액 | 이 PC에 이미 설정된 DeepSeek API 키 |

- 처음 실행하면 설치와 로그인이 확인된 서비스만 켜집니다. 설정에서 언제든 켜고 끌 수 있습니다.
- 실험적 서비스는 기본으로 꺼져 있습니다.
- OpenCode Go 구독 없이 OpenCode에서 다른 서비스(Claude, DeepSeek 등)에 로그인해 쓰는 사용량은 그 서비스의 카드에 나옵니다.
- 서비스 아이콘은 직접 그린 픽셀 그림이며, 각 서비스의 공식 로고 파일은 들어 있지 않습니다. 토큰모리는 위 서비스들과 제휴 관계가 없는 개인 프로젝트입니다.

![설정](docs/screenshots/readme_settings.png)

## 인증 정보와 개인정보

- **Claude, Codex, Gemini:** 이 PC에 로그인된 각 CLI의 인증 정보를 읽기 전용으로 사용합니다. CLI의 설정 폴더에는 아무것도 쓰지 않습니다.
- **OpenCode Go:** 설정 → OpenCode → "키 입력"에 넣은 키를 Windows DPAPI로 암호화해 `%APPDATA%\io.github.lumero\Tokenmori\secrets`에 따로 보관합니다. 이 PC의 이 사용자만 풀 수 있고, 설정 파일에는 들어가지 않습니다. 저장한 키가 없으면 `TOKENMORI_OPENCODE_GO_KEY` 환경 변수를 씁니다. 키는 서비스를 켜 둔 동안에만 읽고 `https://opencode.ai/inference/go/v1/usage`에만 보냅니다.
- **DeepSeek:** 켤 때 동의를 받은 뒤에만, Claude Code·Codex 설정이나 `DEEPSEEK_API_KEY` 환경 변수에 이미 있는 키를 조회 시점에 읽습니다. 앱은 이 키를 저장하지 않고 `https://api.deepseek.com`에만 보냅니다.
- 토큰과 키는 화면, 로그, 설정 파일, 통계에 남기지 않습니다.
- 사용량 데이터는 이 PC에만 저장됩니다. "모바일 연결"을 직접 켠 경우에만 사용률이 내 GitHub 계정의 비밀 Gist로 올라갑니다. 이때 앱은 GitHub 토큰을 읽지 않고 `gh` 명령을 통해서만 올립니다.
- 앱이 접속하는 곳은 각 서비스의 사용량 조회 주소와 GitHub(업데이트 확인, 모바일 연결)뿐입니다.

## 설치

[Releases](https://github.com/LuMero-0003/tokmori/releases)에서 `tokenmori-<버전>-setup.exe`를 받아 실행합니다.

- 관리자 권한 없이 `%LOCALAPPDATA%\Programs\Tokenmori`에 설치됩니다. 제거는 Windows 설정의 "설치된 앱"에서 합니다.
- 설치 파일은 코드 서명이 되어 있지 않아 Windows SmartScreen이 "Windows의 PC 보호" 창을 띄울 수 있습니다. **추가 정보 → 실행**을 누르면 설치됩니다. 파일 해시는 같은 릴리스의 `SHA256SUMS.txt`로 확인할 수 있습니다.
- 설치 폴더는 앱 전용이어야 합니다. 다른 파일이 있는 폴더는 설치 프로그램이 거부합니다.
- 설치 없이 쓰려면 `tokenmori-<버전>-windows-x64.zip`을 **비어 있는 전용 폴더**(예: `D:\Apps\Tokenmori`)에 풀고 `tokmori.exe`를 실행합니다. 다운로드·바탕화면·문서 폴더나 다른 파일이 함께 있는 폴더에 풀면 자동 업데이트가 꺼집니다.
- 이미 설치했다면 다시 받을 필요가 없습니다. 앱이 스스로 새 버전으로 올라갑니다.

64비트 Windows용이며, Windows 11에서 확인했습니다.

**Android:** 같은 Releases에서 `tokenmori-<버전>-android.apk`를 폰으로 받아 설치합니다. 스토어를 거치지 않으므로 처음에는 "출처를 알 수 없는 앱 설치"를 허용해야 합니다. 새 버전이 나오면 앱이 알려 주고, 새 APK를 받아 그대로 덮어 설치하면 됩니다. Android 7.0 이상, ARM 기기용입니다.

## 로드맵

- [x] Windows 데스크톱 앱 (대시보드, 위젯, 트레이, 알림, 자동 업데이트, 설치 프로그램)
- [x] 통계 (한도 추이, 예측, 프로젝트·모델별 사용량)
- [x] DeepSeek 잔액, OpenCode Go
- [x] 모바일 연결, Android 앱과 홈 화면 위젯
- [ ] 잠금화면 위젯

## 빌드

Flutter(stable)와 Visual Studio "C++를 사용한 데스크톱 개발"이 필요합니다.

```powershell
cd app
flutter build windows --release
```

배포용 압축 파일과 설치 프로그램은 `tool\release_windows.ps1`로 만듭니다 (Inno Setup 필요).

Android 앱은 Android SDK가 있으면 `flutter build apk -t lib/main_mobile.dart`로 빌드합니다. 릴리스용 서명 키는 저장소에 없습니다.

## 구조

- `packages/tokmori_core`: 사용량 수집, 표시 규칙, 알림 판정, 통계, 업데이트 확인 (순수 Dart)
- `app`: Flutter 앱과 Windows 러너
- `design`: 모리와 서비스 아이콘의 픽셀 아트
- `docs`: 설계 문서, 리뷰 기록, 스크린샷
- `tool`: 릴리스·캡처 스크립트

## 라이선스

[MIT](LICENSE)
