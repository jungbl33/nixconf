# ADR 0007: T3를 목표 오케스트레이터로 채택하되 canonical 활성화를 잠근다

- 상태: Accepted
- 날짜: 2026-08-22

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
provider-process lifecycle을 한 표면에서 제공하지 못한다. 반대로 T3의
Project는 주제나 agent 역할이 아니라 writable filesystem workspace 경계다.
따라서 사용자가 매 대화마다 역할을 고를 필요는 없지만, 어느 repository를
수정할 수 있는지는 숨겨서는 안 된다. SecondBrain을 일반 질문의 기본
Project로 쓰는 것은 가능하지만, 모든 repository를 포함하는 broad inbox를
만들어 project 선택을 없애지는 않는다. 다른 repository 작업은 그 root의
Project에서 시작하고, 향후 provider-neutral SecondBrain interface를 통해
필요한 semantic context만 공유하는 구조가 목표다.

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

SecondBrain에는 project-local Codex hooks와 instruction이 존재하지만,
cross-project operation과 `reconciled`, `no-op`, `needs-review`, `pending`을
발행하는 committed provider-neutral CLI/MCP 계약은 아직 없다. 로컬 dirty
worktree에만 있는 script를 Orion service의 안정된 interface로 간주하지
않는다.

2026-08-22의 repository 관찰에서 committed 실행 표면은 project-local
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
- 현재 수직 결과는 Orion Home에 pinned T3 CLI를 공급하는 **격리 평가
  capability**다. T3 daemon, listener, firewall opening, T3-specific private
  ingress와 audit timer는 활성화하지 않는다. 이는 목표 사용자 경험의
  완성이 아니라 activation gate를 검증하기 위한 현재 상태다.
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

canonical SecondBrain을 대상으로 boot-persistent T3 user service를 만들기
전에 다음 조건을 모두 충족해야 한다.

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

## 2026-08-23 격리 평가 1차 시도

첫 통합 시도는 SecondBrain `agent-neutral-interface` branch의
`259ed95ac70f181747734cca27a9a43ab2622c2c` commit과
`numtide/llm-agents.nix`의
`50e05f7a7cc039d39d53bc77c132d9457f990375` commit이 공급하는 pinned T3
Code v0.0.33을 대상으로 했다. SecondBrain checkout은
`/tmp/nixconf-t3-e2e.t4EFcG/secondbrain`, trusted 평가 config는
`/tmp/nixconf-t3-e2e.t4EFcG/eval-home`에 격리했다. 어느 경로도 canonical
working copy가 아니며 인증 material을 복사하지 않았다.

명시된 선행 gate가 실패했으므로 T3 process, Codex thread, T3-integrated MCP
process, T3 database와 integration용 conversation state root를 만들기 전에
평가를 중단했다. direct test가 소유한 임시 MCP와 state fixture는 이 종단
runtime과 별개다.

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

| Activation question | 판정 | 증거와 남은 경계 |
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

다음 시도는 여섯 strict finding이 SecondBrain owner에 의해 reconcile되거나
선행 정책이 명시적으로 바뀐 뒤 시작한다. 가장 작은 수직 목표는 unrelated
disposable Git Project의 fresh Supervised Codex thread가 disposable
SecondBrain stdio MCP에서 bounded context를 얻고, caller-owned no-op receipt를
멱등적으로 기록하며, client disconnect/reconnect 뒤에도 T3 state를 semantic
authority로 만들지 않는 결과다.

## SecondBrain handoff candidate

SecondBrain의 `agent-neutral-interface` branch는 다음 항목을 committed
executable candidate로 제공한다. production branch나 canonical vault의
계약으로 채택하기 전에 위 strict prerequisite와 T3 종단 gate를 통과해야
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
instruction, mandatory project boundary, Git checkpoint와 provider adapter를
받아들여야 한다. Project 선택은 filesystem 권한을 분명하게 하는 장점이지만
“어디서든 무엇이든 말한다”는 진입에는 한 단계의 비용이다. 이 비용을 넓은
filesystem 권한으로 숨기지 않고, 목표로 채택하되 현재는 gate 뒤에 둔다.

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

- **현재 선언 상태**: Orion Home은 pinned `t3` executable을 isolated
  evaluation capability로 선택하고, 어떤 T3 daemon이나 listener도 자동
  생성하지 않는다. package 선택은 완성된 web/mobile 결과가 아니다.
- **목표 완전 상태**: private client에서 repository Project를 명시한 fresh
  Codex thread를 만들고 재접속할 수 있다. T3는 runtime만 소유하며 bounded
  SecondBrain context와 reconciliation은 committed provider-neutral contract를
  통해 처리한다. T3 장애 시에도 SSH native Codex와 local vault가 남는다.
- **현재 허용 열화**: web/mobile production surface가 아직 없으며 Orion
  접근과 Codex 복구는 기존 key-only SSH session 경로를 사용한다. Obsidian
  transport의 boot/crash lifecycle은 ADR 0008이 별도로 소유한다.
- **금지 상태**: evaluation을 production으로 보고, canonical checkout에
  연결하고, broad filesystem inbox나 public port를 열고, T3
  installer/updater를 쓰거나 T3 DB를 semantic authority로 취급한다.
- **미증명**: 실제 pairing, Codex login 재사용, hooks/subagent/MCP parity,
  mobile access, T3 reboot/crash recovery와 reconciliation은 아직
  `UNPROVEN`이다. Obsidian service의 별도 증거가 이 항목을 대신하지 않는다.

## 검증과 재검토

Nix 구성과 평가는 T3 package가 Orion에만 선택되고 service와 listener가
선언되지 않았다는 사실까지만 증명한다. 격리 평가는 disposable repository에서 provider
login, hook event, checkpoint refs, approval mode와 reconnect를 관찰한다.
canonical activation 뒤에는 별도로 boot, process crash, private ingress,
pairing, sync outage와 reconciliation recovery를 실제 Orion에서 시험한다.

다음 중 하나가 생기면 이 결정을 재검토한다.

- upstream이 permission default와 checkpoint/Jujutsu policy를 제공한다.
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
- [OpenAI Codex App Server](https://developers.openai.com/codex/app-server)
