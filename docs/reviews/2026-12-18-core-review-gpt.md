# tokmori_core 코드 리뷰

**critical 0건 · important 11건 · minor 6건**

설계서와 구현 계획서의 지정 범위, `lib/`와 `test/` 아래 전체 파일 및 fixture 5개를 검토했습니다. 설치된 Dart SDK와 `http` 패키지의 관련 구현도 확인했습니다.

읽기 전용 환경에서 정적 리뷰를 진행했으며, 파일 변경과 Git 명령 실행은 하지 않았습니다. `dart test`와 `dart analyze`는 실행하지 않았으므로 아래 재현 시나리오는 코드 경로를 기준으로 작성했습니다.

파일 경로는 `packages/tokmori_core/` 기준입니다.

## Important

### 1. [important] Codex 계정 ID가 다른 도메인으로 전달될 수 있음

**`lib/src/collectors/codex_collector.dart:78–87`**

- **문제:** `client.get()`의 자동 리디렉션을 허용하면서 `ChatGPT-Account-Id`를 전송합니다. 설치된 Dart SDK의 `http_impl.dart:3079–3088`을 확인한 결과, 다른 origin으로 리디렉션할 때 제거하는 민감 헤더 목록에 이 커스텀 헤더가 없습니다.
- **재현:** WHAM 요청에 계정 ID를 포함한 상태에서 서버가 다른 도메인으로 302를 반환하면, 해당 도메인에 계정 ID가 전달될 수 있습니다. `Authorization`은 SDK가 제거하지만 계정 ID는 남습니다.
- **수정:** `http.Request`에 `followRedirects = false`를 지정하고 `client.send()`를 사용하세요. 리디렉션이 필요하면 HTTPS와 허용된 origin을 직접 검증해야 합니다. Claude에도 같은 정책을 적용하는 편이 안전합니다.

### 2. [important] 느린 수집기가 다른 서비스의 주기 갱신을 지연시킴

**`lib/src/usage_poller.dart:165–194`**

- **문제:** `_tick()`에서 수집기를 하나라도 시작하면 다음 타이머를 예약하지 않습니다. 시작한 수집기 중 하나가 완료되어야 `_schedule()`이 다시 호출됩니다.
- **재현:** 갱신 주기가 1분이고 Antigravity의 다음 조회가 12:01:00, Claude가 12:01:02로 예정된 상태에서 Antigravity가 90초 동안 응답하지 않으면 Claude도 12:02:30까지 조회되지 않습니다.
- **영향:** 한 서비스의 실패가 다른 서비스 표시를 방해하지 않아야 한다는 anti-goal을 위반합니다.
- **수정:** `_tick()` 마지막에서 시작 여부와 관계없이 `_schedule()`을 호출하세요. 이미 `_inFlight`인 서비스는 예약 대상에서 제외되므로 나머지 서비스의 다음 조회를 독립적으로 예약할 수 있습니다.

### 3. [important] 프로세스 timeout이 실행 전체를 보호하지 못함

**`lib/src/collectors/process_runner.dart:107–120, 149–164`**

- **문제:** `stdin.close()`를 기다린 뒤에야 timeout이 시작됩니다. Windows의 `taskkill` 실행에도 별도 timeout과 예외 처리가 없습니다.
- **재현:** 자식 프로세스가 stdin을 읽지 않아 쓰기가 막히면 timeout 자체에 도달하지 못합니다. 또한 `taskkill` 실행이 실패하면 `process.kill()` 대체 경로에 도달하지 못하고 예외가 발생합니다.
- **영향:** Poller가 최종적으로 stale을 반환하더라도 실제 프로세스가 살아남을 수 있습니다.
- **수정:** 프로세스 시작 이후 stdin 처리와 종료 대기를 하나의 제한 시간으로 관리하세요. `taskkill`에도 짧은 제한 시간을 적용하고, 실행 실패·시간 초과·비정상 종료 모두에서 직접 종료를 시도해야 합니다.

### 4. [important] 부모 프로세스가 먼저 종료하면 자식 프로세스와 출력 구독이 남을 수 있음

**`lib/src/collectors/process_runner.dart:98–105, 121–145`**

- **문제:** 정상 종료 경로에서는 stdout·stderr가 2초 내에 닫히지 않아도 그대로 반환합니다. 해당 스트림의 구독을 취소하지 않으며, 부모가 이미 종료된 경우 자식 트리도 정리하지 않습니다.
- **재현:** `.cmd` shim이 장시간 실행되는 프로세스를 시작하고 먼저 종료합니다. 자식이 출력 파이프를 상속하면 runner는 2초 뒤 반환하지만 자식과 출력 구독은 계속 살아 있습니다.
- **영향:** 반복 조회 시 프로세스와 메모리가 누적될 수 있습니다. 출력량 제한도 없어 계속 출력하는 자식은 메모리 사용량을 증가시킵니다.
- **수정:** stdout·stderr의 `StreamSubscription`을 보관하여 모든 종료 경로에서 정리하고, 출력 크기에 상한을 두세요. Windows에서 부모 선종료까지 포함한 트리 종료가 필수라면 Job Object 기반 관리가 가장 확실합니다.

### 5. [important] Claude 401 이후 재조회 실패 시 정상 CLI 결과를 버림

**`lib/src/collectors/claude_collector.dart:61–108`**

- **문제:** CLI 결과를 사용하는 조건이 재조회 401 또는 인증 파일 재읽기 실패로 한정되어 있습니다. Task 2에서는 재조회가 실패하면 사용 가능한 CLI 결과를 쓰도록 명시합니다.
- **재현:** 첫 요청 401 → CLI가 fixture와 동일한 정상 사용량 반환 → 새 토큰으로 재조회 500 또는 timeout → 정상 CLI 결과가 있는데도 `stale` 반환.
- **수정:** 재조회 HTTP 결과에서 사용 가능한 windows를 얻지 못한 경우 공통 CLI fallback을 실행하세요. 재조회 500, timeout, 잘못된 JSON, 빈 windows를 각각 테스트해야 합니다.

### 6. [important] 실패한 CLI의 출력이 정상 사용량으로 채택될 수 있음

**`lib/src/collectors/claude_collector.dart:193–203`**  
**`lib/src/collectors/antigravity_collector.dart:91–117`**

- **문제:** Claude는 CLI의 `exitCode`와 JSON의 `is_error`를 검사하지 않습니다. Antigravity는 두 번째 명령의 `exitCode`를 검사하지 않습니다.
- **재현:** Claude CLI가 종료 코드 1과 `{"is_error":true,"result":"Current session: 0% used"}`를 반환하고 재조회도 401이면 `ok`, 0%가 됩니다. Antigravity도 실패한 두 번째 명령에 읽을 수 있는 `groups`가 있으면 `ok`가 됩니다.
- **수정:** CLI 성공 여부를 먼저 검증한 뒤 결과를 사용하세요. 실패 응답은 로그인 안내 판단에만 사용하고 기존 정상 windows를 유지해야 합니다.

### 7. [important] Codex RPC 알림의 중첩된 `id`에 반응하여 프로세스를 조기 종료함

**`lib/src/collectors/codex_collector.dart:23, 139–145, 197–208`**

- **문제:** `stopWhen`이 JSON 구조를 확인하지 않고 정규식으로 `"id":2`를 찾습니다. 실제 파서는 최상위 ID를 확인하지만 그 전에 프로세스가 종료될 수 있습니다.
- **재현:** 실제 응답보다 먼저 다음 알림이 별도 stdout 청크로 도착합니다.

  ```json
  {"method":"codex/event","params":{"id":2}}
  ```

  runner가 프로세스를 종료하고, 파서는 해당 알림을 무시합니다. 정상 RPC 결과를 받지 못해 WHAM으로 넘어가며 인증 파일까지 없으면 조회에 실패합니다.

- **수정:** 완성된 줄을 JSON으로 파싱하고 최상위 `id == 2`이면서 `result` 또는 `error`가 있는 응답에만 종료하도록 변경하세요.

### 8. [important] Antigravity의 잘린 JSON이 명령 fallback을 건너뜀

**`lib/src/collectors/antigravity_collector.dart:89–100, 158–174`**

- **문제:** `_decode()`가 `{`의 존재만 검사하고 `}`의 위치를 검증하지 않은 채 `substring()`을 호출합니다.
- **재현:** 첫 명령이 종료 코드 0과 `Checking...\n{"command":`를 반환하면 시작 인덱스가 끝 인덱스보다 커져 `RangeError`가 발생합니다. 바깥 catch에서 stale로 끝나므로 정상 동작할 수 있는 두 번째 명령을 실행하지 않습니다.
- **수정:** 시작·끝 인덱스가 모두 유효하고 `end >= start`일 때만 부분 문자열을 생성하세요. 잘린 JSON과 앞뒤에 로그가 섞인 JSON에 대한 fallback 테스트를 추가해야 합니다.

### 9. [important] 잘못된 사용량 수치를 정상 0% 또는 100%로 처리함

**`lib/src/collectors/parse_utils.dart:2–5`**  
**`lib/src/collectors/antigravity_collector.dart:211–223`**  
**`lib/src/models.dart:35`**

- **문제:** `asPercent()`는 유한한 숫자이면 모두 허용합니다. 이후 `UsageWindow`의 clamp가 잘못된 입력을 정상 범위로 바꿔 버립니다.
- **재현:** 이전 Antigravity 사용량이 87%인 상태에서 응답 형식이 바뀌어 `remaining_fraction: 97`이 전달되면 계산값은 -9600%이고, 최종 결과는 `ok`, 0%입니다. Claude의 `utilization: -1`도 동일합니다.
- **영향:** 조회 실패를 0%로 표시하는 anti-goal 위반이며, 잘못된 리셋 알림도 발생할 수 있습니다.
- **수정:** 수집기 입력 단계에서 일반 퍼센트는 0–100, 잔여 비율은 0–1을 검증하세요. 유효하지 않은 window는 건너뛰고, 모두 무효라면 기존 값을 유지하며 `error`를 반환하세요. 모델의 clamp는 유지해도 됩니다.

### 10. [important] 리셋 시각 변경만으로 잘못된 리셋 및 중복 임계값 알림 발생

**`lib/src/alerts.dart:129–185`**

- **문제:** `evaluate()`가 전달받은 `now`를 사용하지 않습니다. 이전 리셋 시각이 지나지 않았거나 사용량이 내려가지 않아도 `resetAt`이 5분 넘게 늦춰지면 새 주기로 판단합니다.
- **재현:** 현재 12시, 기존 사용량 96%, 리셋 예정 15시, 이미 95% 알림 발송 완료 → 다음 응답에서 사용량 96%, 리셋 예정 15시 10분 → `reset`과 `threshold 95`가 동시에 다시 발송됩니다.
- **수정:** 설계서 §10에 따라 이전 리셋 시각 경과와 사용량 감소를 확인하세요. 시각 보정으로 인한 변경과 실제 주기 변경을 구분해야 합니다.

  **요구사항 충돌:** Task 5는 `resetAt`이 뒤로 이동하면 새 주기로 판단하도록 적혀 있어 설계서 §10과 차이가 있습니다. 현재 구현은 Task 5에 더 가깝지만, 중복 알림을 방지하려면 두 문서의 기준을 통일해야 합니다.

### 11. [important] HTTP timeout 이후에도 실제 요청이 취소되지 않음

**`lib/src/collectors/claude_collector.dart:142–163`**  
**`lib/src/collectors/codex_collector.dart:76–94`**  
**`lib/src/usage_poller.dart:126–138`**

- **문제:** `Future.timeout()`은 호출자가 기다리는 시간만 제한합니다. 원래 HTTP 요청이나 수집 작업을 취소하지 않습니다.
- **재현:** 서버가 연결을 유지하며 응답 본문을 끝내지 않으면 15초 뒤 stale이 반환됩니다. 이후 수동 새로고침을 반복하면 기존 연결이 유지된 채 새 요청이 추가됩니다.
- **영향:** 연결과 메모리가 누적되며, Poller의 `_inFlight` 보호도 timeout 이후 실제로 남아 있는 작업에는 적용되지 않습니다.
- **수정:** 설치된 `http 1.7.0`의 `AbortableRequest`와 `abortTrigger`를 사용해 제한 시간에 실제 요청을 중단하세요. Poller 종료 시에도 진행 중인 작업을 취소할 수 있도록 수집기 인터페이스를 보완하는 것이 좋습니다.

## Minor

### 12. [minor] Codex의 비정상 리셋 숫자 하나가 정상 window와 WHAM fallback까지 막음

**`lib/src/collectors/codex_collector.dart:152–153, 226–230, 268–273`**

- **문제:** `resetUnix.isFinite`만 검사하고 `DateTime` 표현 가능 범위를 검증하지 않습니다. RPC 파싱 예외도 `_runRpc()` 내부에서 처리하지 않습니다.
- **재현:** primary의 `resetsAt`이 `10000000000000`이고 secondary는 정상인 경우 날짜 변환 예외로 전체 파싱이 중단됩니다. 최상위 catch에서 stale을 반환하여 정상 secondary와 WHAM 조회 기회를 모두 잃습니다.
- **수정:** 날짜 변환 실패는 해당 window의 `resetAt: null`로 처리하고, RPC 파싱 자체가 실패하면 WHAM fallback으로 연결하세요.

### 13. [minor] Antigravity의 빈 첫 그룹 때문에 정상 한도가 링에서 사라짐

**`lib/src/collectors/antigravity_collector.dart:196–220`**

- **문제:** 실제로 읽을 수 있는 bucket이 있는지 확인하기 전에 그룹 인덱스를 증가시킵니다.
- **재현:** 첫 그룹이 `buckets: []`, 두 번째 그룹만 정상 weekly 한도를 포함하면 `weekly:gemini-models`만 생성됩니다. `selectRings()`가 scoped ID를 제외하므로 표시할 수 있는 한도가 하나인데도 링은 없습니다.
- **수정:** 그룹별 유효 window를 먼저 모으고, 하나 이상 읽을 수 있는 그룹에 대해서만 인덱스를 증가시키세요.

### 14. [minor] 서비스 비활성화 후 재활성화 시 이전 요청 결과가 다시 채택됨

**`lib/src/usage_poller.dart:83–95, 107–115, 148–156`**

- **문제:** 완료 시점의 `_enabled`만 확인하고 요청이 어느 활성화 주기에 시작됐는지는 확인하지 않습니다.
- **재현:** Codex 조회 시작 → 비활성화 → 조회 완료 전에 재활성화 → 기존 `_inFlight`를 재사용 → 비활성화 전에 시작한 요청 결과가 새 상태로 표시됩니다.
- **수정:** 서비스별 세대 번호를 두고 비활성화 시 증가시키세요. 이전 세대의 결과를 버리고 재활성화된 서비스에는 새로운 조회를 예약해야 합니다.

### 15. [minor] 시스템 시계를 뒤로 돌리면 자동 갱신이 장시간 멈춤

**`lib/src/usage_poller.dart:150, 159–177, 180–193`**

- **문제:** 조회 간격과 backoff 계산이 시스템 벽시계에 의존합니다.
- **재현:** 12:00 조회 완료 후 5분 간격으로 예약된 상태에서 시스템 시계를 11:00으로 변경하면 다음 tick에서 12:05를 아직 도달하지 않은 시각으로 처리합니다. 실제로는 1시간 이상 갱신이 지연됩니다.
- **수정:** 주기와 backoff에는 단조 증가 시간을 사용하거나, 시계 역행을 감지하면 다음 조회 시각을 다시 계산하세요. 사용자에게 보여주는 `fetchedAt`은 UTC를 유지하면 됩니다.

### 16. [minor] 재설정 시각이 일시적으로 누락되면 실제 리셋을 놓칠 수 있음

**`lib/src/alerts.dart:147–153, 183–185`**

- **문제:** `resetAt`이 없는 응답으로 이전의 유효한 리셋 시각을 덮어씁니다. Claude CLI fallback에서는 실제로 이 상황이 발생합니다.
- **재현:** 기존 사용량 85%, 15시 리셋 예정, 80% 알림 발송 완료 → 14:59 CLI fallback으로 85%, `resetAt: null` → 15:10 API 복구 후 70%, 다음 리셋 20시 → 감소량이 15%p라 리셋을 감지하지 못합니다. 이후 81%가 되어도 80% 알림이 다시 발송되지 않습니다.
- **수정:** 마지막으로 확인한 유효한 리셋 시각을 별도로 보존하고, 시각 정보가 복구되면 이전 주기와 비교하세요.

### 17. [minor] Windows 프로세스 종료 테스트가 잘못 통과할 수 있음

**`test/process_runner_test.dart:84–93, 96–118`**

- **문제:** `tasklist`의 종료 코드를 확인하지 않고 stdout에 PID가 없는지만 검사합니다. `stopWhen` 테스트도 프로세스가 실제 종료됐는지 확인하지 않습니다.
- **재현:** `tasklist`가 권한이나 실행 환경 문제로 실패하고 stdout이 비어 있으면 자식 프로세스가 살아 있어도 테스트가 통과합니다. `stopWhen`에서 단순히 결과만 조기 반환하는 구현도 현재 테스트를 통과할 수 있습니다.
- **수정:** `tasklist.exitCode == 0`을 먼저 검증하세요. `stopWhen` 테스트에서도 실행한 프로세스의 PID를 받아 실제 종료를 확인해야 합니다.

## 추가 테스트 공백

현재 테스트에서 특히 보강할 가치가 큰 항목입니다.

| 위치 | 빠진 검증 |
|---|---|
| `test/usage_poller_test.dart:103–123` | 빠른 서비스가 먼저 완료된 뒤 두 번째 `refreshNow()`가 들어오는 경우 |
| `test/usage_poller_test.dart:201–221` | 서로 다른 조회 예정 시각에서 느린 수집기가 다른 서비스의 타이머를 막는 경우 |
| `test/claude_collector_test.dart:166–184` | 401 이후 재조회 500·timeout·잘못된 JSON과 정상 CLI 결과의 조합 |
| `test/codex_collector_test.dart:186–189` | 중첩 `id:2`, 알림과 실제 응답이 서로 다른 청크로 도착하는 경우 |
| `test/codex_collector_test.dart:209–210` | 직렬화 결과에서 `account_id`와 `user_id`도 제외되는지 검증 |
| `test/antigravity_collector_test.dart:150–181` | 잘린 JSON, 두 번째 명령 실패, 범위를 벗어난 `remaining_fraction` |
| `test/alerts_test.dart:77–104` | 리셋 예정 시각 보정, 실제 시각 경과, `resetAt` 누락 후 복구 |
| `test/process_runner_test.dart:30–51` | 공백이 포함된 경로의 `.cmd`, PATH에서 확장자 없는 POSIX shim과 `.cmd`가 함께 존재하는 경우 |

`test/support/helpers.dart:63–71`의 `neverRun`과 `test/codex_collector_test.dart:45`의 `noHttp` 역시 예외를 던지는 방식이라 수집기의 광범위한 catch에 흡수될 수 있습니다. 호출되지 않았음을 검증하려면 호출 횟수도 직접 검사하는 편이 확실합니다.

## 확인했지만 문제 없음

- **인증 파일 쓰기:** `lib/`에서 `~/.claude`, `~/.codex`, `~/.gemini`에 직접 쓰는 코드는 발견되지 않았습니다. Claude CLI가 자체 인증 정보를 갱신하는 동작은 0단계 실측 후 확정된 정책과 일치합니다.
- **토큰 및 개인정보:** 정상 fixture 구조에서 access token, refresh token, 이메일, 계정 ID가 스냅샷에 복사되지 않습니다. HTTP 오류 본문과 CLI stderr도 사용자 메시지에 포함하지 않습니다. 다만 위 1번의 리디렉션 경로는 별개입니다.
- **Claude 정상 갱신:** 401 이후 CLI 실행, 인증 파일 재읽기, 새 토큰으로 한 번 재조회하는 기본 흐름은 정확합니다.
- **Codex RPC:** 요청 3개의 순서, JSON 줄바꿈, 마지막 개행, stdin 닫기 코드가 계획서와 일치합니다.
- **Codex 단위 변환:** RPC 분 단위와 WHAM 초 단위의 변환, Unix 초에서 밀리초로의 변환 및 UTC 처리가 fixture와 일치합니다.
- **Antigravity:** fixture의 `remaining_fraction`을 약 3.287% 사용량으로 변환하는 계산과 weekly 매핑이 정확합니다.
- **실패 시 이전 값 유지:** `staleFrom()`은 기존 windows, plan, fetchedAt을 보존합니다. 이전 값이 없으면 빈 목록을 반환합니다.
- **스트림 종료:** `_emit()`이 `isClosed`를 확인하므로 dispose 이후 늦게 완료된 조회가 닫힌 스트림에 직접 이벤트를 추가하는 문제는 없습니다.
- **카운트다운:** 과거 시각과 1분 미만은 `곧 갱신`으로 처리하고 UTC와 로컬 시각 비교도 올바릅니다.
- **기본 알림:** 동일 주기의 임계값 중복 억제, 한 번에 여러 임계값을 넘었을 때 가장 높은 것만 발송, stale 제외, 상태 JSON 복원이 정상적으로 구현되어 있습니다.

## 종합 판정

**변경 요청(Request changes). 현 상태로는 1단계 코어 완료 판정을 권장하지 않습니다.**

정상 응답을 처리하는 수집기와 모델의 기본 구현은 양호합니다. 다만 비정상 상황에서 계정 ID 전달, 서비스 간 갱신 지연, 프로세스 잔존, 잘못된 0% 표시, 중복 알림이 발생할 수 있습니다.

우선 **1~4번 보안·서비스 독립성·프로세스 관리**, 다음으로 **5~11번 수집 정확성과 알림 처리**를 수정하고 해당 재현 시나리오를 회귀 테스트로 추가한 뒤 재검토하는 것을 권장합니다.