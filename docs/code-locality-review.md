# Code locality 전수 검토 — 2026-11-10

This review records the `2026-11-10` trial snapshot (not the later V2 architecture).
See the owning commits for the current checks and implementation.

이 기록은 `exp/code-locality`의 첫 파일 재배치 뒤에 수행한 재검토다.
스킬의 기본 출발점은 **클래스 없는 한 소스의 주 절차**이며, 현재 구조에 유지 가산점을
주지 않았다. Nix에는 직접 attrset·표준 모듈 식으로 적용했다. 함수·객체·파일은
기본형보다 해석·상태 추적·자원 조정 비용을 줄일 때 유지했다. 명확한 코드까지 줄을
바꾸기 위해 다시 쓰지는 않았다.

## 범위와 결과

- 최초 선택 트리의 코드·설정 **101개**를 전부 검토했다. 현재 실험의 98개와
  `exp/cosmic-rules`에만 있는 3개다. 후자는 별도 실험 소유권을 유지해 읽기 전용으로 검토했다.
- Nix 안의 shell·Python payload와 각 파일의 실제 소비자도 범위에 포함했다.
- 별도의 문서·프롬프트·참고 자료 39개는 코드 개수에 넣지 않았다. 경로·설계 설명을
  맞추되 conversation adapter·secretary prompt의 권위 계약과 비규범 DOCX 원본을
  구조 변경 명목으로 다시 쓰지 않았다. 생성 캐시와 외부 upstream 소스는 repo 코드가 아니다.
- 표의 수정/유지는 **후속 전수 검토** 기준이다. 유지 파일도 첫 단계의 이동·분할은
  포함할 수 있다. 모든 파일 검토와 모든 줄 재작성은 다른 주장이다.

일반 패키지 전달 체인을 제거하고 기능별 표준 모듈을 사용했다. 당시 기준
상태 없는 bridge 클래스를 `run_once`로 바꾸고(이후 V2 상태 관리로 `ActivityBridge`
복원), 시험의 자원 정리를 `main` 안에 모았다. Doctor는 주
관측 절차와 작업 구획으로 순서를 드러냈다. HTTP·parser·unittest callback, 동시 요청의
lock 소유자, durable ACK·SQLite snapshot은 실제 호출·상태·실패 계약 때문에 유지했다.
기존 이름·테스트·ADR 자체는 유지 근거로 쓰지 않았다.

## 검증과 한계

- 현재 Nix 77개 parse·nixfmt 통과. JSON·TOML, Python AST, 변경 Python의 Ruff,
  두 JavaScript 시험의 문법 확인.
- 네 호스트의 선언 평가 비교: 패키지와 순서 동일, 모듈 warning·실패 assertion 없음.
  세 workstation은 시스템·Home drvPath도 동일했다. Orion은 재작성한 bridge와
  test-only 클래스를 제거한 Tailnet 소스 및 그 파생 wrapper 경로가 달라졌다.
  이 차이는 동작 시험으로 확인했으며 store hash 전체를 지워 비교하지 않았다.
- bridge 5개·exporter 7개·Tailnet 16개 회귀 시험 통과. 구/신 bridge CLI 12개와
  모의 CLI adapter 7개의 출력·상태·실패 동작 비교 통과. 실제 SecondBrain·운영 DB는 미접근.
- Doctor의 기존 fixture와 새 native process 정상·오류 입력 검증, Nu 0.112.2/0.116.1
  구문 검사 통과. 실제 호스트 전체 관측은 실행하지 않았다. 구버전 지원에 필요한
  `str downcase`는 0.116.1에서 deprecation 경고가 남으며 0.112.2에는 새 이름이 없다.
- native profile 시험은 CLI에서 분리된 server chunk를 텍스트로 찾아 모의 호출한다.
  현재 0.1.7 CLI·server 입력 모두 6개 경우 통과. 실제 attach·CDP·입력·로그인은 검증하지 않는다.
- shutdown 초기화 실패 2개 모의시험과 fixture import 무부작용 확인. 실제 GUI·keyring·shutdown,
  compositor 키보드 UX, editor region folding, 배포·재시작은 이번 검증 범위 밖이다.

## 파일별 판정

아래 파일명과 판정은 `2026-11-10` 당시 trial 스냅샷의 기록이다. 이동한 파일의 링크는 현재 위치로 연결한다.
2026-11-11의 Home 재배치와 선택 계약은 [Home 안내](../home/README.md)를 따른다.

| 파일 | 판정 | 기본형과 비교한 변경 또는 유지 이유 |
| --- | --- | --- |
| `.envrc` (2026-11-25 제거) | 유지 | direnv가 읽는 고정 진입점을 두 줄로 직접 표현한다. 함수·생성기는 평가 시점과 의존성만 늘린다. |
| [.gitignore](../.gitignore) | 유지 | Git 패턴 형식 자체가 소비 계약이다. 캐시·result·Python bytecode 제외를 직접 적는다. |
| [.helix/languages.toml](../.helix/languages.toml) | 유지 | Helix가 읽는 nixd 설정을 직접 적는다. 공통 식은 기존 contract로 비교하며 생성 계층을 추가하지 않는다. |
| [.zed/settings.json](../.zed/settings.json) | 유지 | Zed가 읽는 nixd 설정을 직접 적는다. 공통 식 외의 editor별 키를 억지로 공통화하지 않는다. |
| [checks/access.nix](../checks/access.nix) | 수정 | Removed the single-use TCP range forwarding helper and made its condition direct at the actual firewall predicate. The RDP projection resolves nullable package/meta fields to a completed diagnostic view; port membership owns the repeated firewall interpretation. Launcher/profile identity snapshots serve several artifact checks. |
| [checks/assertions.nix](../checks/assertions.nix) | 수정 | falseAssertion remains a completed predicate that hides lazy upstream assertion-message evaluation and the exactly-one-rejection invariant; its unreachable second assertion truth branch was removed. Four pure predicate cases preserve lazy messages and missing/duplicate rejection errors. Each invalid composition and expected message is now read together. |
| [checks/default.nix](../checks/default.nix) | 수정 | This is the flake-required completed checks result; individual cohesive checks hide parsing, fixture ownership, and failure diagnostics instead of exposing intermediate state to flake.nix. |
| `checks/desktop-matrix.nix` (2026-11-25 퇴역) | 유지 | Exact-package/fragment/required-attribute predicates produce named failures and reuse real normalization rules. Fallback missing-artifact scripts let diagnostics remain evaluable without silently accepting the missing capability. |
| [checks/doctor.nix](../checks/doctor.nix) | 수정 | The native-process fixture accepts ordinary argv and Electron process titles; it rejects incorrect executable, keyring flag, app path, extra sandbox-disabling argument and old web mode. |
| [checks/editors.nix](../checks/editors.nix) | 유지 | projectExpressionContract is applied twice and intentionally compares the project expression contract rather than unrelated editor settings; callers receive one named check result. |
| [checks/package-search.nix](../checks/package-search.nix) | 수정 | Removed hasPackage, which only forwarded builtins.elem. Package-name projection and prefix membership still express wrapped-package identity rules. Labels and booleans are local to this completed check, not a repository-wide assertion DSL. |
| [checks/project-shell.nix](../checks/project-shell.nix) | 유지 | direnvContract hides the same six-field integration invariant at two consumers; it does not select packages or manage a second environment. |
| [checks/secondbrain.nix](../checks/secondbrain.nix) | 유지 | Unit paths are artifacts consumed by multiple local checks. Embedded shell verifies expected lines, forbidden capabilities, and executable runner identity in one sequential build-local lifecycle. |
| [checks/t3-activity-bridge-test.py](../checks/t3-activity-bridge-test.py) | 수정 | Removed the four-method bridge-object/report Protocol facade (2026-11-10 기준; 이후 V2 상태 관리로 `ActivityBridge` 복원). Tests configure the actual classless operation with partial where one scenario repeatedly invokes it; reports use the same JSON keys as the CLI. |
| `checks/t3-desktop-shutdown-test.py` (2026-11-25 정리) | 수정 | Merged the single-use run(args) procedure and CLI setup into one guarded main. Moved private D-Bus and X display construction inside the existing cleanup scope, initialized optional child handles before construction and made cleanup tolerate partial construction. Process log is a with-owned resource; constructor failure now closes it. Expanded dense statements without changing timeouts, signals or fixture security settings. |
| `checks/t3-native-profile-test.mjs` (2026-11-25 정리) | 수정 | Resolved current split-bundle layout: read the supplied CLI bundle and, only when setUpTab is absent, require exactly one explicit dynamic import of a same-directory server-*.mjs chunk and read it as text. |
| `checks/t3-native-viewport-test.cjs` (2026-11-25 정리) | 유지 | Returns a checked complete source declaration, hiding source indices and boundary checks from the viewport-publication caller. |
| `checks/t3-session-keyring-test.py` (2026-11-25 정리) | 수정 | Moved operational module-level work into main guarded by __name__. Named the immutable subprocess program KEYRING_FIXTURE and formatted both procedure flows; import now performs no fixture launch. |
| `checks/t3-session-prepare-test.py` (2026-11-25 `checks/t3.nix`로 통합) | 수정 | Moved all operational module-level work into guarded main. Named the immutable Nix expression PREPARE_EXPRESSION, preserving its exact contents, and reflowed dense statements. |
| [checks/t3-sqlite-event-export-test.py](../checks/t3-sqlite-event-export-test.py) | 수정 | The bridge fixture now performs one run_once operation directly (2026-11-10 기준; 이후 V2 상태 관리로 `ActivityBridge` 복원). Lost-ACK capture is supplied as an explicit operation argument, replacing post-construction mutation of bridge.capture. No new fixture class or wrapper-call chain was added. |
| `checks/t3-tailnet-launch-test.py` (ADR 0021 퇴역) | 수정 | running_server constructs stdlib ThreadingHTTPServer, assigns the fake runtime before starting the serving thread, and keeps existing context-managed shutdown/join. |
| [checks/t3.nix](../checks/t3.nix) | 유지 | Nullable package resolution fails with specific capability diagnostics. Embedded shell/Python keeps each generated-unit check and its failure handling local; no live services, credentials, or browsers are started. |
| [checks/theme.nix](../checks/theme.nix) | 유지 | Path normalization is intentionally independently verified against production single-writer behavior. Runtime-hook validators own their build-local scratch files and closure checks; no generic validation registry was introduced. |
| [flake.lock](../flake.lock) | 생성물 유지 | Nix가 해석하는 생성된 입력 pin 그래프다. 절차형 코드로 바꿀 대상이 아니며 이 실험은 입력을 갱신하지 않는다. |
| [flake.nix](../flake.nix) | 수정 | The remaining explicit host/channel constructors hide distinct hardware, stable/unstable, and external dependency choices. A generic host factory or input registry would make those choices harder to see. |
| [hosts/neumann/default.nix](../hosts/neumann/default.nix) | 유지 | Constructor arguments bind foreign hardware/Home Manager modules and pinned provider packages; merging these with another host would add switches and hide concrete differences. |
| [hosts/neumann/hardware-configuration.nix](../hosts/neumann/hardware-configuration.nix) | 유지 | This independently generated machine fact set changes under hardware detection; the consumer needs complete mounts/drivers, not the discovery details. |
| [hosts/neumann/network.nix](../hosts/neumann/network.nix) | 유지 | The UUID, connection/interface identity, and addressing method must change together; there is no constructor, registry, or additional state transfer. |
| [hosts/orion/activity-capture/activity-capture-runtime.nix](../hosts/orion/activity-capture/activity-capture-runtime.nix) | 유지 | Separate entrypoint artifacts own actual systemd completion/failure/retry boundaries. Audit/bridge helpers hide typed protocol validation; loops retain pre/post ACK checks, bounded batches, private temporary output, frontier identity, and no-op readback. T3 process state is not TaskNotes state. |
| [hosts/orion/activity-capture/t3-activity-bridge.py](../hosts/orion/activity-capture/t3-activity-bridge.py) | 수정 | Replaced the configuration-only ActivityBridge object and four public mode methods with run_once (2026-11-10 기준; 이후 V2 상태 관리로 `ActivityBridge` 복원). The object did not protect durable state or lifetime: each method independently reloaded state. Keeping it required tracing self configuration and a lock descriptor returned from another method. One procedure now makes acquisition, phase order, and finally-close visible together. |
| [hosts/orion/activity-capture/t3-sqlite-event-export.py](../hosts/orion/activity-capture/t3-sqlite-event-export.py) | 유지 | Retained the already classless export_events principal operation and its supporting boundaries because they remove concrete database, privacy, and durability knowledge from the caller. Retention does not depend on old tests or old helper names. |
| [hosts/orion/default.nix](../hosts/orion/default.nix) | 수정 | The remaining outer constructor binds actual pinned app/provider/Home Manager dependencies. Runtime, graphical session, and activity capabilities have separate resource/state ownership and return complete modules. |
| [hosts/orion/desktop-session.nix](../hosts/orion/desktop-session.nix) | 유지 | Its public result is the existing private user graphical session; T3 and Grok consume that lifecycle without coordinating a second graphical backend. |
| [hosts/orion/grok-bot.nix](../hosts/orion/grok-bot.nix) | 유지 | Pinned Grok package selection is independent from the host channel. The result owns only the existing GUI autostart and browser association, with no extra Bot backend or permission policy. |
| [hosts/orion/hardware.nix](../hosts/orion/hardware.nix) | 유지 | Physical mount and boot-device details have an independently generated lifecycle; no wrapper/helper is present to remove. |
| [hosts/orion/home.nix](../hosts/orion/home.nix) | 유지 | The two 1Password wrappers share the same concrete executable; their scripts each return one completed command process. Remote Zed runtime remains separate from workstation GUI settings. |
| [hosts/orion/memory.nix](../hosts/orion/memory.nix) | 유지 | Device-backed swap and compressed-memory priorities are related allocation decisions; no generic tuning layer or mutable state interface is added. |
| [hosts/orion/secondbrain/secondbrain-runtime.nix](../hosts/orion/secondbrain/secondbrain-runtime.nix) | 유지 | Pre/post canonical blob checks must run separately because external state may change. Calendar-day/period values are snapshots used for receipt identity; helper boundaries hide complete preflight/readback operations and preserve private scratch cleanup. |
| `hosts/orion/t3/t3-connect.conf` (upstream 기본값으로 퇴역) | 유지 | systemd가 읽는 공개 Connect 식별자 drop-in이다. 별도 생성기·레지스트리·자격정보를 추가하지 않는다. |
| `hosts/orion/t3/t3-desktop.nix` (`hosts/orion/t3/t3-runtime.nix`로 인라인됨) | 수정 | The artifact capsule hides private libsecret ABI selection, atomic owned-settings preparation, occupied-port refusal, and persistent unlocked-keyring readiness. Those are complete preparation results used by the runtime, not generic callbacks or an extra backend. |
| [hosts/orion/t3/t3-runtime.nix](../hosts/orion/t3/t3-runtime.nix) | 유지 | The generated scripts are actual startup/pair entrypoints with independent failure results. Provider updates remain disabled, Codex-only pinned package authority (2026-11-10 당시 Codex-only) and atomic mutable settings preserved; preflight checks repeat only where external canonical state can change. |
| `hosts/orion/t3/t3-tailnet-launch.py` (ADR 0021 퇴역) | 수정 | Removed the LaunchServer TCP subclass used only by tests; production already creates UnixLaunchServer. The isolated test now instantiates ThreadingHTTPServer directly. |
| `hosts/orion/t3/t3-tailscale-ingress.nix` (ADR 0021 퇴역) | 유지 | Start/stop/onboard scripts have distinct systemd/operator effect lifetimes. Argument lists are reused by automatic and interactive paths; port predicates express the same allowed-range semantics at several firewall scopes. Partial handler cleanup and private socket ownership stay local. |
| [hosts/torvalds/default.nix](../hosts/torvalds/default.nix) | 유지 | Foreign package/hardware/Home Manager dependencies are true composition inputs. The optional matrix (`desktop-matrix`는 2026-11-25 퇴역) is selected as an independent boot configuration, not reconstructed via unrelated feature flags. |
| `hosts/torvalds/desktop-matrix-specialisation.nix` (2026-11-25 퇴역) | 유지 | The consumer can include/omit the entire experimental session matrix without inspecting its compositor/package/lifecycle internals. Keeping its selection explicit preserves the existing disabled-by-default experiment. |
| `hosts/torvalds/desktop-matrix.nix` (2026-11-25 퇴역) | 유지 | The session definitions are immutable input records, metadata and artifacts are completed outputs. The mapping centralizes repeated desktop entry/launcher identity rules and keeps shutdown/startup ownership explicit; no open-ended feature registry is created. |
| [hosts/torvalds/fingerprint.nix](../hosts/torvalds/fingerprint.nix) | 유지 | The explicit password-only service set avoids fixed-point recursion while the derived active fingerprint service assertion catches omissions. Those are actual privilege constraints, not removable redundant booleans. |
| [hosts/torvalds/hardware-configuration.nix](../hosts/torvalds/hardware-configuration.nix) | 유지 | The UUIDs, boot modules, and device properties change as a hardware-detection unit. No generic hardware abstraction or extra forwarding layer is retained. |
| [hosts/torvalds/memory.nix](../hosts/torvalds/memory.nix) | 유지 | These values address the machine usable-memory constraint and priorities; merging them into a shared fleet default would hide host-specific meaning. |
| [hosts/torvalds/power.nix](../hosts/torvalds/power.nix) | 유지 | The existing hardware power policy is independently selected and changed; its consumer does not need its concrete service options. It contains no unused function wrapper. |
| [hosts/turing/default.nix](../hosts/turing/default.nix) | 유지 | Its narrow constructor binds external modules/packages. A generalized host constructor would replace concrete hardware differences with additional branching and caller knowledge. |
| [hosts/turing/hardware-configuration.nix](../hosts/turing/hardware-configuration.nix) | 유지 | The file has an independent hardware discovery/change lifecycle; no redundant helper/factory survives inside it. |
| [hosts/turing/input.nix](../hosts/turing/input.nix) | 유지 | The udev device match and event override must change together. Hiding those concrete quirks prevents the host manifest from tracking low-level device behavior. |
| [hosts/turing/memory.nix](../hosts/turing/memory.nix) | 유지 | Swap/zram choices are concrete per-machine decisions and have no generic state container or unnecessary callable layer. |
| [hosts/turing/power.nix](../hosts/turing/power.nix) | 유지 | The script is an actual lifecycle callback whose successful completion applies the wake-device setting; the service owns failure and rerun behavior. It is not a separately managed background loop. |
| [profiles/baseline.nix](../profiles/baseline.nix) | 유지 | Signature enforcement, disabled implicit flake trust, cache policy, and bounded collection are reviewed authority decisions. Explicit true/false values are not discarded merely because upstream currently defaults to them. |
| [profiles/nix-ld.nix](../profiles/nix-ld.nix) | 수정 | The short dedicated result expresses a host-wide extension ABI contract and explains its limits, without a generic package loader abstraction. |
| [profiles/sshd-policy.nix](../profiles/sshd-policy.nix) | 유지 | The named keyed-wheel predicate exposes a real authorization condition, not arbitrary implementation detail. The precondition must be checked at the composed system where accounts and declared keys are known. |
| [profiles/tailscale-client.nix](../profiles/tailscale-client.nix) | 유지 | The module hides no routing registry: it declares the single client and invariant policy. Explicit absence of an auth key/up flags and untrusted virtual interface are security decisions. |
| [profiles/workstation/gaming.nix](../profiles/workstation/gaming.nix) | 유지 | Its three concrete network authority inputs decide distinct Steam capabilities. The returned module includes graphics/audio assertions, allowing the caller to forget setup prerequisites. |
| [profiles/workstation/package-search.nix](../profiles/workstation/package-search.nix) | 유지 | The caller chooses the external database module; this result owns comma cache and Nushell-only command-not-found hooks together, preventing duplicate shell hooks and unpackaged runtime databases. |
| [roles/jungblee-workstation/browser-vault.nix](../roles/jungblee-workstation/browser-vault.nix) | 유지 | Validated package mainProgram ties the actual launcher to MIME and 1Password browser allowlist identity; the caller need not coordinate those security-sensitive projections. |
| [roles/jungblee-workstation/default.nix](../roles/jungblee-workstation/default.nix) | 수정 | The retained role is a concrete Jungblee OS/Home capability: its account/Home assertions and graphical session must compose atomically. Semantic appearance is shared data, external modules/packages are genuine dependencies; imports remain static and no global input registry exists. |
| [roles/jungblee-workstation/greeter.nix](../roles/jungblee-workstation/greeter.nix) | 수정 | The retained cursor input crosses Home/OS presentation formats, while the module hides non-root system-user validation, PAM keyring support, and this capability cache trust policy. |
| [roles/jungblee-workstation/home/appearance.nix](../home/desktop/appearance.nix) | 수정 | The retained completed Stylix/font/cursor projection lets the persona name semantic families while this module owns font packages and upstream target policy; unrelated app settings do not leak into its contract. |
| [roles/jungblee-workstation/home/btop.nix](../home/apps/btop.nix) | 유지 | The generated reload script is the actual Noctalia callback artifact; Btop settings, template output, hook ordering, and runtime refresh are close enough to read as one operation. |
| [roles/jungblee-workstation/home/default.nix](../home/workstation.nix) | 수정 | Bare installation-only GUI choices remain inline; substantive app modules hide real settings, runtime hooks, or mutable-file contracts. Import sequence and inline package module position are preserved. |
| `roles/jungblee-workstation/home/desktop-matrix.nix` (2026-11-25 퇴역) | 수정 | Only the completed community-maintenance artifact is captured by the outer constructor. Shell startup/action/maintenance scripts own distinct lifecycle effects; Lua helpers capture actual compositor state and return callbacks required by Hyprland. No generic desktop DSL or hidden session registry was added. |
| [roles/jungblee-workstation/home/ghostty.nix](../home/apps/ghostty.nix) | 수정 | The module keeps terminal settings, service reload, Bat syntax ownership, and Noctalia template opacity protocol together; the short callback artifact hides the real service reload effect. |
| [roles/jungblee-workstation/home/helix.nix](../home/apps/helix/desktop.nix) | 유지 | Theme template output and the SIGUSR1 refresh callback form a completed operation distinct from language server policy. Shared CLI editor tools remain owned by the user capsule. |
| [roles/jungblee-workstation/home/niri.nix](../home/desktop/niri.nix) | 수정 | The compositor file retains one direct settings declaration: input, window/layer states, directional shortcut grammar, and template projection must be understood together. Repetition is concrete key data; a generator would hide state-specific actions and override order. |
| [roles/jungblee-workstation/home/noctalia.nix](../home/desktop/noctalia.nix) | 수정 | The independent worker owns readiness/frontier/receipt/retry state and cannot gate shell liveness. Its helpers hide validated receipt snapshots and idempotent completion operations; mutable paths, bounded polling, and failure semantics remain in this file. |
| [roles/jungblee-workstation/home/noctalia/10-shared-ui.toml](../home/desktop/noctalia/10-shared-ui.toml) | 유지 | 완성된 portable UI preset 입력을 한 TOML 파일에서 읽는다. 호스트별 wallpaper·session과 Nix 소유 정책은 다른 입력이다. |
| [roles/jungblee-workstation/home/remote-access.nix](../home/desktop/remote-access.nix) | 유지 | Profile marker, mutable directory, and seed path are genuinely shared by activation, launcher, passthru, and verification. The launcher owns unique-marker validation; activation preserves user changes and private file modes. |
| [roles/jungblee-workstation/home/starship.nix](../home/apps/starship.nix) | 유지 | The palette-token map is completed immutable input data, not an extensible registry. The staged document and final mv must remain ordered after template rendering; no helper exposes unfinished mutation state. |
| [roles/jungblee-workstation/home/theme/apply-receipt.json](../home/desktop/theme/apply-receipt.json) | 유지 | palette publisher와 관측기가 공유하는 완성된 JSON receipt template이다. 복제하면 schema와 색 키의 동기화 책임이 늘어난다. |
| [roles/jungblee-workstation/home/theme/community-cache-ready.py](../home/desktop/theme/community-cache-ready.py) | 유지 | The file already uses the baseline classless procedure. |
| [roles/jungblee-workstation/home/theme/community-inventory.nix](../home/desktop/theme/community-inventory.nix) | 유지 | Putting the list in one runtime owner and forwarding it through manifest/app constructors adds more coupling than reading this immutable knowledge owner directly. Compatible consumers and omissions remain explicit. |
| [roles/jungblee-workstation/home/theme/default.nix](../home/desktop/theme/default.nix) | 수정 | Retained terminal receipt/GTK synchronization artifacts and normalized overlap predicates because they hide atomic publish ordering, asynchronous mode freshness, and path aliases that would otherwise break single-writer guarantees. |
| [roles/jungblee-workstation/home/toolkits.nix](../home/desktop/toolkits.nix) | 수정 | Qt5/Qt6 font serialization functions each serve two real consumers and hide different numeric weight ABIs. The repeated qtct appearance policy remains centralized while GTK/Qt stable selectors and mutable palette leaves stay together. |
| [roles/jungblee-workstation/home/vesktop.nix](../home/apps/vesktop.nix) | 수정 | Discord privacy/plugin choices and the Noctalia community theme selector remain one completed app policy; no additional capability flags or generated service is introduced. |
| [roles/jungblee-workstation/home/zed.nix](../home/apps/zed/desktop.nix) | 수정 | The local GUI capability owns concrete font/theme/extensions and local clang tools. Remote server tools/settings remain separately scoped because they execute on Orion, while shared language policy is imported through its completed value contract. |
| [roles/jungblee-workstation/input-method.nix](../roles/jungblee-workstation/input-method.nix) | 수정 | Input method packages, keyboard trigger, dictionaries, and XDG autostart ownership remain one completed capability; no new launcher or duplicate compositor startup is introduced. |
| [roles/jungblee-workstation/onepassword.nix](../roles/jungblee-workstation/onepassword.nix) | 유지 | The single outer value is the actual account identity used by privileged and user-session projections; their invariant is maintained together, without forwarding unrelated packages or arbitrary options. |
| [roles/jungblee-workstation/system.nix](../roles/jungblee-workstation/system.nix) | 유지 | This boundary owns device access, compositor/portal integration, audio, and secret-service capabilities. Combining it into every app would duplicate OS authority or make app readers track system lifecycle. |
| [roles/jungblee-workstation/window-rules/convert.py](../roles/jungblee-workstation/window-rules/convert.py) | 선택 실험 유지 (COSMIC) | Lark actually calls the string/appid/titles/entry/start visitor methods; inheritance is the parser callback protocol and has no configuration/state-owner fields. Replacing it with manual tree traversal would add traversal/state handling rather than simplify the contract. Independent CLI and unittest callers need completed RON-to-KDL conversion. The function hides parser construction, schema rejection, condition pairing and serialization and returns final text. |
| [roles/jungblee-workstation/window-rules/default.nix](../roles/jungblee-workstation/window-rules/default.nix) | 유지 (COSMIC) | The conversion derivation owns parser dependencies, fixture tests, GPL source/license copies, deterministic conversion, and Niri validation as one build result. Integrating it into the new role uses one explicit niriWindowRules module argument, without importing the experiment here. |
| [roles/jungblee-workstation/window-rules/test.py](../roles/jungblee-workstation/window-rules/test.py) | 선택 실험 유지 (COSMIC) | This inheritance is actual unittest discovery/subTest/assertion protocol and gives separate failures for condition preservation and schema rejection. The test class owns no support/configuration state that could be collapsed into a simpler procedure. |
| [scripts/doctor.nu](../scripts/doctor.nu) | 수정 | 관측의 주 절차를 앞에 두고 region으로 작업 순서를 드러냈다. 전달만 하던 helper를 제거하고 동일 frontier 검증은 완성된 predicate로 모았다. parser·안전한 읽기는 중간 상태와 해석 규칙을 숨긴다. 낡은 web-only T3 판정을 현재 native 선언에 맞췄다. |
| [users/jungblee/default.nix](../users/jungblee/default.nix) | 유지 | Account identity and universal user tools are distinct from workstation role/service privileges. The foreign provider inputs preserve their tested package graph; no all-inputs specialArgs registry is introduced. |
| [users/jungblee/home/default.nix](../home/common.nix) | 유지 | Imported modules hide actual shell, agent, editor, prompt, or signing contracts. The baseline account result can be used without installing a graphical persona. |
| [users/jungblee/home/forwarded-agent.nix](../home/forwarded-agent.nix) | 유지 | The rc symlink and Bash mkOrder 400 assignment must run before the Nushell trampoline; this is a real session timing and credential-socket ownership contract. |
| `users/jungblee/home/fzf.nix` (2026-12-01 제거) | 수정 | The local fixed-output completion and symlinkJoin are the completed compatibility result; all three version branches were compared with the previous module using pure mocks. |
| [users/jungblee/home/helix.nix](../home/apps/helix/base.nix) | 유지 | The chooser path is a PID-scoped snapshot used across two processes; command selection and cleanup ordering carry actual lifecycle meaning. Moving it into a generic chooser abstraction would expose more contract than it hides. |
| [users/jungblee/home/language-policy.nix](../home/language-policy.nix) | 수정 | This pure shared policy result hides actual checking meaning from both local and remote editor adapters. Project pyproject.toml remains authoritative; exact returned value equality was checked. |
| `users/jungblee/home/language-tools.nix` (2026-12-06 `home/common.nix`로 인라인) | 유지 | The language backends execute on the buffer owner, including Orion remote editing. A single completed install result avoids duplicating provider/package identity while keeping GUI-only tools out of the server. |
| [users/jungblee/home/nushell.nix](../home/apps/nushell.nix) | 유지 | Bash enters Nushell only interactively, direnv runs in exactly one shell, and completions are callable protocols returning completed records. The four tiny nearby ls variants are clear literal policy, not sufficient reason for a general abstraction. |
| [users/jungblee/home/prompt-policy.nix](../home/prompt-policy.nix) | 유지 | This narrow completed value allows consumers to add a palette while forgetting the fixed prompt grammar; it does not own mutable theme files or runtime side effects. |
| [users/jungblee/home/tmux.nix](../home/apps/tmux.nix) | 유지 | The upstream extraConfig string is the required protocol. No helper/constructor or split exposes intermediate state. |
| [users/jungblee/home/vcs.nix](../home/apps/vcs.nix) | 유지 | Signing authority and UI behavior must stay consistent; breaking these small settings into provider factories or host toggles would add navigation without hiding meaningful implementation. |
| [users/jungblee/home/zed-remote.nix](../home/apps/zed/base.nix) | 유지 | The remote endpoint is a distinct runtime with PATH-owned tools and no local Zed package; null package and shared checking-policy projection are intentional execution boundaries, not duplicate local settings. |
