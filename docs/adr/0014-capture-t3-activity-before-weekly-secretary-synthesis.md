# ADR 0014: T3 활동을 먼저 수집하고 주간 비서 서술은 별도로 합성한다

- 상태: Retired (2026-12-13); source transport는 ADR 0015가 개정
- 날짜: 2026-08-30

## 2026-12-13 퇴역

Orion의 SecondBrain 연동과 함께 T3 활동 수집(`t3-activity-export`,
`secondbrain-activity-capture`) 및 주간 비서(`secondbrain-weekly-secretary`)를
저장소에서 제거했다. 아래 내용은 퇴역 전 설계 기록으로 보존한다.

> 2026-09-01 개정: 이 ADR의 broad-capture/typed-ledger/secretary 경계는
> 유지한다. T3 source patch 방식만
> [ADR 0015](0015-preserve-t3-cache-with-a-read-only-event-sidecar.md)의
> stock T3 + read-only sidecar로 대체했다.

## 맥락

T3/Codex thread는 대화 표면이지 지속 기억이 아니다. 기존 foreground agent는
일반 질문과 학습 대화에서 SecondBrain을 호출하지 않는 것이 올바르므로, prompt에
"마지막에 주간 노트를 갱신하라"고 추가하는 방식은 누락과 결합을 만든다. 반대로
모든 transcript를 영구 보관하거나 T3가 Markdown을 직접 쓰게 하면 대화가 사실,
완료, 실제 작업 시간으로 잘못 승격될 수 있다.

SecondBrain은 `activity.capture`, `activity.get`,
`activity.synthesis.apply`의 typed 경계를 제공한다. nixconf는 이 의미 계약을
재구현하지 않고 Orion에서 transport와 lifecycle만 소유해야 한다.

## 결정

Pin된 T3 v0.0.36은 source를 수정하지 않은 cached package로 유지한다. 별도
`t3-activity-export.service`가 T3의 persisted orchestration event를 query-only
SQLite snapshot으로 읽어 private spool에 원자적으로 내보낸다. 이 transport는
SecondBrain이나 주간 노트 형식을 알지 못한다. Source schema, cursor ancestry,
backlog 및 실패 격리는 ADR 0015가 정한다.

Orion의 경로는 다음과 같다.

```text
cached stock T3 persisted events
  -> query-only SQLite sidecar
  -> ~/.local/state/t3code/orion/activity-capture/inbox (0700)
  -> t3-activity-bridge.py private reconstruction/retry state
  -> typed activity.capture ACK
  -> Logs/YYYY/Www.md evidence ledger
  -> bounded qualitative secretary synthesis
```

`secondbrain-activity-capture.path`는 새 JSON을 발견하면 capture transaction을
즉시 실행한다. Bridge의 `prepare`가 먼저 inbox를 private atomic state에
수용하고 exact admitted-batch manifest를 낸다. Runner는 이 manifest로 unique typed
audit를 남긴 뒤 이미 준비된 batch만 capture하고, ACK 후의 새 manifest로
다시 audit한다.
단, assistant streaming delta만으로는 이 두 audit를 반복하지 않고 private state만
갱신한다. 완료되었거나 비활성 마감을 넘겨 capture할 ready exchange가
있을 때만 pre/post audit transaction을 실행한다.
Manifest는 audit 계약과 같은 512개를 한 batch의 상한으로 둔다. 더 많은
backfill은 한 page의 durable spool을 bridge가 수용한 뒤 다음 exporter cursor
구간을 순차적으로 처리한다. 한 service 실행은 최대 4 batch·5분으로 제한하고, 남은
작업은 임시 실패로 드러내 다음 path/timer wake-up에서 계속한다.
감사가 끝난 `prepare` 다음에는 이미 수용된 state만 처리하는 `capture`
mode를 쓴다. 그 사이 도착한 raw inbox file은 다음 loop에서 먼저
manifest에 들어가므로, pre-audit를 건너뛸 수 없다.
Capture ACK 전에 payload와 manifest가 private state에 있으므로 bounded capture
evidence를 잃지 않고 gap을 조기에 해소한 것처럼 보이지도 않는다.
2분 `Persistent` timer가 inbox가 비어 있는 retry state와 응답 종료를 받지
못한 pending exchange도 다시 확인한다. Pending의 비활성 마감 여부는
bridge가 판단하므로, 중단된 thread의 마지막 발화도 다음 inbox event를
무한히 기다리지 않는다. Bridge는
모든 복원된 primary exchange를 보수적으로 `ambiguous`로 admission한다. 질문 부호가
명확한 사용자 발화만 question 후보로 표기하고, 그 밖의 사용자·assistant 발화는
중립 후보로 둔다. 어느 경우에도 대화 자체가 수행, 완료, 실제 시간의 증거가 되지
않는다.

Foreground T3 MCP는 `--profile foreground`를 사용한다. 따라서 일반 대화 agent는
activity capture/audit를 호출할 수 없고, 요청받은 주간 열람·합성 도구만 볼 수 있다.
수집은 대화 prompt의 성실성에 의존하지 않는 별도 bridge가 담당한다.

`secondbrain-weekly-secretary.timer`는 매일 21:30 KST에 wake-up하고 최대 45분의
random delay를 둔다. 이는 정확한 약속이나 TaskNotes 일정이 아닌 느슨한 maintenance
cue다. `Persistent=true`라서 해당 시각에 꺼져 있었다면 다음 기회에 따라잡는다.
Capture transaction은 bridge가 보고한 bounded unacknowledged source manifest로
capture 전·후에 각각 unique typed `activity.audit`를 수행한다. 그러면 capture
전에 발견된 gap이 성공한 typed ACK 뒤에는 해소되고, 남은 항목만
finding으로 존재한다. 이후 synthesis preflight은 또 하나의
current-manifest audit를 수행한다. Audit의 전체 `checked_owners`는 정보용
이력으로만 두고 scheduling inventory로 쓰지 않는다. 현재·직전 ISO week는
기본으로 확인하되, 추가 backlog는 최신 32개 `attention_owners`로만 제한한다.
`capture_gap_owners`는 review에 남기고 합성하지 않으며,
`synthesis_stale_owners`만 합성 후보가 된다. 더 큰 attention backlog는
조용히 버리지 않고 `needs-review`로 드러낸다.
따라서 장기 offline 뒤 capture된 과거 주도 자동 catch-up 대상이 되고, audit는
다음 날까지 dirty인 주에 `activity.synthesis-stale` finding을 남긴다. 둘 다
clean/inactive면 모델 비용 없이 끝난다. Dirty ledger만 pagination으로 끝까지 읽고,
기존 synthesis와 새 suffix를 함께 고려하여 브리핑, 관찰·피드백, observer-voice
일지를 한국어로 갱신한다. Ledger가 명시한 related owner만 bounded exact-owner
context로 보강하며, 이 조회가 실패해도 ledger 기반 합성은 계속한다. Exact revision,
full event count, evidence digest가 모두 일치할 때만 hash-owned 세 region을
쓴다. 사람이 generated region을 편집했다면 덮어쓰지 않는다. 종료 전에는 다른
unique audit를 실행해 적용된 주의 finding 해결 상태를 typed readback한다.

## 경계와 트레이드오프

- Persisted event sidecar라서 foreground 모델이 tool call을 잊거나 thread가 UI에서
  사라져도 수집을 재생할 수 있고 T3 package cache도 유지한다. 대신 pin된 T3의
  positive SQLite event schema와 source cursor를 별도로 운영해야 하며, 수집은
  최대 2분의 polling 지연을 가질 수 있다.
- Broad collection을 위해 bridge는 애매한 대화도 포함한다. 영구 raw transcript 대신
  private spool과 bounded excerpt만 사용하므로 개인정보·노이즈 비용을 제한하지만,
  세밀한 분류는 뒤의 정성 합성에 맡긴다.
- 매 activity마다 별도 모델을 호출하지 않아 비용과 지연을 줄인다. 그 대가로 주간
  노트의 읽기 좋은 평가·일지는 daily soft wake-up까지 늦을 수 있다. 근거 ledger는
  그보다 먼저 생성된다.
- Audit의 attention 분류와 현재/직전 ISO week를 함께 확인해 자정·주
  경계와 장기 offline backfill을 따라잡는다. Model backlog은 최신 attention
  owner 32개로 제한하므로 그보다 큰 backlog에는 사람이 확인할 명시적
  `needs-review`가 남는다.
- Weekly prose는 TaskNotes의 status, due, scheduled, estimate, completion, actual-time
  권위를 갖지 않는다. 확정 지식과 결정의 승격도 기존 typed 검증 경계를 그대로
  따른다.
- 이 Orion module은 현재 T3 surface의 transport만 구현한다. Direct Codex나 다른
  provider surface도 동일한 `activity.capture` envelope와 admission 규칙을 써야 하며,
  thread history를 사후 durable memory로 간주해서 빈자리를 추정해서는 안 된다.

이 ADR은 선언과 코드 경계를 정한다. NixOS switch, Home Manager activation, service
start/restart는 별도의 명시적 배포 결정이다.
