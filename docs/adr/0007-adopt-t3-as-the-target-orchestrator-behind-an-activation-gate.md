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
  capability**다. daemon, linger, listener, firewall opening, Tailscale,
  Obsidian sync 승격과 audit timer는 활성화하지 않는다.
- 평가는 canonical repository가 아닌 disposable checkout과 별도
  `T3CODE_HOME`에서만 수행한다. 매 새 thread의 첫 메시지 전에 Supervised를
  명시한다. T3의 service installer, self-updater, `npx ...@latest`와 자체
  Tailscale Serve mutation은 사용하지 않는다.
- BB와 Herdr는 현재 Orion의 package-only 평가 capability로 남긴다. T3의
  실제 대체 경로가 검증되기 전에는 이 ADR이 그 package를 제거하는 근거가
  아니다. Claude Code 역시 별도의 기존 사용자 capability이며 이번 결정이
  제거하지 않는다.
- Obsidian continuous sync의 수명 주기는 ADR 0004가 계속 소유한다. T3
  채택만으로 sync service, Tailscale 또는 semantic timer를 함께 승격하지
  않는다. 이들은 writer concurrency, credential, network와 missed-run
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

## 후보 비교

### T3 Code

원하는 새 chat, reconnect, approval와 process lifecycle을 이미 함께
제공한다. 대신 alpha upstream의 SQLite/event model, injected developer
instruction, Git checkpoint와 provider adapter를 받아들여야 한다. 목표로
채택하되 현재는 gate 뒤에 둔다.

### Codex App Server 위의 thin gateway

T3의 Git/VCS opinion을 피하고 Codex 계약에 더 가깝게 만들 수 있다. 그러나
현 단계에서는 web/mobile client, auth, session persistence, reconnect와
approval UI를 새 application으로 만들어야 한다. 안정된 독립 application
소유자가 생기거나 T3의 gate가 장기간 해소되지 않을 때 재검토한다.

### SSH와 native Codex 유지

가장 신뢰할 수 있는 복구 경로이고 T3 장애 시에도 반드시 남긴다. 하지만
web/mobile의 공통 thread UI와 client disconnect 뒤 reconnect를 제공하지
않으므로 목표 오케스트레이터를 대체하지 못한다.

## 상태 계약

- **선언된 완전 상태**: Orion Home은 pinned `t3` executable을 isolated
  evaluation capability로 선택하고, 어떤 T3 daemon이나 listener도 자동
  생성하지 않는다. 실제 Orion generation 활성화와 CLI 실행은 별도 증거다.
- **허용 열화**: web/mobile production surface가 아직 없으며 Orion 접근과
  Codex 복구는 기존 key-only SSH 경로를 사용한다. Obsidian Sync는 ADR
  0004의 수동 tmux 복구를 유지한다.
- **금지 상태**: evaluation을 production으로 보고, canonical checkout에
  연결하고, public port를 열고, T3 installer/updater를 쓰거나 T3 DB를
  semantic authority로 취급한다.
- **미증명**: 실제 pairing, Codex login 재사용, hooks/subagent/MCP parity,
  mobile access, reboot/crash recovery, sync와 reconciliation은 아직
  `UNPROVEN`이다.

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
