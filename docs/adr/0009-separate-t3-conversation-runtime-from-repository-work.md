# ADR 0009: T3의 conversation runtime과 repository 작업을 단계적으로 분리한다

- 상태: Accepted
- 날짜: 2026-08-24
- 선행 결정: [ADR 0007](0007-adopt-t3-as-the-target-orchestrator-behind-an-activation-gate.md)
- 후속 결정: [ADR 0010](0010-activate-the-orion-t3-loopback-rollout.md)은
  완전 gate가 닫히기 전 operator-only loopback 제한 운영을 bounded exception으로
  활성화한다. 이후 종료 안정화(`KillMode=mixed`)는
  [Orion T3 종료와 로그인 유지](../orion-desktop-lifecycle.md)에 반영했다.
  2026-12-13에 SecondBrain MCP·일간 maintenance·`Conversation` 전용 워크스페이스
  결합은 퇴역·제거했으며, 저장소 작업의 checkpoint/revert 및 Jujutsu 소유권
  경계만 유지한다.

## 맥락

ADR 0007은 T3 Code를 Orion의 목표 web/mobile orchestration surface로
선택하고 canonical activation을 격리 시험 뒤로 미뤘다. 이후의 실제 시험은
T3, Codex App Server와 SecondBrain 사이의 일부 종단 경로를 증명했지만,
서로 독립적인 세 위험을 하나의 gate로 묶고 있음을 드러냈다.

1. 일반 질문·학습·task·일정 대화는 repository를 직접 열지 않고 typed
   SecondBrain interface만으로 완결될 수 있다.
2. `nixconf` 같은 실제 repository 작업은 T3의 checkpoint와 revert가 그
   working copy 및 Jujutsu 상태에 안전해야 한다.
3. canonical SecondBrain checkout을 raw Project로 여는 것은 repository
   안전성 외에도 project-local hooks, temporal context와 Obsidian writer
   concurrency를 다뤄야 한다.

이 세 경우는 변화 원인, 권한, 수명 주기와 실패 피해가 다르다. Jujutsu
revert 결함이 일반 대화까지 영구히 막게 해서는 안 되지만, 그 결함을 피하려고
canonical vault나 `$HOME` 전체를 기본 Project로 주어서도 안 된다.

또한 T3의 Project는 process의 working directory, presentation과 checkpoint
scope다. 같은 UID로 실행되는 agent가 접근할 수 있는 파일을 kernel 수준에서
격리하는 sandbox가 아니다. 현재 T3 v0.0.33의 기본 Full access는 Codex에서
`approvalPolicy=never`, `sandbox=danger-full-access`로 이어지므로 Project 이름만
나누어서는 최소 권한 결과가 성립하지 않는다.

2026-08-24에 다시 확인한 T3 stable v0.0.33과 upstream source snapshot
`10626c537886b41b6d9fc404521512f4f3702157`도 다음 결함을 유지한다.

- 새 thread의 기본 mode가 Full access이고 server/project 수준의 강제
  Supervised policy가 없다.
- Codex App Server의 `mcpServer/elicitation/request`와
  `item/permissions/requestApproval`을 runtime에서 처리하지 않는다.
- checkpoint를 끄는 설정과 동작하는 Jujutsu driver가 없다.

`llm-agents.nix` snapshot
`46e6a013fd49779cd2def2c98fa447f197da3fe7`은 T3 wrapper에 주입하는 provider
closure를 Codex 하나로 좁힐 수 있게 개선됐지만 T3는 여전히 v0.0.33이다.
상속된 user `PATH`의 다른 provider까지 거부하는 allowlist는 아니며, Codex
package만 0.149.1로 전진시켜도 위 protocol과 permission 결함은 닫히지 않는다.
현재 flake pin `50e05f7a7cc039d39d53bc77c132d9457f990375`는 그대로 둔다.
Provider closure를 좁히는 이득은 다음 compatible pin을 고를 때 함께 취하되,
이 통합 하나만으로 지금 pin을 움직이거나 production을 활성화하지 않는다.

SecondBrain `agent-neutral-interface` candidate는 bounded context, typed
operation과 conversation receipt를 같은 semantic core에서 제공한다. 그러나
현재 MCP는 mutation과 audit를 포함한 tool 11개를 한 profile로 모두
광고한다. 일반 대화용 최소 capability와, 새 T3 thread마다 자동으로
`context`/`conversation.open`/최종 receipt를 연결하는 안정된 lifecycle
projection은 아직 없다.

## 결정

### 1. 세 실행 범위를 독립적으로 승격한다

#### Conversation surface

일반 질문, 학습, 생각 정리, task와 일정 관리를 위한 기본 T3 Project는
canonical vault나 실제 개발 repository가 아니라 전용 **non-Git conversation
workspace**로 둔다. 목표 경로는 다음과 같다.

```text
/home/jungblee/.local/share/t3code/workspaces/conversation
```

이 directory는 broad `$HOME`가 아니며 durable authority도 아니다. 각 chat은
독립된 fresh Codex thread이고, 장기 연속성은 typed SecondBrain interface로만
읽고 쓴다. 이 non-Git Project가 실제 T3에서 checkpoint 없이 동작하는지는
production 활성화 전 disposable runtime에서 따로 증명한다.

이 workspace에 파일을 만들었다는 사실만으로 durable outcome이나
`reconciled`가 되지 않는다. 질문 과정의 temporary artifact는 cleanup으로
지워질 수 있다. 사용자가 durable artifact를 요구했다면 typed SecondBrain
operation/proposal 또는 명시적 repository handoff로 canonical owner에게
승격해야 하며, 그러지 못한 종료는 `pending` 또는 `needs-review`다. Durable
change가 애초에 필요하지 않은 대화만 `no-op`으로 끝낼 수 있다.

일반 질문은 SecondBrain capability 없이 처리한다. Task·일정·학습 상태나
durable change가 필요한 대화에는 SecondBrain이 이름과 정확한 CLI/MCP 표현을
소유하는 **conversation capability**를 사용한다. 이 capability는
다음만 제공한다.

- bounded context와 owner revision/provenance 조회,
- conversation open/get/list와 네 가지 reconciliation 상태,
- task·일정·학습·결정에 대한 revision-aware typed mutation 또는 proposal,
- pending/needs-review 재발견.

일반 conversation의 `context.get`은 unrelated cwd에서도 canonical vault의
temporal briefing과 bounded OptMem 결과를 owner revision/provenance와 함께
반환해야 한다. 이는 canonical checkout을 raw Project로 등록한다는 뜻이 아니다.
OptMem code가 trusted mutable vault에서 실행된다면 그 code revision과 실패
열화도 provider 계약의 일부로 검증한다. 기존 disposable E2E의 bounded context는
이 canonical temporal/OptMem 경로를 증명하지 않았다.

Typed mutation은 cwd와 무관하게 canonical Markdown을 바꾸므로 conversation
gate에서 writer conflict도 판정한다. Cooperating caller에는 owner revision,
atomic exchange/conflict preservation과 idempotent replay를 요구한다. Foreground
직접 반영은 현재 사용자가 명시한 mapped fact와 fresh revision으로 제한하고,
관찰된 competing write는 canonical 선택을 중단해 `needs-review`로 올린다.
Obsidian/Sync 같은 non-cooperating writer와 완전한 serializability는 증명하지
못했으므로 unattended runtime은 generic mutation tool을 받지 않는다.
다만 fresh revision과 bounded capacity·dependency·fixed-event 검토를 요구하며
owner의 느슨한 `scheduled`만 변경하는 전용 schedule-inference tool은
별도로 노출할 수 있다. 이 경로는 빈 값을 채우거나 같은 날짜에 시각만
보완하고 기존·만료 값을 덮지 않는다. 그 외 canonical 변경은 proposal로
남긴다.

구조·의미 audit tool은 같은 typed MCP에 노출할 수 있지만 일반 대화 adapter가
호출하지 않고 독립 maintenance가 소비한다. Bulk/raw file write와 정책 변경은
capability에서 제외한다. 이 ADR은 별도 task database나 아직 존재하지 않는
`--profile` 같은 CLI 문법을 발명하지 않는다.

Production provider code도 명시적 version authority가 필요하다. private vault
전체를 Nix source로 가져오지 않고, SecondBrain이 분리한 filtered code-only
release/closure를 exact revision으로 pin해 executable과 lifecycle projection을
함께 공급한다. 현재처럼 mutable checkout의 `secondbrain` executable을 직접
부르는 경로는 disposable evaluation에만 허용한다. Code-only package가 없는
상태를 Nix wrapper나 revision을 확인하지 않는 mutable path로 정상화하지 않는다.

#### Repository Projects

실제 개발 작업은 repository root 하나마다 operator가 명시적으로 추가한
별도 Project에서만 수행한다. conversation workspace가 다른 repository를
포함하거나 위임받은 broad working directory가 되지 않는다.

사용자가 일반 chat에서 repository 변경을 요청한 경우에도 agent가 그
workspace의 권한을 조용히 넓히지 않는다. 목표 UX는 repository 이름과 변경
범위를 확인한 뒤 같은 T3 표면에서 해당 Project의 **새 thread**로 handoff하는
것이다. 이 선택은 agent/role 선택이 아니라 operator에게 보이는 target/scope
선택이다. 그 자체가 권한을 grant하거나 confine하지 않으며 Unix identity/DAC,
systemd hardening과 Codex sandbox/approval이 mutation 권한을 별도로 집행한다.
전달할 context는 raw conversation history가 아니라 bounded handoff 또는
SecondBrain의 typed context여야 한다. T3가 이 handoff를 안정된 public
contract로 제공하지 못하는 동안에는 사용자가 repository Project를 직접
선택해야 하며, “어떤 chat에서든 바로 구현”은 미완성 UX로 보고한다.

다음 조건이 닫히기 전에는 `nixconf`, `push_swap` 또는 다른 Jujutsu working
copy를 production T3 Project로 등록하지 않는다.

- 해당 root의 trust 선택이 명시적이다.
- checkpoint를 끌 수 있거나 실제 Jujutsu driver가 동작한다.
- explicit revert가 tracked, staged, untracked와 Jujutsu working-copy 상태를
  보존·복구하는 계약을 갖는다.
- repository의 `AGENTS.md`가 실제 provider thread에 적용된다.

2026-10-22의 명시적 Nixconf/T3 보완 요청은 이미 등록된 `nixconf` Project의
저장소 조사·수정·가벼운 검증을 허용한다. 위 조건을 일반적으로 통과했다고
해석하지 않고, 승인된 repository 작업의 제한 운영으로 취급한다. 각
repository의 지침·서명 정책과 배포 승인 경계를 유지하며, 실제 프로젝트
연결·setup·독립 검토·PR 감시 절차는 루트 README가 소유하고 canonical
SecondBrain raw Project의 gate는 그대로 남는다.

2026-12-16부터 별도 checkout이 필요한 작업은 T3가 생성하는 plain Git worktree
(`delegate_task`의 `isolation: "worktree"` 등) 대신 `jj workspace add`로 만든
colocated jj workspace를 `t3_thread_launch`의 `existing_worktree`로 연결한다.
`jj 0.48+`의 colocated 저장소에서는 `jj workspace add`가 대응하는 Git
worktree도 함께 등록하므로, 모든 스레드가 하나의 jj topic·이력 모델 위에서
동작할 수 있다. 작업이 끝나면 `jj workspace remove`로 정리하며, 여러 workspace가
하나의 operation log를 공유하므로 다른 스레드의 작업을 건드리지 않도록 개별
변경의 되돌리기는 `jj abandon`·`jj rebase`로 처리한다(T3 checkpoint/revert와
전역 `jj undo`·`jj op restore`는 공유 상태를 함께 되감으므로 쓰지 않는다).

#### Canonical SecondBrain Project

일반적인 SecondBrain task·일정 대화는 conversation workspace의 typed MCP로
처리한다. canonical SecondBrain checkout을 raw T3 Project로 등록하는 것은
필수 전제가 아니며 마지막 단계다. repository gate 외에 다음이 확인될 때만
선택한다.

- SessionStart, Pre/PostToolUse와 Stop hook parity,
- project-local SessionStart의 temporal briefing/OptMem injection,
- project-local subagent policy의 비용과 실패 방식,
- raw vault를 대상으로 한 VCS recovery.

### 2. durable transaction lifecycle은 공개된 semantic contract를 사용한다

T3 SQLite와 내부 event를 scrape하여 reconciliation을 추론하지 않는다. 목표
경로는 caller-owned conversation ID를 사용하고 다음 외부 결과를 보장해야
한다.

```text
ordinary T3 turn → direct answer
focused durable state lookup → bounded context only
durable action → conversation open + bounded owner revision
               → Codex typed operation/review
               → reconciled | no-op | needs-review | pending receipt
               → get/list/review로 재발견
```

Durable transaction은 응답 전에 receipt를 조회해 검증하고, open 뒤 crash한
상태는 review/maintenance에서 발견한다. 일반 chat과 read-only lookup에는
receipt가 없다는 것이 정상이며 T3 thread lifecycle을 semantic lifecycle로
승격하지 않는다. `nixconf`는 T3 내부 SQLite schema를 구독하거나 SecondBrain
의미 규칙을 대신 구현하지 않는다.

### 3. production runtime은 Orion host-local 결과로 둔다

Conversation conformance gate가 닫힌 뒤 첫 Nix 수직 결과는
`hosts/orion/t3/t3-runtime.nix` 같은 Orion host-local capsule 하나가 소유한다.
재사용 소비자가 없는 agent registry나 범용 AI feature DSL은 만들지 않는다.
그 capsule은 다음을 함께 제공한다.

- Codex-only provider closure가 결합된 concrete T3 package와 pin된
  SecondBrain code-only provider,
- `jungblee` Home Manager user service,
- loopback-only listener,
- mode `0700`의 runtime/config root와 non-Git conversation workspace,
- restart/start-limit, `KillMode=control-group`과 private `UMask`,
- exact executable, arguments와 mutable prerequisite의 runtime observation.

목표 writable path는 하나의 broad state directory가 아니라 수명과 복구 의미로
나눈다. 이 경로들은 아직 생성하지 않는다.

```text
T3 base/state    /home/jungblee/.local/state/t3code/orion
T3 Codex home    /home/jungblee/.local/state/codex/t3-orion
SecondBrain state /home/jungblee/.local/state/secondbrain/orion-v1
conversation cwd /home/jungblee/.local/share/t3code/workspaces/conversation
```

Unit은 shell의 `$HOME` 확장에 의존하지 않고 이 absolute path를 사용한다. T3와
Codex runtime root, SecondBrain state root와 conversation workspace는 mode
`0700`을 유지한다. Codex home은 T3 base의 sibling이라 T3 DB reset/cleanup에
함께 지워지지 않는다. Nix가 생성하는 비밀 없는 policy projection과
user-owned writable state를 같은 파일로 덮어쓰지 않는다.

첫 제한 운영에서는 user cgroup의 memory, CPU와 task 수를 계측하고
`KillMode=control-group`으로 provider child를 함께 정리한다. 대표 conversation,
subagent와 repository build의 실제 peak 없이 shared `MemoryMax`, `TasksMax`나
동시 thread 수를 추측하지 않는다. 이후 hard limit를 두면 limit 도달이 무한
restart loop나 완료 receipt로 숨지 않고 provider-unavailable/pending 열화로
관찰되는 실패 주입을 먼저 통과해야 한다.

Obsidian Sync 외의 첫 번째 독립 user-manager lifecycle consumer가 생기는
시점에는 현재 Sync capsule이 가진 `linger`를 어느 한 application이 아니라
Orion의 shared user-manager policy로 옮긴다. 그 consumer가 T3, reconciliation
review 또는 audit 중 무엇인지는 이 ownership 규칙을 바꾸지 않는다. Package
설치, user service, private ingress와 semantic 효력은 각각 다른 증거로
판정한다.

Upstream의 `service install`, service updater, `npx ...@latest`와
`--tailscale-serve`는 사용하지 않는다. T3 provider binary는 absolute
Nix-owned Codex path를 사용하고 runtime에서 provider updater가
`canUpdate=false`, `updateCommand=null`인지 확인한다. 현재 pin의 wrapper는
다섯 provider를 PATH에 넣으므로 production에는 사용하지 않는다. Protocol
gate를 닫는 미래의 reviewed `llm-agents.nix` pin에서는 Codex-only provider
closure와 service의 minimal effective `PATH`를 함께 만들고, T3 provider
inventory에 Claude Code, Grok, OpenCode와 Cursor가 없다는 부정 검사를 수행한다.
Shared Home에 설치된 Claude Code가 user-manager environment에서 우연히 다시
발견되는 상태도 거부한다.

T3용 Codex configuration/session state는 direct SSH Codex와 분리된
service-specific `CODEX_HOME` 아래에 둔다. 기존 user authentication은 secret을
복사하거나 Nix store에 넣지 않고 그 home의 `auth.json` symlink가 mutable
`~/.codex/auth.json`을 가리키게 한다. Service process와 T3 provider는 이 direct
`CODEX_HOME`을 사용하며 T3 shadow-home mode는 사용하지 않는다. 이는 같은 UID
사이의 보안 격리가 아니라 config와 lifecycle ownership을 분리하는 장치다.
채택 시점의 Codex가 다른 credential backend를 쓴다면 이 경계를 다시
검증하고, 그 전까지 production credential 전달은 `UNPROVEN`이다. 모든 Project는
이 service-specific configuration에서 같은 versioned SecondBrain MCP와
conversation lifecycle projection을 받는다. Project-local hook은 repository
고유 보호만 더하며 task·일정 의미를 다시 구현하지 않는다.

초기 default model은 Sol이지만 provider, conversation capability나 service
이름과 결합하지 않는다. 모델은 service-specific Codex/T3 policy의 교체 가능한
runtime default이고, 모델 변경이 SecondBrain schema나 Nix module boundary를
바꾸지 않아야 한다.

### 4. private ingress는 별도 Orion network 결과가 소유한다

T3는 production에서도 loopback에만 bind한다. Tailnet이나 다른 private HTTPS
ingress를 채택할 경우 daemon, ACL, TLS/Serve mapping과 credential은 별도의
Orion system/network boundary가 소유한다. T3 process에 network policy 변경
권한을 주지 않고 public firewall port를 열지 않는다. 기존 key-only SSH
session/port-forward 경로는 평가와 장애 복구 경로로 남는다.

### 5. reconciliation review와 audit은 T3와 독립된 lifecycle이다

이 절의 activation 전제는 [ADR 0010](0010-activate-the-orion-t3-loopback-rollout.md)의
후속 운영 결정으로 충족됐다. Audit tool은 같은 typed MCP에 남기되 foreground
adapter가 intent로 gate하고, maintenance는 T3 thread에 의존하지 않는 Orion
user service/timer가 소유한다.

- **Reconciliation review**는 `open`, `pending`과 `needs-review` conversation을
  다시 발견하고 overdue/failure를 보고한다. T3 event를 receipt로 변환하거나
  임의로 final 상태를 만들지 않는다.
- **Structural audit**은 plugin/config/schema 진단이나 release 경계에서만
  read-only로 실행한다. Daily full structural scan은 하지 않는다.
- **Semantic model evaluation**은 하루 한 번 bounded preparation을 소비하고,
  clean, applied soft schedule, 또는 proposal 근거를 prepared finding에 저장한다.
  Unattended runtime은 generic mutation tool을 받지 않지만, fresh revision으로
  owner의 빈 `scheduled` 또는 같은 날짜의 느슨한 시각만 변경하는
  `secondbrain_schedule_infer_apply`를 사용할 수 있다. 기존·만료 값은
  보호한다. Cleanup·task 생성·lifecycle·due·dependency·fixed-event
  변경은 계속 proposal로 남긴다.

실행은 같은 `jungblee` UID와 SecondBrain state root를 사용하되 T3 DB, pairing,
thread lifecycle과 독립이다. Semantic runner만 기존 Codex auth와 service-specific
`CODEX_HOME`을 사용한다. Timer는 `Persistent=true`, stable KST-day identity,
bounded retry를 사용하고 마지막 typed receipt를 직접 검증한다.

## 권위와 state 지도

SecondBrain은 schema와 state transition 의미를, `nixconf`는 directory mode,
service/timer, network와 backup 실행 기반을 소유한다. T3와 Codex는 user-owned
runtime bytes/process를, operator는 credential 회전을, Obsidian Sync는 replica
transport만 소유한다. Doctor는 이 상태를 관찰할 뿐 어느 의미도 고치지 않는다.

| state | 의미 권위 | lifecycle·집행·loss 판정 |
|---|---|---|
| canonical SecondBrain Markdown | SecondBrain schema와 typed operation | user data로 보존; Sync는 transport일 뿐 backup/freshness 증거가 아님 |
| SecondBrain private state root | SecondBrain receipt/journal contract | `nixconf`가 mode와 미래 backup 실행을 소유; 유실 시 task 의미는 남지만 receipt/replay/audit evidence를 잃음 |
| T3 SQLite/runtime DB | T3 presentation/runtime | T3 user service가 소유; 유실 허용, semantic state loss로 보고하지 않음 |
| repository-local `refs/t3/checkpoints/*` | T3가 만든 VCS runtime metadata | 각 repository의 operator cleanup/recovery 경계가 소유; disposable 밖에서는 repository gate 전 생성 금지 |
| Codex thread/session/cache | Codex current-conversation runtime | service-specific home에서 재구성; T3 cleanup과 독립 |
| conversation workspace | 비권위 scratch cwd | `nixconf`가 mode/cleanup을 소유; durable owner로 승격하지 않은 파일은 유실 허용 |
| Codex auth와 T3 pairing material | operator credential | Nix store 금지, mode `0700`, operator가 회전 |

SecondBrain private state의 backup mechanism과 restore evidence는 아직 없으므로
현재 `UNPROVEN`이다. Obsidian Sync가 이 증거를 대신하지 않는다.

## 단계적 활성화

1. **완료 — package-only evaluation**: disposable data에서 integration facts를
   복원했다.
2. **부분 — Conversation conformance**: compatibility flag 없이 App Server request,
   Codex-only provider, 강제 permission, conversation capability와 lifecycle
   receipt를 disposable non-Git Project에서 검증한다.
3. **현재 — Loopback conversation runtime**: ADR 0010의 Orion user service와 SSH
   port forward로 제한 운영한다. 이는 web/mobile 완전 상태가 아닌 bounded
   rollout이다.
4. **현재 — SecondBrain maintenance runtime**: ADR 0010의 daily bounded
   semantic-evaluation user timer가 T3와 독립적으로 실행된다.
5. **Private ingress**: 별도 network result와 복구 증거가 닫힐 때 loopback
   service를 web/mobile 완전 상태로 승격한다.
6. **Repository Projects**: safe checkpoint/Jujutsu/revert와 project instruction
   gate를 통과한 root만 operator가 추가한다.
7. **Canonical SecondBrain Project**: raw checkout 접근이 실제로 필요하고
   hook·writer·recovery gate가 닫힌 경우에만 마지막으로 추가한다.

각 승격은 이전 결과의 권한을 암묵적으로 넓히지 않는다. 단계 3은 제한된
operator rollout으로 유효하지만 목표 web/mobile 완전 상태는 아니다.
Maintenance runtime은 독립 변화축이므로 conversation service보다 먼저 또는
나중에 승격될 수 있다. Repository와 canonical Project gate는 conversation
service 전체를 막지 않는다.

## 결과와 열화 계약

- **Conversation 완전 상태**: private client가 강제 Supervised의 fresh Codex
  thread를 열고, non-Git workspace에서 bounded context와 typed operation을
  사용하며, 모든 durable transaction 종료가 검증 가능한 receipt로 남는다.
  일반 chat과 read-only lookup에는 receipt가 없다. Reconciliation review가
  미완료 durable 상태를 재발견하고 receipt state의 backup/restore가 검증된다.
  T3는 loopback이고 별도 private ingress만 이를 전달한다.
- **Loopback 제한 상태**: 같은 conversation core를 SSH port forward로만
  운영한다. 실제 browser reconnect는 검증하지만 private ingress, reboot와
  unattended recovery가 닫히기 전에는 완전 상태로 보고하지 않는다.
- **T3 열화**: T3 DB가 없어져도 canonical data와 SecondBrain receipt는 남고,
  key-only SSH의 native Codex로 직접 복구할 수 있다.
- **MCP/lifecycle 열화**: 대화 표면은 살아 있어도 semantic operation을
  성공으로 숨기지 않는다. open receipt가 있으면 `pending` 또는
  `needs-review`로 재발견하고, open 전 실패 가능성이 남으면 완전 상태가
  아니라는 경고를 유지한다.
- **Sync 열화**: local vault write는 보존하지만 remote replica freshness는
  ADR 0008에 따라 `UNPROVEN`으로 남긴다.
- **금지 상태**: Full access default, broad `$HOME` Project, canonical vault의
  기본 Project 사용, Jujutsu repository에서 Git revert, public T3 port,
  upstream mutable updater, compatibility flag를 완전 상태의 protocol fix로
  표현하거나
  T3 DB를 semantic authority로 취급하는 상태다.
- **현재 미증명**: filtered SecondBrain provider package, 실제 non-Git Project,
  canonical temporal/OptMem retrieval, automatic lifecycle projection,
  cross-Project handoff, browser/mobile pairing과 reconnect, private ingress,
  semantic model evaluator, SecondBrain state backup/restore, boot/crash recovery
  및 production credential 전달이다.

## 현재 activation gate

### Loopback 제한 운영 gate

제한 운영을 conversation 완전 상태로 승격하기 전에 다음을 닫는다.

1. Supervised를 server/project 수준에서 강제하고 Full access fallback을
   거부할 수 있다.
2. T3가 Codex App Server의 `mcpServer/elicitation/request`와
   `item/permissions/requestApproval`을 처리한다.
3. Closed service `PATH`, provider policy와 runtime inventory가 Codex만
   노출하고 provider updater를 비활성화한다.
4. Filtered SecondBrain code-only provider와 lifecycle projection을 exact
   revision으로 공급한다.
5. Conversation capability가 bounded context와 typed operation/review/audit를
   노출하되 adapter가 intent로 foreground와 maintenance 호출을 분리한다.
6. Foreground explicit write는 revision/atomicity/replay와 readback을 검증한다.
   Non-cooperating Obsidian/Sync writer까지 직렬화하지 못하므로 unattended
   runtime에는 generic mutation을 노출하지 않는다. Fresh revision을 사용하는
   schedule-inference tool의 soft `scheduled` 변경만 예외이며, 그 외 변경은
   proposal/`needs-review`로 유지한다.
7. Unrelated cwd에서 canonical temporal briefing과 bounded OptMem을 owner
   revision/provenance와 함께 얻고 trusted code failure를 안전하게 열화한다.
8. Durable transaction의 lazy open/context/final receipt와 direct service
   `CODEX_HOME` credential 경계를 검증한다. 일반 chat에는 receipt를 만들지 않는다.
9. Disposable non-Git Project와 실제 browser를 SSH port forward로 연결해
   fresh thread, approval, disconnect/reconnect와 T3 restart를 종단 확인한다.
10. Unrelated cwd의 tool이 허용된 conversation workspace와 SecondBrain MCP를
   제외한 raw `$HOME`, SSH/Codex credential, private repository read·write 및
   승인되지 않은 network에 접근하지 못함을 부정 검사한다. Provider 자체의
   login은 계속 동작해야 한다. 실패하면 OS/service sandbox 또는 별도
   credential/tool identity가 필요하며 Project scope로 대체 증명하지 않는다.

### Web/mobile 완전 상태 gate

Loopback 제한 운영 뒤 다음을 별도로 닫는다.

1. Private HTTPS ingress와 credential owner가 승인되고 public interface에 T3
   port가 없음을 확인한다.
2. Reconciliation-review, structural/preparation과 semantic-evaluation timers가
   missed run, last success, failure와 overdue를 서로 구분해 보고한다.
3. Canonical vault와 SecondBrain private state의 backup/restore를 실제로
   연습한다.
4. Boot, process crash, pairing credential과 provider failure 뒤의 복구를
   확인한다.

### Repository와 canonical Project gate

일반 chat에서 explicit repository Project의 fresh thread로 handoff하는 UX,
checkpoint/Jujutsu/revert, repository `AGENTS.md`는 repository 단계의 gate다.
Project-local hooks, SessionStart temporal/OptMem injection과 direct raw-file
writer/recovery interaction은 canonical SecondBrain 단계의 gate다. Typed MCP의
non-cooperating writer conflict는 위 loopback gate에서 이미 판정한다. Raw
Project 고유의 결함과 미증명만 conversation service 전체의 blocker로 확대하지
않는다.

## 감수한 비용과 거부한 구조

하나의 기본 conversation Project를 두면 일반 대화 진입은 단순해지지만 실제
repository mutation에는 새 Project/thread handoff가 추가된다. 이는 숨은 broad
권한보다 감수할 수 있는 비용이다. Service-specific Codex home, maintenance
timers와 private ingress를 나누면 unit 수는 늘지만 credential, semantic review와
network policy의 독립 변경을 보존한다.

Canonical SecondBrain을 기본 Project로 쓰는 안, `$HOME` 전체를 포함하는 inbox,
모든 gate가 닫힐 때까지 하나의 거대한 runtime으로 묶는 안, T3 SQLite adapter와
consumer 없는 inactive Nix module/check는 거부한다. 이들은 각각 raw-vault 피해
반경, 권한 은폐, 독립 변화축의 결합, 두 번째 semantic authority와 거짓
완결성을 만든다.

## 검증과 재검토

이 ADR의 원래 결정은 Loopback 제한 운영 gate가 닫히기 전 Nix service를 만들지
않는 것이었다. 사용자는 이후 ADR 0010에서 남은 열화를 명시한 operator-only
bounded rollout을 먼저 사용하기로 결정했다. ADR 0010의 package, unit, state와
access path가 현재 실행 권위이며, 이 문서의 gate는 그 제한 운영을 완전 상태로
승격하기 위한 남은 조건이다. Private ingress는 계속 독립된 network 결과다.

다음 reviewed T3 tag를 package하는 exact `llm-agents.nix` commit과 filtered
SecondBrain conversation provider가 모두 생기면 disposable conformance를
반복한다. 최소한 compatibility flag 없는 두 App Server request, 강제
Supervised, Codex-only PATH, provider updater off, non-Git Project, bounded
temporal/OptMem과 lifecycle receipt가 함께 통과할 때 pin과 runtime을
전진시킨다.

T3가 이 경계를 장기간 제공하지 않거나 stable public lifecycle seam을 제공할
전망이 없으면, ADR 0007의 thin Codex App Server gateway 대안을 다시 비교한다.
OpenAI가 experimental WebSocket transport를 production 지원으로 승격하거나
별도 gateway owner가 생겼다는 사실만으로 자동 채택하지는 않는다.

## 근거

- [ADR 0007 격리 종단 evidence](0007-adopt-t3-as-the-target-orchestrator-behind-an-activation-gate.md#2026-08-23-격리-평가-2차-실행-evidence)
- [SecondBrain agent-neutral interface ADR](https://github.com/JaybinL33/SecondBrain/blob/259ed95ac70f181747734cca27a9a43ab2622c2c/docs/adr/0002-agent-neutral-semantic-interface.md)
- [OpenAI Codex App Server](https://learn.chatgpt.com/docs/app-server)
- [T3 permission modes](https://github.com/pingdotgg/t3code/blob/v0.0.33/docs/user/permission-modes.md)
- [T3 source-control model](https://github.com/pingdotgg/t3code/blob/v0.0.33/docs/user/source-control.md)
- [T3 background service lifecycle](https://github.com/pingdotgg/t3code/blob/v0.0.33/docs/user/background-service.md)
- [T3 2026-08-24 Codex runtime adapter snapshot](https://github.com/pingdotgg/t3code/blob/10626c537886b41b6d9fc404521512f4f3702157/apps/server/src/provider/Layers/CodexSessionRuntime.ts)
- [llm-agents.nix T3 package](https://github.com/numtide/llm-agents.nix/blob/46e6a013fd49779cd2def2c98fa447f197da3fe7/packages/t3code/package.nix)
