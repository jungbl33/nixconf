# ADR 0015: cached T3와 read-only event sidecar의 운영 경계를 분리한다

- 상태: Retired (2026-12-13)
- 날짜: 2026-09-01
- 개정 범위: ADR 0014의 embedded T3 exporter transport만 대체

## 2026-12-13 퇴역

ADR 0014와 함께 read-only SQLite event sidecar(`hosts/orion/activity-capture/`)를
저장소에서 제거했다. 아래 내용은 퇴역 전 설계 기록으로 보존한다.

## 맥락

ADR 0014의 최초 구현은 pin된 T3 `unwrapped` derivation에 source patch를
적용했다. 작은 기능 변경처럼 보이지만 derivation identity 전체가 달라져 Numtide
binary cache의 stock T3 artifact를 사용할 수 없고, pnpm/Vite source build가 Orion에서
시작됐다. 이 빌드는 대화 surface와 SSH 연결이 함께 있는 호스트에 불필요한 CPU,
메모리, I/O 위험을 만들며 upstream 갱신 때마다 patch rebase도 요구한다.

활동 수집에는 T3 프로세스 내부 hook 자체가 필요한 것이 아니다. T3는 이미
`orchestration_events`를 WAL SQLite에 순서와 stable event ID를 가진 append-only
transport로 보존한다. 다만 이 DB는 T3의 내부 transport일 뿐 SecondBrain의 semantic
authority가 아니므로, 읽기 방식과 실패 의미를 명시적으로 제한해야 한다.

## 결정

T3 package는 provider wrapper만 override하고 `unwrapped` source는 수정하지 않는다.
별도 `t3-activity-export.service`가 다음 흐름의 첫 단계만 담당한다.

```text
cached stock T3
  -> statev2.sqlite read-only snapshot
  -> bounded private event projection + export cursor
  -> existing t3-activity-bridge private state
  -> typed activity.capture ACK
  -> weekly evidence ledger
  -> qualitative secretary synthesis
```

Sidecar는 SQLite URI `mode=ro`와 `PRAGMA query_only=ON`을 사용한다. 활성 WAL을
무시하는 `immutable=1`, checkpoint, journal mode 변경, index 생성은 사용하지 않는다.
한 번의 짧은 transaction에서 snapshot high-water와 선택 이벤트를 읽고 DB 연결을
닫은 뒤에만 filesystem spool을 쓴다. 따라서 SecondBrain 호출이나 모델 실행 동안
WAL reader를 붙잡지 않는다.

V1에서 남은 backlog는 다음 이벤트로 복원한다.

- `thread.message-sent`
- `thread.turn-start-requested`
- `thread.turn-interrupt-requested`
- `thread.session-set`
- `thread.settled`

### T3 0.1.1 / Orchestrator V2 전환 (2026-10-22)

Upstream은 최초 V2 시작 때 `state.sqlite`를 `statev2.sqlite`로 복사하고 새 DB를
migration한다. 기존 `orchestration_events` sequence와 event ID가 남으므로 exporter의
anchor와 bridge retry state는 초기화하지 않는다. DB 읽기 경로만 새 파일로 바꾸며,
anchor가 다르면 이전과 같이 중단한다. `migration:v1:*`로 다시 가져온 이벤트는
이미 존재하는 V1 활동의 중복이므로 제외한다.

V2 `message.updated`는 delta가 아닌 전체 snapshot이다. 동일 thread/message ID의
최초 사용자 snapshot과 최초 non-streaming 응답만 내보낸다. 이전 이벤트 조회는
upstream의 thread/sequence index를 사용하며 별도 seen-ID DB나 source index를 만들지
않는다. `createdBy=user`만 사람의 발화로 취급하고 scheduled task, 다른 thread의
전달, notification, workflow 입력은 제외한다. 사용자 역할을 가진 agent 메시지도
사람의 활동으로 기록하지 않는다.

`run.created`와 `run.updated`의 `userMessageId`로 대기열의 발화를 정확히 연결하고,
메시지에 이미 `runId`가 있으면 바로 연결한다. 종료된 run은 연결된 발화를 배출한다.
추가 지시 여러 개가 같은 run에 묶인 경우 발화는 모두 보존하되, 소유 발화가 모호한
응답은 임의로 연결하지 않는다. V2의 `thread.settled`는 payload `id`를 thread ID로
읽는다. 기존 spool 형식·activity ID·ACK 재시도 방식은 유지한다.

배포 전에는 T3 userdata와 activity-capture 디렉터리를 일관된 시점에 함께 백업한다.
배포 뒤에는 새 DB 생성과 exporter anchor 연속성을 확인한다. 이전 버전으로의 롤백은
코드 전환만으로 새 활동을 이전 DB에 되돌리지 않으므로 별도 복구 판단이 필요하다.
이 변경 자체는 DB migration이나 서비스 재시작을 실행하지 않는다.

메시지 본문은 source boundary에서 600자로 제한하고 attachment는 최대 8개의
bounded type, name, MIME metadata만 보존한다. Bridge가 사용하지 않는 event metadata와
causation ID는 복제하지 않는다. Spool, cursor, bridge state, lock은 caller-owned `0700`
디렉터리와 `0600` regular file만 허용하며 journal에는 본문을 출력하지 않는다.

Schema compatibility는 `orchestration_events`의 필요한 column을 직접 읽는 작은
positive query로만 확인한다. T3 migration 개수, 전체 schema, 추가 column은 고정하지
않는다. Cursor는 마지막 sequence와 그 row의 `event_id`를 함께 저장한다. Source가
cursor보다 짧아졌거나 anchor가 달라지면 DB 교체·복원·계보 변경으로 보고 자동
reset하지 않고 중단한다.

새 cursor는 0에서 시작해 T3 DB에 남은 전체 활동 이력을 의도적으로 backfill한다.
각 snapshot은 선택 이벤트를 최대 512개 내보내며, 기존 page가 drain되기 전에는 다음
page를 만들지 않는다. 선택 backlog가 남으면 page와 cursor는 내구성 있게 저장하되
process는 임시 실패 75로 끝난다. Capture는 exporter에 `Wants`로 연결되어 기존
retry state도 계속 배출한다. Secretary는 실제 exporter/capture unit을 자기
precondition에서 기다리므로, 실패나 backlog는 secretary 자신의 실패와 재시도가 되고
snapshot high-water를 따라잡기 전에는 합성하지 않는다.

Exporter와 bridge는 같은 flock을 사용한다. Exporter는 한 page의 spool file을
개별 fsync하고 directory를 한 번 fsync한 뒤 cursor를 기록하고 lock을 놓는다. Bridge는
같은 lock 안에서 inbox를 열거하고 private state에 수용한다. Event file은 no-clobber로
설치한다. Cursor는 inbox 안에 두지 않아 bridge의 `*.json` source scan과 섞이지 않는다.
과거 page 끝에서 시작된 exchange는 다음 page의 응답을 만날 수 있도록 실제 bridge
admission 시점부터 inactivity를 센다. 주간 귀속에 쓰는 source `occurred_at`은 바꾸지
않는다.

SQLite WAL 자체는 path unit으로 감시하지 않는다. 잦은 commit마다 service를 깨우는
대신 기존 2분 `Persistent` capture timer가 exporter를 먼저 pull한다. Inbox path unit은
이미 projection된 파일의 신속한 drain만 담당한다. 매일 secretary wake-up도
`export -> capture -> synthesis` 순서를 요구한다.

## 장애, 업그레이드, 롤백

- DB 부재, permission 위반, schema 불일치, malformed selected payload, cursor ancestry
  불일치는 명시적 source failure다. 자동으로 건너뛰거나 cursor를 초기화하지 않는다.
- Exporter failure는 과거 spool의 typed capture를 막지 않는다. 반대로 secretary는
  최신 source drain을 확인하지 못하면 실행하지 않는다.
- Spool 설치 뒤 cursor write 전에 중단되면 bridge가 먼저 page를 수용하고, exporter가
  이전 cursor부터 다시 읽는다. Bridge의 durable source sequence가 replay를 거른다.
- Cursor write 뒤 bridge admission 전에 중단되어도 event file이 먼저 fsync되므로 다음
  capture가 이어받는다. Typed ACK 전에는 bridge private state와 audit manifest가 남는다.
- T3 upgrade는 package pin과 이 positive schema contract를 함께 검토한다. Forward
  migration된 DB 위에서 이전 T3나 이전 sidecar가 동작한다고 가정하지 않는다. 실제
  upgrade/rollback은 별도 backup과 anchor 확인을 포함한 maintenance 작업이다.
- Export cursor, bridge state, inbox 중 하나만 임의로 초기화하지 않는다. 계보 복구가
  필요하면 세 transport state를 같은 lock 아래 함께 보존한 뒤 명시적으로 reseed한다.

## 트레이드오프

- Sidecar는 T3 package cache와 upstream source 독립성을 지키고, source failure와
  semantic capture failure를 분리한다. 대가로 export cursor와 spool이라는 transport
  state 한 층이 추가된다.
- SQLite reader를 기존 bridge에 직접 합치면 cursor 수는 줄지만 T3 schema 오류가
  exchange reconstruction과 typed capture process까지 결합된다. 현재는 기존 bridge를
  재사용하고 source adapter를 독립시키는 장애 격리를 택한다.
- 2분 polling은 WAL watch보다 조용하고 예측 가능하지만 ledger 반영이 즉시가 아닐 수
  있다. 주간 비서가 읽는 시간 척도에는 충분하며, 정확한 일정이나 실제 작업 시간으로
  해석하지 않는다.
- Private spool은 잠시 중복 자료를 보관한다. Source에서 본문을 600자로 줄이고 strict
  permissions를 적용한다. Raw spool은 bridge admission 뒤 삭제하고, bounded private
  retry state만 typed ACK까지 유지해 노출 면적을 제한한다.

이 Orion에는 legacy activity runtime이 생성되지 않았음을 확인했으므로 old embedded
cursor migration은 없다. 다른 호스트에 재사용할 때는 `.cursor.json`과 이전 writer가
없음을 먼저 확인한다.

이 ADR은 repository와 unit dependency만 정한다. NixOS switch, Home Manager activation,
service start/restart는 별도의 명시적 배포 결정이다. Activation은 T3 unit을 재시작하고
`Persistent` timer의 backfill·SecondBrain write를 바로 시작할 수 있으므로 외부
SSH/tmux에서 별도로 수행한다.
