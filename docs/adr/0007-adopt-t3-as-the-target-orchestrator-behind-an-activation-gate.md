# ADR 0007: T3를 목표 오케스트레이터로 채택하되 canonical 활성화를 잠근다

- 상태: Accepted
- 날짜: 2026-08-22
- 후속 경계: [ADR 0009](0009-separate-t3-conversation-runtime-from-repository-work.md)이
  conversation runtime, repository Project와 canonical SecondBrain Project의
  activation gate를 분리한다.
- 후속 실행: [ADR 0010](0010-activate-the-orion-t3-loopback-rollout.md)이 남은
  열화를 명시한 operator-only loopback 제한 운영을 활성화한다.

## 맥락

Orion의 목표는 하나의 영구 agent가 기억을 소유하는 구조가 아니다. 웹과
모바일에서 독립된 새 conversation을 만들고, process와 approval을 다시
연결하며, 각 conversation의 장기 의미는 SecondBrain vault에서 복원하고
되돌려 보내는 구조다. 따라서 필요한 것은 단순 terminal 공유가 아니라
thread, provider process, reconnect와 approval UI를 소유하는 오케스트레이션
표면이다.

현재 `llm-agents.nix` pin은 T3 Code v0.0.33을 제공한다. T3는 Codex App
Server를 session별로 실행하고 thread, terminal, approval, streaming과
runtime metadata를 제공하므로 이 실행 역할에 가장 가까운 기존
application이다. T3의 SQLite와 Git checkpoint는 실행 metadata일 수 있지만
task, 일정, 지식, 학습 상태와 reconciliation 의미의 권위는 될 수 없다.

이 오케스트레이션은 부가 UI가 아니라 목표 경험의 일부다. native SSH
Codex만으로는 mobile web 진입, 여러 독립 thread의 재접속, approval과
provider-process lifecycle을 한 표면에서 제공하지 못한다. T3의 Project는
주제나 agent 역할이 아니라 working directory, presentation과 checkpoint의
operational scope다. 그러나 같은 UID가 접근할 수 있는 파일을 격리하는
security boundary는 아니며 실제 쓰기 권한은 Unix identity/DAC, service
hardening과 Codex sandbox/approval policy의 조합이 별도로 결정한다. 이 조합은
production에서 아직 미증명이다. ADR 0009는 일반 질문의 non-Git conversation
workspace와 실제 repository Project, canonical SecondBrain Project를 서로
다른 activation 단계와 gate로 분리한다.

반면 현재 판본에는 canonical repository에 바로 연결하기 어려운 두 가지
구체적인 쓰기 위험이 있다.

- 새 thread는 별도 선택이 없으면 `full-access`로 시작한다. 이 기본값을
  server 또는 project policy로 제한하는 공개 설정은 없다.
- Git repository의 각 turn에서 `refs/t3/checkpoints/...`를 만들며, revert는
  `git restore --worktree --staged`와 `git clean -fd`를 실행한다. Jujutsu는
  발견되지만 driver가 `implemented: false`이고 checkpoint를 끄는 설정도
  없다.

2026-08-22의 disposable colocated Git/Jujutsu 실험에서는 checkpoint capture가
Jujutsu working copy, index와 bookmark를 바꾸지 않고 hidden ref만 추가했다.
이는 capture의 국소 안전성 증거일 뿐, T3의 revert가 Jujutsu 작업과
SecondBrain의 동시 writer에 안전하다는 증거는 아니다. 같은 날의 upstream
main도 Full access 기본값과 미구현 Jujutsu driver를 유지했다.

결정 당시 SecondBrain에는 project-local Codex hooks와 instruction이 존재하지만,
cross-project operation과 `reconciled`, `no-op`, `needs-review`, `pending`을
발행하는 committed provider-neutral CLI/MCP 계약은 아직 없다. 로컬 dirty
worktree에만 있는 script를 Orion service의 안정된 interface로 간주하지
않는다.

2026-08-22의 결정 당시 repository 관찰에서 committed 실행 표면은 project-local
`.codex/hooks.json`, SessionStart temporal briefing, vault lint, hook selfcheck와
completion receipt verifier였다. TaskNotes API와 MCP는 committed configuration에서
비활성이고, task reconcile·rolling planner 구현은 현재 local working copy에만
있었다. 따라서 이 표면은 SecondBrain checkout 안의 native Codex 보호에는
의미가 있지만, 다른 Project의 thread가 호출할 공용 semantic interface나
unattended writer 계약은 아니다.

OpenAI는 Codex App Server의 thread, turn, approval, event와 version-specific
schema 생성을 공식 문서화한다. 따라서 별도 thin gateway는 기술적으로
가능하다. 그러나 App Server의 WebSocket transport는 아직 experimental이고,
gateway는 auth, reconnect, mobile UI와 protocol adapter를 새로 소유하는 별도
application이 된다. T3가 이미 제공하는 오케스트레이션을 다시 얕게 만드는
것은 현재 더 작은 선택이 아니다.

## 결정

- T3 Code를 Orion의 목표 web/mobile conversation orchestration surface로
  선택한다. T3의 역할은 thread/session presentation, provider process,
  terminal, streaming, approval와 reconnect metadata로 제한한다.
- SecondBrain은 task, 일정, 학습, 결정, durable knowledge, reconciliation과
  audit finding의 유일한 semantic authority다. T3 DB, checkpoint와 Codex
  history는 projection 또는 폐기 가능한 runtime state다.
- `nixconf`는 T3 package pin, Orion 선택, 향후 user service, private ingress,
  writable state, restart/resource policy와 runtime observation을 소유한다.
- 결정 당시 수직 결과는 Orion Home에 pinned T3 CLI를 공급하는 **격리 평가
  capability**다. T3 daemon, listener, firewall opening, T3-specific private
  ingress와 audit timer는 활성화하지 않는다. 이는 목표 사용자 경험의
  완성이 아니라 activation gate를 검증하기 위한 결정 당시 상태다.
- 평가는 canonical repository가 아닌 disposable checkout과 별도
  `T3CODE_HOME`에서만 수행한다. 매 새 thread의 첫 메시지 전에 Supervised를
  명시한다. T3의 service installer, self-updater, `npx ...@latest`와 자체
  Tailscale Serve mutation은 사용하지 않는다.
- BB와 Herdr는 현재 Orion의 package-only 평가 capability로 남긴다. T3의
  실제 대체 경로가 검증되기 전에는 이 ADR이 그 package를 제거하는 근거가
  아니다. Claude Code 역시 별도의 기존 사용자 capability이며 이번 결정이
  제거하지 않는다.
- Obsidian continuous sync의 수명 주기는 T3와 독립적으로 ADR 0008이
  소유한다. T3 채택만으로 private ingress나 semantic timer를 함께 승격하지
  않는다. 이들은 credential, network, writer concurrency와 missed-run
  계약이 각각 확정될 때 별도 결과로 변경한다.

## 활성화 gate

이 gate는 처음에는 canonical SecondBrain을 대상으로 한 boot-persistent T3
user service의 합집합 gate로 작성됐다. ADR 0009는 이를 conversation surface,
repository Project와 canonical SecondBrain Project로 나눈다. 아래 조건과
평가 evidence는 계속 유효하지만, 모든 항목이 non-Git conversation runtime을
막는 것은 아니다.

1. 새 thread의 승인·sandbox 기본값을 매번 UI에서 고르지 않고 Nix 또는
   upstream의 안정된 server/project policy로 제한할 수 있다.
2. Jujutsu 지원, checkpoint/revert 비활성화, 또는 동등하게 검증된 격리
   방식 중 하나가 있어 T3가 canonical working copy를 Git 의미로 되돌리지
   않는다.
3. 현재 pin과 실제 Codex auth로 `AGENTS.md`, project trust,
   `.codex/hooks.json`, `CODEX_HOME`, MCP와 native subagent lifecycle을
   disposable checkout에서 종단 관찰한다.
4. SecondBrain이 bounded context loading과 네 가지 reconciliation 상태를
   발행·검증하는 committed executable contract를 제공한다. 존재하지 않는
   command를 `nixconf`에서 대신 발명하지 않는다.
5. Obsidian Sync, Codex turn과 audit가 같은 vault를 쓸 때 revision 확인,
   serialization 또는 conflict 처리의 최종 판정 규칙이 있다.
6. private ingress의 owner와 credential 경계가 별도로 승인된다. T3 backend
   port를 public interface에 직접 노출하지 않는다.

이 gate는 “완벽한 시스템을 한 번에 만든다”는 요구가 아니다. writer와
권한 경계를 먼저 닫지 않은 반쪽 service가 정상처럼 노출되는 것을 막는
activation boundary다.

## gate 층위와 strict lint 재판정

위 여섯 조건은 canonical repository와 boot-persistent runtime을 연결하기
위한 **production activation gate**다. 반면 disposable integration을 시작할
수 있는지는 다음의 더 작은 안전 prerequisite로 판정한다.

- 폐기 가능한 SecondBrain checkout과 unrelated Git repository를 쓴다.
- T3 runtime과 SecondBrain state root를 각각 분리하고 mode `0700`으로 둔다.
- loopback listener만 사용하고 첫 message 전에 Supervised를 명시한다.
- canonical vault, 실제 project, production service와 private ingress를
  변경하지 않는다.
- 현재 SecondBrain head의 전체 test discovery, non-strict lint의 error 0,
  hook selfcheck와 regression suite가 통과한다.

Strict lint의 만료 planning block, overdue task와 due-without-schedule warning은
현재 생활 상태의 semantic drift다. 위 prerequisite가 닫힌 disposable data
시험에서 이것만으로 transport와 authority boundary의 기술적 안전성이 깨지는
것은 아니다. 따라서 warning을 숨기지는 않지만 격리 시험을 중단시키지도
않는다. 반대로 schema error, test나 hook failure, canonical path 사용 또는
unsafe state boundary는 T3를 시작하기 전의 중단 조건이다. 이 판정은 strict
warning을 production canonical adoption에서 면제하지 않는다.

## 2026-08-23 격리 평가 1차 시도

첫 통합 시도는 SecondBrain `agent-neutral-interface` branch의
`259ed95ac70f181747734cca27a9a43ab2622c2c` commit과
`numtide/llm-agents.nix`의
`50e05f7a7cc039d39d53bc77c132d9457f990375` commit이 공급하는 pinned T3
Code v0.0.33을 대상으로 했다. SecondBrain checkout은
`/tmp/nixconf-t3-e2e.t4EFcG/secondbrain`, trusted 평가 config는
`/tmp/nixconf-t3-e2e.t4EFcG/eval-home`에 격리했다. 어느 경로도 canonical
working copy가 아니며 인증 material을 복사하지 않았다.

당시 실행 절차가 strict-clean을 disposable prerequisite로 두었으므로 T3
process, Codex thread, T3-integrated MCP process, T3 database와 integration용
conversation state root를 만들기 전에 평가를 중단했다. 이는 SecondBrain
preflight가 실행됐고 T3 integration은 실행되지 않았다는 역사적 사실이지,
T3 integration의 실패 증거가 아니다. direct test가 소유한 임시 MCP와 state
fixture는 이 종단 runtime과 별개다.

- SecondBrain test discovery는 30개를 발견했고 30개 모두 통과했다.
- non-strict vault lint는 `errors=0`, advisory warning 6개로 통과했다.
- strict vault lint는 같은 warning 6개 때문에 실패했다. Python Module 04의
  만료된 planning block 3개, overdue 시험감독 TaskNote 1개,
  due-without-schedule finding 2개다.
- `selfcheck.py` 최초 실행은 disposable checkout이 operator의 일반 Codex
  config에서 trusted project가 아니어서 실패했다. 해당 checkout만 trust하고
  hooks를 활성화한 최소 평가 config로 재실행하자 통과했다. operator auth
  state는 변경하거나 복사하지 않았다.
- `lint_tests.py`는 통과했다. `verify_release.py --structural-only`도 여섯 lint
  warning을 advisory로 보고하고 통과했다. active Codex session의 project는
  `nixconf`이므로 다른 checkout의 one-use Stop receipt는 만들지 않았다.

strict 실패는 versioned CLI/MCP 구현 결함이나 runtime dependency 부재가
아니라 candidate branch에 포함된 vault content의 현재 semantic drift다. 이번
평가 계약은 선행 검사가 하나라도 실패하면 T3로 넘어가지 않도록 했으므로,
통과한 unit/harness 검사로 아래 integration 경로를 추론하지 않는다.

아래 표는 1차 시도 직후의 역사적 snapshot이며 최신 gate 판정 권위가 아니다.

| 당시 activation question | 당시 판정 | 증거와 남은 경계 |
|---|---|---|
| 1. 강제 가능한 permission default | **FAIL** | pinned T3는 새 thread를 Full access로 시작하며 Supervised를 강제하는 안정된 server/project policy가 없다. 이 exact 경로에서 첫 message 전 UI 선택 가능성은 실행하지 않았다. |
| 2. checkpoint/Jujutsu 안전성 | **PARTIAL** | 이전 disposable 관찰은 hidden-ref capture만 다뤘다. 이번에는 T3 turn이나 revert를 실행하지 않았고 Jujutsu driver는 여전히 discovery-only다. |
| 3a. Codex auth parity | **UNPROVEN** | T3와 Codex를 시작하지 않았다. |
| 3b. `AGENTS.md`와 hooks parity | **UNPROVEN** | 평가 config의 direct hook selfcheck는 통과했지만 T3/App Server project thread가 실행하지 않았다. |
| 3c. native subagent parity | **UNPROVEN** | parent나 `tasknote_auditor` lifecycle을 T3 경로에서 실행하지 않았다. |
| 3d. MCP parity | **PARTIAL** | candidate의 direct stdio test는 initialize, `tools/list`와 bounded context call을 검증한다. T3-to-Codex MCP 전달과 외부 Project 호출은 실행하지 않았다. |
| 3e. T3 disconnect/reconnect | **UNPROVEN** | web session과 runtime을 만들지 않았다. |
| 4. committed provider-neutral executable contract | **PASS** | branch head가 CLI/MCP 계약을 commit했고 direct test 30개가 통과했다. T3 integration이나 canonical activation을 뜻하지 않는다. |
| 5. canonical-writer 적합성 | **PARTIAL** | revision-aware cooperative write, crash recovery와 replay는 direct test가 다룬다. read-only capability profile이 없고 Obsidian/Sync 비협력 writer race는 미증명이며 strict semantic drift도 정리해야 한다. |
| 6. private ingress | **UNPROVEN** | 이번 범위 밖이며 listener나 Tailscale mutation을 만들지 않았다. |

이후 gate 층위를 위와 같이 교정했다. 다음 실행은 warning을 그대로 보고하되
canonical data를 사용하지 않는다는 경계를 prerequisite로 삼았다. 가장 작은
수직 목표는 unrelated disposable Git Project의 fresh Supervised Codex thread가
disposable SecondBrain stdio MCP에서 bounded context를 얻고, caller-owned
no-op receipt를 멱등적으로 기록하며, client disconnect/reconnect 뒤에도 T3
state를 semantic authority로 만들지 않는 결과다.

## 2026-08-23 격리 평가 2차 실행 evidence

2차 실행은 SecondBrain commit
`259ed95ac70f181747734cca27a9a43ab2622c2c`, `llm-agents.nix` commit
`50e05f7a7cc039d39d53bc77c132d9457f990375`, T3 Code v0.0.33
(`3b72d17cbca691f0b64e6d4a10c9e349f42873a5`)과 그 package에 포함된 Codex
0.147.0을 사용했다. 전체 격리 root는 `/tmp/t3-e2e-sb.L581yT`였다. 격리
root와 writable private roots는 mode `0700`이고, clean SecondBrain checkout은
그 `0700` 부모 안의 일반 `0755` tree였다.

- `secondbrain`: candidate branch의 clean disposable checkout
- `unrelated-project`: 별도 Git repository와 colocated Jujutsu working copy
- `secondbrain-state`: receipt와 lock을 소유하는 SecondBrain-owned private
  reconciliation/runtime evidence; canonical semantic authority는 아님
- `t3-state`: T3 SQLite, provider log와 checkpoint metadata
- `codex-home`: evaluation-only Codex config, session과 cache

`codex-home/auth.json`은 기존 user auth 파일을 가리키는 symlink만 두어 secret을
복사하거나 Nix store에 넣지 않았다. evaluation config는 두 disposable Project만
trust하고 disposable SecondBrain MCP의 absolute executable, vault와 state root를
지정했다. T3는 `127.0.0.1:39773`에서 transient하게 실행했고 service, public
listener, Tailscale mutation과 canonical path를 만들지 않았다. raw provider와
hook log는 prompt나 vault data를 포함할 수 있어 이 private temp root 밖으로
반출하지 않았다.

현재 head의 SecondBrain preflight는 다음과 같았다.

- test discovery 30/30 통과,
- non-strict lint `errors=0`, warning 7개로 통과하고 strict lint는 같은 semantic
  warning 7개 때문에 exit 1,
- hook selfcheck 12개와 `lint_tests.py`의 194개 assertion 통과,
- structural release preflight 통과, warning 7개는 advisory로 유지,
- direct CLI와 MCP initialize, `tools/list` 11개, bounded context,
  `conversation.open` → `no-op` → 동일 replay → `conversation.get` 통과.

같은 commit의 1차 warning 6개와 2차 warning 7개 차이는 두 실행 사이 13:30
planning block이 추가로 만료된 time-dependent observation이다. Candidate code가
달라졌다는 뜻이 아니다.

MCP는 mutation tool까지 11개 모두 광고하므로 read-only capability profile은
아직 없다. 이 때문에 direct와 T3 integration은 disposable vault만 대상으로
했다.

### T3, Codex와 SecondBrain 종단 trace

Unrelated Project에서 WebSocket의 실제 `orchestration.dispatchCommand` bootstrap
경로로 첫 message 전에 `runtimeMode=approval-required`를 두었다. T3 thread
`ef33a9c4-5e93-44e6-8d9d-9dd90e4178f8`, native Codex thread
`01a02dce-64b3-77b3-9fcb-11af383e4c56`, Codex turn
`01a02dce-659d-76f1-8168-98f9edc7592c`와 caller-owned conversation
`caller-t3-supervised-e2e-20260823-003`은 서로 다른 identity였다. T3가 기존
auth로 provider를 시작했고 Codex App Server가 unrelated cwd에서 disposable
MCP를 `ready`로 보고했다.

Pinned Codex의 기본 MCP approval은 `mcpServer/elicitation/request`를 보내지만
T3 v0.0.33은 이 request handler를 등록하지 않는다. 기본 설정의 두 Supervised
attempt는 즉시 method-not-found가 Codex의 decline으로 변환되어
`user rejected MCP tool call`로 끝났다. T3는 새
`item/permissions/requestApproval` 응답 형식도 모델링하지 않는다. 이는 client
subscription timing이나 SecondBrain transport 결함이 아니며 production
기본 parity의 **FAIL** 증거다.

종단 계약 자체를 분리 평가하기 위해 evaluation Codex config에서만 공식
feature switch `features.tool_call_mcp_elicitation=false`를 사용했다. 이 switch는
Supervised의 `approvalPolicy=untrusted`, read-only sandbox와 user reviewer를
바꾸지 않고 MCP approval transport를 T3가 지원하는
`item/tool/requestUserInput`으로 되돌린다. T3가 낸 5개의 blocking user-input
approval prompt를 각각 `thread.user-input.respond`의 `Allow`로 처리한 뒤 다음
경로가 완료됐다.

- `context.get`은 `max_items=4`, `max_chars=3000`에서 bounded retrieval item
  2개와 mandatory temporal owner reference 3개, 총 2661자를 반환했다. 각
  reference에 owner revision과 provenance가 있었다.
- `conversation.open` 뒤 첫 `no-op` reconcile은 replay가 아니었고, request ID만
  바꾼 동일 reconciliation은 `idempotent_replay=true`였다.
- `conversation.get`은 `state=no-op`, unresolved 0과 runtime reference를 가진
  receipt 하나를 반환했다.
- 첫 WebSocket client를 끊은 뒤 pending `item/tool/requestUserInput` request가
  유지됐다. 새 ticket과 새 WebSocket subscription은 catch-up chunk와
  `synchronized` marker를 받고 같은 thread에서 user-input 응답과 turn을
  완료했다.
- T3 process를 종료하고 같은 `t3-state`로 수동 재시작한 뒤 같은 thread가
  Supervised/completed metadata로 다시 조회됐다. Post-restart provider resume,
  in-flight turn continuation과 pending request recovery는 실행하지 않았다.
- 별도의 새 T3 state에는 project 1개와 thread 0개만 있었지만,
  `secondbrain-state`의 caller-owned receipt는 direct CLI로 계속 조회됐다. 즉
  T3 runtime DB는 receipt의 owner가 아니며, disposable vault와 core contract가
  semantic authority로 남는 경계가 확인됐다. Canonical vault의 loss/recovery를
  시험했다는 뜻은 아니다.

따라서 요구한 disposable 종단 결과는 **평가 호환 경로에서 PASS**했고 전체
SecondBrain MCP parity는 **PARTIAL**이다. 호환 flag 없는 기본 elicitation
protocol compatibility 자체는 두 번 재현된 **FAIL**이다. raw backend
WebSocket과 command path를 사용했으므로 실제 React browser/mobile
presentation, pairing UI와 private ingress는 이 증거에 포함되지 않는다. HTTP
dispatch의 bootstrap은 존재하지 않는 thread 오류를 냈고 atomic bootstrap은
T3 UI와 같은 WebSocket 경로에서만 성공했다.

Disposable SecondBrain Project의 Supervised thread에서는 `AGENTS.md`가 요구한
`tasknote_auditor`가 첫 backstage action으로 실행되어 `NO_OWNER`와 기존 schedule
alert를 보고했고, native `semantic_authority` subagent와 그 안의 추가 auditor
lifecycle도 관찰됐다. 일반 개념 질문 하나가 226.8초와 중첩 auditor 호출을
사용했으므로 매 turn audit 정책에는 명확한 latency와 recursion 비용이 있다.
반면 지정한 hook trace directory는 비어 있었고 provider log에도
SessionStart/PreToolUse/PostToolUse/Stop hook event가 없었다. 따라서 AGENTS와
native subagent 적용은 관찰됐지만 project hooks, automatic temporal briefing과
OptMem injection parity는 증명되지 않았다.

### VCS와 장애 관찰

Ordinary no-write turn은
`refs/t3/checkpoints/<base64url(threadId)>/turn/{0,1}`에 parent 없는 T3 commit을
만들었다. 두 checkpoint tree는 같았고 Git branch, index, working tree 및
colocated Jujutsu working copy와 `main` bookmark는 변하지 않았다. 이는
checkpoint **capture**만의 PASS다. T3의 Jujutsu driver는 여전히
`implemented: false`다.

별도 disposable thread의 explicit revert에서는 base marker를 commit한 뒤
tracked marker를 수정하고 untracked 파일을 추가했다. 두 번째 checkpoint 뒤
turn 1로 revert하자 marker는 base로 복원되고 untracked 파일은 삭제됐으며
turn 2 hidden ref도 제거됐다. Git HEAD와 `main` bookmark는 유지됐지만 colocated
Jujutsu working copy의 두 변경은 빈 새 working commit으로 바뀌었다. 즉 T3의
Git revert가 Jujutsu가 추적하던 사용자 변경을 실제로 폐기하므로 canonical
Jujutsu repository에 대한 explicit revert gate는 **FAIL**이다. Ordinary turn에
사용자가 요청하지 않은 revert가 실행되는 것은 관찰되지 않았다.

별도 disposable diagnostic에서는 MCP child를 종료한 뒤 같은 receipt 조회가
새 MCP child에서 성공했다. T3 process 종료와 수동 재시작도 위와 같이
확인했다. Direct contract에서 open conversation은 `conversation.list`에 `open`
상태로 남았다. 그러나 T3가 disconnect나 crash를 자동으로 semantic pending
receipt로 바꾸는 lifecycle seam은 증명되지 않았다. Codex turn의 명시적
interrupt, browser approval 화면, reboot와 production ingress/recovery는
실행하지 않았다.

### 현재 gate 판정

이 표가 현재 candidate의 최신 판정 권위다. `PASS`는 적힌 격리 범위를 넘지
않는다.

| Gate | 판정 | 현재 증거와 남은 경계 |
|---|---|---|
| Permission default | **FAIL** | T3 기본은 Full access다. 수동 Supervised는 provider의 untrusted/read-only까지 전달됐지만 이를 강제하는 안정된 server/project policy가 없다. |
| Checkpoint capture | **PASS** | ordinary no-write turn에서 hidden refs만 생성되고 Git tree/index/branch와 colocated Jujutsu WC/bookmark는 불변이었다. |
| Explicit revert와 Jujutsu | **FAIL** | driver는 미구현이며 disposable explicit revert가 tracked/untracked 변경과 colocated Jujutsu working-copy 변경을 실제로 폐기했다. |
| Codex auth parity | **PASS** | auth를 복사하지 않은 evaluation `CODEX_HOME`에서 fresh T3 Codex thread가 실제 provider turn을 완료했다. |
| `AGENTS.md`와 hook parity | **PARTIAL** | AGENTS 행동은 관찰됐지만 SessionStart, Pre/PostToolUse, Stop hook과 automatic temporal/OptMem injection은 관찰되지 않았다. |
| Native subagent parity | **PASS** | `tasknote_auditor`, native semantic subagent와 nested lifecycle이 실행됐다. 226.8초와 중첩 감사 비용은 policy 재검토 근거다. |
| SecondBrain MCP parity | **PARTIAL** | bounded context와 receipt E2E는 compatibility switch에서 통과했다. Pinned 기본 elicitation protocol은 T3가 처리하지 못한다. |
| Disconnect/reconnect | **PARTIAL** | Backend live turn의 pending user-input은 새 WebSocket에서 동기화하고 응답해 완료했다. T3 restart 뒤에는 completed metadata만 재조회했다. 실제 browser client, provider resume, in-flight recovery와 reboot는 미증명이다. |
| Agent-neutral contract implementation | **PASS** | exact candidate commit의 30개 direct test와 CLI/MCP smoke에 한정한다. |
| Canonical SecondBrain adoption | **UNPROVEN** | 의도적으로 canonical checkout과 vault를 연결하지 않았다. |
| Cooperative revision-aware writer | **PASS** | disposable direct tests에서 owner revision, expected revision, conflict와 replay 계약을 검증했다. Canonical adoption 증거는 아니다. |
| Non-cooperating Obsidian writer race | **UNPROVEN** | 실제 concurrent Obsidian/Sync writer와 충돌 시험을 하지 않았다. |
| Capability profile separation | **FAIL** | MCP가 mutation을 포함한 11개 tool을 모두 노출하며 read-only profile이 없다. |
| Private ingress | **UNPROVEN** | loopback만 사용했고 firewall, Tailscale와 production credential 경계를 변경하지 않았다. |

## SecondBrain handoff candidate

SecondBrain의 `agent-neutral-interface` branch는 다음 항목을 committed
executable candidate로 제공한다. production branch나 canonical vault의
계약으로 채택하기 전에 production activation gate와 호환 flag 없는 T3 종단
gate를 통과해야
한다.

- repository 밖에서도 호출할 수 있는 versioned read/context operation과
  bounded 결과 형식,
- task·일정·학습·결정 변경의 operation과 expected-revision 또는 동등한
  concurrent-write 보호,
- turn identifier에 대해 `reconciled`, `no-op`, `needs-review`, `pending` 중
  하나를 기록하고 다시 조회하는 receipt,
- read-only structural audit와 proposal-only semantic audit의 분리된 command,
  JSON 결과, exit code와 lock/missed-run 계약.

이 interface는 Codex hook과 cross-project MCP가 같은 semantic core를 호출하게
해야 한다. T3 내부 event나 SQLite schema는 이 계약의 권위가 될 수 없으며,
공개 lifecycle seam이 없다면 instruction·receipt·background audit의 eventual
consistency를 명시적으로 선택한다.

## 후보 비교

### T3 Code

원하는 새 chat, reconnect, approval와 process lifecycle을 이미 함께
제공한다. 대신 alpha upstream의 SQLite/event model, injected developer
instruction, mandatory project scope, Git checkpoint와 provider adapter를
받아들여야 한다. Project 선택은 cwd와 checkpoint scope를 드러낼 뿐 실제 권한을
강제하지는 않는다. ADR 0009의 narrow non-Git conversation workspace와 명시적
repository 단계로 이 차이를 숨기지 않고 현재는 gate 뒤에 둔다.

### Codex App Server 위의 thin gateway

T3의 Git/VCS opinion을 피하고 Codex 계약에 더 가깝게 만들 수 있다. 그러나
현 단계에서는 web/mobile client, auth, session persistence, reconnect와
approval UI를 새 application으로 만들어야 한다. 안정된 독립 application
소유자가 생기거나 T3의 gate가 장기간 해소되지 않을 때 재검토한다.

### SSH와 native Codex 유지

가장 신뢰할 수 있는 복구 경로이고 T3 장애 시에도 반드시 남긴다. 하지만
web/mobile의 공통 thread UI와 client disconnect 뒤 reconnect를 제공하지
않으므로 목표 오케스트레이터를 대체하지 못한다.

## 현재 상태와 목표 상태 계약

- **현재 선언 상태**: ADR 0010의 `jungblee` user service가 non-Git
  conversation workspace에서 pinned T3를 loopback으로 실행한다. 이는
  operator-only bounded rollout이며 완성된 web/mobile 결과가 아니다.
- **목표 완전 상태**: private client에서 non-Git conversation workspace의
  fresh Codex thread를 만들고 재접속할 수 있다. T3는 runtime만 소유하며
  bounded SecondBrain context와 reconciliation은 committed provider-neutral
  contract를 통해 처리한다. 실제 repository는 별도 gate 뒤의 명시적 Project로
  추가하며, T3 장애 시에도 SSH native Codex와 local vault가 남는다.
- **현재 허용 열화**: browser 접근은 key-only SSH local forwarding을 사용하며,
  fresh thread마다 Supervised를 수동 선택하고 compatibility transport와
  best-effort lifecycle projection을 사용한다. Codex 복구는 기존 SSH session
  경로이며 Obsidian transport lifecycle은 ADR 0008이 별도로 소유한다.
- **금지 상태**: evaluation을 production으로 보고, canonical checkout을 기본
  Project로 연결하고, broad `$HOME`/multi-repository workspace나 public port를
  열고, T3 installer/updater를 쓰거나 T3 DB를 semantic authority로 취급한다.
- **격리 증명**: 기존 Codex auth의 좁은 재사용, AGENTS 적용, native subagent,
  compatibility switch를 쓴 Supervised MCP/receipt와 backend reconnect는
  disposable data에서 관찰됐다. 이는 package-only 선언 상태를 production으로
  승격하지 않는다.
- **미증명, 부분 증명 또는 실패**: project hooks와 automatic SessionStart
  context, 기본 Codex MCP approval parity, destructive Jujutsu revert, 실제
  browser pairing과 mobile access, T3 reboot recovery, private ingress와
  canonical writer concurrency는 위 최신 gate 표의 `FAIL`, `PARTIAL` 또는
  `UNPROVEN` 상태다. Obsidian service의 별도 증거가 이 항목을 대신하지
  않는다.

## 검증과 재검토

이 ADR의 결정 당시 Nix 구성은 T3 package 선택까지만 증명했다. 현재 service와
listener의 선언 권위는 ADR 0010이고, 실제 활성화·pairing·fresh thread와 receipt는
계속 별도 runtime evidence다. 격리 평가는 disposable repository에서 provider
login, hook event, checkpoint refs, approval mode와 reconnect를 각각 판정한다.
canonical activation 뒤에는 별도로 boot, process crash, private ingress,
pairing, sync outage와 reconciliation recovery를 실제 Orion에서 시험한다.

다음 중 하나가 생기면 이 결정을 재검토한다.

- upstream이 permission default와 checkpoint/Jujutsu policy를 제공한다.
- T3가 Codex의 `mcpServer/elicitation/request`와
  `item/permissions/requestApproval`을 지원해 evaluation compatibility switch를
  제거할 수 있다.
- 검토 가능한 작은 server-side policy patch가 upstream 수렴 경로와 함께
  필요해진다.
- T3 injected instruction이나 provider adapter가 SecondBrain hook contract를
  보존하지 못한다.
- Codex App Server 기반 gateway를 독립적으로 소유할 application 경계가
  생긴다.
- T3의 runtime DB나 Git metadata가 semantic authority로 새기 시작한다.

## 근거

- [T3 Code v0.0.33 permission modes](https://github.com/pingdotgg/t3code/blob/v0.0.33/docs/user/permission-modes.md)
- [T3 Code v0.0.33 checkpoint reactor](https://github.com/pingdotgg/t3code/blob/v0.0.33/apps/server/src/orchestration/Layers/CheckpointReactor.ts)
- [T3 Code v0.0.33 Git checkpoint implementation](https://github.com/pingdotgg/t3code/blob/v0.0.33/apps/server/src/vcs/GitVcsDriver.ts)
- [T3 Code v0.0.33 source-control discovery](https://github.com/pingdotgg/t3code/blob/v0.0.33/apps/server/src/sourceControl/SourceControlDiscovery.ts)
- [OpenAI Codex App Server](https://learn.chatgpt.com/docs/app-server)
