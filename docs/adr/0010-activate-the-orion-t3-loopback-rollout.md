# ADR 0010: Orion의 T3 loopback 제한 운영을 즉시 활성화한다

- 상태: Accepted
- 날짜: 2026-08-24
- 선행 결정: [ADR 0009](0009-separate-t3-conversation-runtime-from-repository-work.md)
- 현행 정합성 (2026-12-16): 본문의 초기 v0.0.33/CLI 기록 중 원격 접속과 desktop
  소유권은 [ADR 0021](0021-use-connect-and-ssh-for-orion-t3.md)이 대체했고, SecondBrain
  MCP 연동과 일간 maintenance 타이머는 [ADR 0009](0009-separate-t3-conversation-runtime-from-repository-work.md)의
  2026-12-13 기록대로 은퇴했다. T3 v0.1.14는 Codex의 `mcpServer/elicitation/request`와
  `item/permissions/requestApproval`을 모두 지원하므로, 2026-12-16에
  `hosts/orion/t3/t3-runtime.nix`의 임시 `features.tool_call_mcp_elicitation = false`
  호환 스위치를 제거했다. 현재 `t3code.service`는 LightDM/Xfce의
  `graphical-session.target`에서 `t3code-desktop`을 `KillMode=mixed`로 실행하고,
  Orion과 워크스테이션 모두 `codex`·`antigravity`·`claudeAgent`를 활성화한다.
  Loopback-only listener(`127.0.0.1:39773`), mode `0700` 상태 경로 분리, 영속
  키링 해제 경계는 그대로 유지된다.

## 맥락

ADR 0009는 T3 conversation runtime의 완전한 activation gate를 정의하고
package-only 상태를 유지했다. 그 결과는 위험을 정확히 드러냈지만 사용자가
원한 실제 chat entrypoint를 제공하지 않았다. 사용자는 남은 conformance 시험을
이번 활성화의 선행 조건으로 삼지 않고, 현재 가능한 operator-only 경로를 바로
사용하겠다고 결정했다.

결정 당시 pin에는 다음 제약이 있었다.

- T3 v0.0.33의 새 thread UI 기본값은 Full access이며 server-level default를
  Supervised로 바꾸는 공개 설정이 없다.
- 기본 Codex MCP elicitation request를 처리하지 않아 Codex의 documented
  compatibility feature switch가 필요하다.
- SecondBrain MCP는 provider-neutral typed context/mutation/audit 계약을
  공급하지만, T3 자체 lifecycle hook은 없다.
- private ingress와 browser/mobile recovery는 선언되지 않았다.

따라서 이 결정은 ADR 0009의 완전 상태를 달성했다는 선언이 아니다. 사용 가능한
loopback 결과를 먼저 운영하면서 남은 차이를 명시적으로 보존하는 bounded
exception이다.

## 결정

### Orion host-local user service

`hosts/orion/t3/t3-runtime.nix`가 T3 package, mutable directory, Codex projection,
provider policy와 `jungblee` Home Manager user service를 한 수직 결과로 소유한다.
User manager는 boot와 SSH logout 뒤에도 유지되며 T3 process failure를 재시작한다.

T3는 다음에서만 listen한다.

```text
127.0.0.1:39773
```

Public firewall port, Tailscale daemon/Serve와 upstream `service install`은 추가하지
않는다. 이 결정 당시 원격 경로는 기존 key-only SSH local forwarding이었다.
이후 private ingress ownership은 [ADR 0011](0011-adopt-tailnet-ingress-for-orion-t3.md)이
대체했으며 backend의 loopback bind와 SSH recovery path는 그대로 유지한다.

### Runtime과 credential

경로는 수명과 loss 의미로 나눈다.

```text
T3 state          /home/jungblee/.local/state/t3code/orion
T3 Codex home     /home/jungblee/.local/state/codex/t3-orion
SecondBrain state /home/jungblee/.local/state/secondbrain/orion-v1
conversation cwd /home/jungblee/.local/share/t3code/workspaces/conversation
```

네 directory는 mode `0700`이다. T3 pairing/session과 Codex session/cache는
operator-owned mutable runtime이다. SecondBrain state는 receipt, journal, proposal와
finding의 SecondBrain-owned recovery evidence다. 어느 것도 canonical Markdown의
task·일정·지식 권위를 대체하지 않는다.

Codex 인증은 Nix store로 복사하지 않는다. T3 전용 `CODEX_HOME/auth.json`은 기존
mode `0600`의 `/home/jungblee/.codex/auth.json`을 out-of-store symlink로 참조한다.
Provider configuration에는 secret이 없으며 Nix가 생성한다.

### Provider와 Project

T3 server는 pin된 package의 공개 `bin/t3` entrypoint를 실행한다. Package wrapper의
provider closure는 Codex 하나로 제한한다. 서비스 시작 때 mutable T3
`settings.json`의 provider policy만 원자적으로 reconcile한다.

- Codex는 exact Nix store executable과 direct service-specific `CODEX_HOME`을
  사용한다.
- Claude Agent, Cursor, Grok과 OpenCode는 disabled다.
- 기존 explicit provider instance도 제거해 legacy provider disable을 우회하지
  못하게 한다.
- provider update check는 disabled다.
- Project와 fresh thread의 default model은 `gpt-5.6-sol`이다. Codex fallback
  config와 T3 auxiliary text generation은 reasoning effort `max`를 사용하지만,
  T3가 각 turn에 보낸 selection이 이를 덮을 수 있으므로 fresh-thread effective
  effort는 UI에서 확인하기 전까지 `UNPROVEN`이다.

T3는 login shell에서 PATH를 다시 합칠 수 있으므로 wrapper closure만을 provider
allowlist 근거로 쓰지 않는다. Codex-only wrapper, Settings의 explicit disabled
state와 absolute Codex binary가 함께 최종 launch policy를 이룬다.

Default Project는 mode `0700`의 non-Git `Conversation` workspace다. Start의
auto-bootstrap은 Full-access draft thread까지 만들기 때문에 사용하지 않는다.
Pre-start가 Project를 offline 등록하고 이 pin의 exact already-exists 결과만
idempotent success로 받아들인다. 실제 chat은 UI에서 여는 fresh thread다.
Canonical SecondBrain과 실제 development repository는 T3 Project로 자동
등록하지 않는다.

### SecondBrain 연결

현재 canonical checkout의 executable은 private vault와 OptMem coupling 때문에
mutable path에서 실행한다. Nix-owned preflight가 provider provenance
`259ed95ac70f181747734cca27a9a43ab2622c2c`의 좁은 executable surface와 현재
content blob을 비교한다. Markdown, task, planning data와 memory projection의
일반적인 dirty state나 later data commit은 이 gate의 대상이 아니다. Provider
code가 바뀌면 nixconf의 manifest를 함께 review하기 전까지 service가 실패한다.

Codex MCP projection은 canonical executable과 one private state root를 사용하고,
11개 typed context/conversation/mutation/review/audit tool을 enable한다. Foreground
MCP는 optional이라 SecondBrain 장애가 일반 질문을 막지 않지만, durable request는
실패를 사용자에게 드러낸다. MCP mutation은 expected owner revision과
SecondBrain의 atomic/idempotent contract를 계속 사용한다.

SecondBrain에 독립 lifecycle artifact가 없으므로 `nixconf`는 임시 Codex-specific
adapter를 제공한다. Adapter는 새로운 schema나 task 의미를 정의하지 않고 이미
존재하는 typed tool의 호출 순서만 projection한다.

```text
ordinary question → direct answer, no SecondBrain audit/receipt
focused task state → bounded context only
durable action → lazy conversation.open + current owner revision
               → typed operation/proposal/review
               → one transaction receipt + get verification
```

이 instruction은 best-effort provider behavior이고 T3 title/auxiliary call에도
주입되므로 intent gate가 필수다. Read-only lookup과 일반 답변은 receipt를 만들지
않는다. 첫 durable MCP call 전 crash를 관찰하는 T3 lifecycle hook은 없으며,
receipt는 열린 durable transaction만 증명한다.

### 독립 daily maintenance

`secondbrain-maintenance.timer`는 매일 04:15 KST(최대 15분 random delay)에
T3 thread/HTTP/SQLite를 거치지 않고 pinned `codex exec --ephemeral` one-shot을
실행한다. 같은 service-specific `CODEX_HOME`, canonical MCP, UID와 state root를
사용하지만 foreground와 별도 unit/timeout/retry 상태를 가진다. Maintenance
invocation은 MCP를 required로 override하고 read-only/approval-never를 사용한다.
Canonical proposal/receipt 기록은 sandbox shell이 아니라 typed MCP server
경계에서만 일어난다.

Provider는 stable KST-day identity로 `review.list`와 bounded semantic preparation을
읽고 TaskNotes의 mapped state·schedule·dependency·project·`timeEstimate`와
`timeEntries`를 평가한다. Maintenance 전용 Codex invocation은
`secondbrain_mutation_apply`를 enabled tools에서 제외하고, `scheduled`만
변경할 수 있는 `secondbrain_schedule_infer_apply`만 추가로 노출한다.
Provider는 bounded capacity·dependency·fixed-event 검토와 fresh revision 뒤
owner의 다음 느슨한 activation/check-in을 추론해 반영할 수 있다.
이 날짜·시간은 절대적 약속이나 실제 수행 evidence가 아니다. 시각이
다소 부정확하더라도 실행 가능한 근거리 cue가 `null`이나 불필요하게 먼
값보다 낫다. Provider는 빈 값을 timed cue로 채우고, human-selected
날짜를 유지한 채 시각만 더하거나, private operation provenance가 현재
값이 model-authored임을 증명할 때만 주기적으로 재조정한다. 빈 값에서
추론한 cue는 날짜와 시각을 함께 소유하지만, human-selected date에 더한
시각은 그 날짜 안의 time-only cue만 소유한다. Latest explicit typed
schedule touch는 같은 값을 재확인한 경우에도 model authorship을 취소한다.
Provenance가 없거나 tied·malformed·mismatched이면 human/unknown으로 보호한다.
Raw UI가 값을 다른 값으로 바꿨다가 exact same text로 되돌린 ABA는 별도
vault marker 없이 판별할 수 없는 잔여 한계다. User-explicit future
TaskNotes `scheduled`는 do-not-remind-before/다음 확인 경계다. Model cue가
만료되면 다음 근거리 cue로 이동할 수 있지만 수행을 추론하지 않고
owner-scoped check-in을 남긴다. Human/unknown 만료 값은 이월하지 않고
`scheduled:null` 정리 proposal과 상태·defer-until 질문을 남긴다. Cleanup, task 생성,
lifecycle·due·dependency·fixed-event 판단은 먼저 proposal로 남긴다. Mapped
`blockedBy`만 live dependency state이며 본문 activation 링크는 설명 evidence다.
Dependency proposal을 사용자가 승인하면 다음 관련 foreground 요청에서 fresh
revision의 `task.dependencies`로 exact 관계를 반영하고 proposal을 superseded로
withdraw한다. `review.resolve` 자체는 canonical state를 쓰지 않는다.
`rolling_planner.py --apply`와 raw vault filesystem write도 금지한다. Core가 저장한
completed evaluation과 마지막 `conversation.get`이 `no-op`, `reconciled`,
또는 `needs-review`를 증명해야 unit이 성공한다. 일정 시간을 정확한
notification trigger로 사용하지 않으므로 주기는 매일 04:15 KST를 유지한다.
같은 maintenance contract generation의 완료·reviewable receipt가 이미 있으면
systemd retry는 새 model turn을 소비하지 않고 typed receipt를 바로 재검증한다.
Structural audit은 계약 진단이 있을 때만 실행해 매일의 불필요한 전체 검사를
피한다.

### Permission 열화

Service-specific Codex base default는 `workspace-write`, `on-request`,
`auto_review`다. T3는 thread 생성 시 선택한 runtime mode를 App Server 요청으로
override할 수 있다. 현재 v0.0.36에서 T3 UI의 permission default와 server-side
Supervised 강제 seam은 다시 검증되지 않았으므로 **새 thread의 첫 메시지 전에
Supervised를 선택해야 한다**. 이 선택을 생략해도 안전하다고 문서화하지 않는다.

MCP server 자체는 trusted local typed interface이므로 enabled tool은 Codex
configuration에서 auto-approved한다. Pin된 T3가 처리하지 못하는 modern MCP
elicitation은 service-specific Codex feature switch로 legacy supported transport를
사용한다. 이는 upstream parity 수정이 아니라 bounded compatibility exception이다.

## 사용과 복구

NixOS switch 뒤 service는 즉시 user manager의 `default.target`에서 시작한다.
재부팅은 필요하지 않다.

Orion에서 pairing URL을 발급한다.

```nu
t3-orion-pair
```

Client에서 SSH forward를 유지하고 출력된 URL을 browser에 연다.

```nu
^ssh -NT -o ExitOnForwardFailure=yes \
  -L 127.0.0.1:39773:127.0.0.1:39773 orion
```

T3가 실패해도 key-only SSH에서 native `codex`와 canonical SecondBrain을 직접
사용할 수 있다. T3 state loss는 UI/thread presentation loss이지 canonical
semantic state loss가 아니다. SecondBrain private state loss는 canonical task를
지우지는 않지만 receipt/replay evidence를 잃으므로 같은 것으로 취급하지 않는다.

`scripts/doctor.nu --host orion`은 user service, exact process argv, 네 private
root와 loopback listener를 read-only로 관찰한다. 이는 browser pairing이나
semantic receipt 성공의 대리 증거가 아니다.

Maintenance는 `systemctl --user status secondbrain-maintenance.timer`와
`journalctl --user -u secondbrain-maintenance`로 관찰한다. Service의 process exit만
보지 않고 같은 날의 typed receipt readback을 성공 기준으로 쓴다.

## 감수한 비용과 재검토 trigger

다음을 명시적으로 감수한다.

- 매 fresh thread의 Supervised 수동 선택,
- compatibility feature switch,
- mutable canonical provider executable의 narrow fingerprint gate,
- Codex-specific best-effort lifecycle adapter,
- 하루 한 번의 독립 semantic model turn과 review queue,
- 결정 당시 SSH-forward operator access만 제공한 제한된 remote UX. 이 항목은
  이후 ADR 0011의 owner-only tailnet ingress로 대체됐다.

다음 중 하나가 생기면 exception을 제거한다.

- T3가 server/project-level safe default와 두 App Server request를 지원한다.
- SecondBrain이 versioned conversation capability와 lifecycle projection을
  공급한다.
- Filtered code-only provider가 canonical bounded OptMem을 지원한다.
- 별도 private ingress와 recovery result가 채택된다. 이 trigger는 ADR 0011로
  충족됐다.

Repository Project와 canonical raw Project는 ADR 0009의 독립 gate를 계속 따른다.

## 2026-08-30 pin 호환성 교정

일반 input update가 `llm-agents.nix`
`65ca78376903260aec548a63faadb59bb6599ef8`, T3 v0.0.36과 Codex v0.151.0으로
runtime pin을 이동했다. 선언된 user unit은 boot에서 enabled 상태로 실제 시작을
시도했지만, `ExecStartPre`의 strict App Server 검사가 더 이상 지원되지 않는
`approval_policy = "untrusted"`를 거부했다. 반복 실패 뒤 systemd start limit에
도달했으므로 package 설치나 unit enablement가 실제 runtime 효력을 보장하지 않았다.

같은 update에서 T3의 wrapped output은 더 이상 과거의 내부
`libexec/t3code/apps/server/dist/bin.mjs`를 직접 노출하지 않는다. Nix package가
지원하는 공개 `bin/t3` wrapper를 service start, offline Project 등록, operator
pairing과 tailnet launch broker의 공통 실행 경계로 바꿨다. Wrapper는
`providerPackages = [ codexPackage ]`로 구성해 disabled provider executable을
closure와 launch PATH에서 제거한다. Mutable settings의 provider disable 정책은
UI/provider schema에 대한 별도 방어로 유지한다.

Codex base policy는 exact v0.151.0 binary의
`--strict-config app-server --listen stdio://` smoke가 받아들이는 `on-request`로
옮겼다. `workspace-write`와 `auto_review`는 유지한다. 이 smoke는 config parse와
App Server startup만 증명하며 T3 thread의 effective Supervised mode를 증명하지
않는다. v0.0.33에서 얻은 auth, permission, hook과 reconnect evidence도 새 pin에
자동 승계하지 않는다.

`t3code-unit-contract`는 이제 공개 wrapper, Codex-only provider closure와 내부
entrypoint 부재를 검사한다. Tailnet broker test는 공개 CLI의 exact pairing argv를
검사하고, doctor는 version 고정 문자열 대신 현재 Nix store의 pinned T3
implementation과 exact loopback argv를 관찰한다. 이 교정은 bounded rollout의
bootability를 복구한 것이며 ADR 0009의 repository/Jujutsu gate를 닫지 않는다.

## 증거 경계

이번 변경은 사용자의 결정에 따라 추가 conformance test를 activation prerequisite로
삼지 않는다. `t3code-unit-contract`는 generated unit, runner, provider policy,
Codex/MCP projection과 금지된 public/updater 경계를 정적으로 검사한다. 실제 service
activation, pairing, browser access, fresh thread와 receipt는 switch 뒤의 runtime
evidence이며 이 ADR과 build만으로 PASS라고 주장하지 않는다.
