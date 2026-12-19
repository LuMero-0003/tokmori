# 토큰모리 (Tokenmori)

Claude, Codex, Antigravity의 사용량 한도를 한 화면에서 보는 Windows 데스크톱 앱입니다. 햄스터 마스코트 **모리**가 사용량에 따라 볼이 빵빵해집니다.

![대시보드](docs/screenshots/polish_dashboard.png)

![데스크톱 위젯](docs/screenshots/polish_widget.png)

## 기능

- 서비스별 사용량을 원형 그래프로 표시 (짧은 한도는 바깥 링, 긴 한도는 안쪽 링)
- 바탕화면 위젯 모드 (320×120), 트레이 아이콘
- 80%·95% 도달 알림
- GitHub Releases를 통한 자동 업데이트

사용량은 이 PC에 로그인된 각 CLI(Claude Code, Codex CLI, agy)의 인증 정보를 읽기 전용으로 사용해 가져옵니다. 토큰은 화면, 로그, 설정 파일에 남기지 않습니다.

### 지원 서비스

| 서비스 | 보여주는 것 | 인증 정보 |
|---|---|---|
| Claude (Claude Code) | 5시간·주간 한도, 모델별 주간 한도 | Claude Code 로그인 정보 (읽기 전용) |
| Codex (Codex CLI) | 5시간·주간 한도 | Codex CLI 로그인 정보 (읽기 전용) |
| Gemini (Antigravity CLI, agy) | Antigravity 사용량 한도 | `agy usage` 실행 결과 |
| DeepSeek (실험적, 기본 꺼짐) | 선불 잔액 (한도 링 없음, 통계 제외) | 켤 때 동의를 받은 뒤, Claude Code·Codex 설정 또는 `DEEPSEEK_API_KEY` 환경 변수에 이미 있는 키를 조회할 때만 읽습니다. 앱은 키를 저장하지 않습니다. |
| OpenCode Go (실험적, 기본 꺼짐) | 5시간·주간·월간 한도 (토큰 통계 제외, 한도 추이만) | 설정 → OpenCode → "키 입력"에서 OpenCode 콘솔의 개인 API 키를 넣습니다. 키는 Windows DPAPI로 이 PC·이 사용자만 풀 수 있게 암호화해 `%APPDATA%\io.github.lumero\Tokenmori\secrets`에 따로 저장하며, 설정 파일에는 들어가지 않습니다. 저장한 키가 없으면 `TOKENMORI_OPENCODE_GO_KEY` 환경 변수를 씁니다. 키와 환경 변수는 서비스를 켜 둔 동안에만 읽고, 문서화된 `https://opencode.ai/inference/go/v1/usage`에만 보냅니다. |

OpenCode Go 구독 없이 OpenCode에서 다른 서비스(예: Claude, DeepSeek)에 로그인해 쓰는 사용량은 OpenCode Go가 아니라 해당 서비스의 항목에 나옵니다.

## 상태

- 1단계 (Windows 데스크톱): 구현 완료
- 2단계 (Gist 동기화, Android 앱과 홈·잠금화면 위젯): 예정
- 3단계 (토큰·비용 통계): 예정

## 설치

[Releases](https://github.com/LuMero-0003/tokmori/releases)에서 `tokenmori-<버전>-setup.exe`를 받아 실행합니다. 관리자 권한 없이 `%LOCALAPPDATA%\Programs\Tokenmori`에 설치되고, 제거는 Windows 설정의 "설치된 앱"에서 합니다. 설치 폴더는 앱 전용이어야 합니다. 다른 파일이 있는 폴더는 설치 프로그램이 거부합니다.

- 설치 파일은 코드 서명이 되어 있지 않아 Windows SmartScreen이 "Windows의 PC 보호" 창을 띄울 수 있습니다. **추가 정보 → 실행**을 누르면 설치됩니다. 파일 해시는 같은 릴리스의 `SHA256SUMS.txt`로 확인할 수 있습니다.
- 설치 없이 쓰려면 `tokenmori-<버전>-windows-x64.zip`을 **비어 있는 전용 폴더**(예: `D:\Apps\Tokenmori`)에 풀고 `tokmori.exe`를 실행합니다. 다운로드·바탕화면·문서 폴더나 다른 파일이 함께 있는 폴더에 풀면 자동 업데이트가 꺼집니다.
- 새 버전은 기본 설정(설정 → 업데이트 → "자동 설치")에서 앱이 스스로 받아 설치합니다. "알림만"으로 바꾸면 알림만 하고 설치는 하지 않습니다.

## 빌드

Flutter(stable)와 Visual Studio "C++를 사용한 데스크톱 개발"이 필요합니다.

```powershell
cd app
flutter build windows --release
```

## 구조

- `packages/tokmori_core`: 사용량 수집, 표시 규칙, 알림 판정, 업데이트 확인 (순수 Dart)
- `app`: Flutter 앱
- `design`: 모리 픽셀 아트와 시안
- `docs`: 기획서, 계획서, 리뷰
