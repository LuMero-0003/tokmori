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

## 상태

- 1단계 (Windows 데스크톱): 구현 완료
- 2단계 (Gist 동기화, Android 앱과 홈·잠금화면 위젯): 예정
- 3단계 (토큰·비용 통계): 예정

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
