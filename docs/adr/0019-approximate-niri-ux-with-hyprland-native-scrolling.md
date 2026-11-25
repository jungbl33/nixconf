# ADR 0019: Hyprland native scrolling으로 독립적인 matrix workflow를 구성한다

- 상태: Retired (2026-11-25)
- 날짜: 2026-09-03
- 보완 결정:
  [ADR 0018](0018-isolate-torvalds-desktop-matrix-in-a-boot-specialisation.md)
- 관련 결정:
  [ADR 0017](0017-separate-noctalia-liveness-from-theme-maintenance.md)

## 2026-11-25 퇴역

[ADR 0018](0018-isolate-torvalds-desktop-matrix-in-a-boot-specialisation.md)의
`desktop-matrix` 실험 퇴역과 함께 Hyprland 실험 모듈을 저장소에서 제거했다.
아래 내용은 퇴역 전 설계 기록으로 보존한다.

## 맥락

ADR 0018은 Torvalds의 네 compositor/shell 조합을 별도 boot specialisation에
격리했지만, 최초 Hyprland session은 `dwindle` binary tree를 사용했다. 그러면
Noctalia와 DMS를 비교하는 실험에 compositor 조작 차이까지 불필요하게 섞인다.

Hyprland 0.56.2는 plugin 없이 native `scrolling` layout과 column introspection,
layout message, monitor/window dispatcher, gesture를 제공한다. 이를 사용하면 Niri에서
익숙한 핵심 동작을 유지할 수 있다. 그러나 목표는 Niri의 모든 키를 모사하는 것이
아니다. 앱을 열고, 창을 column/stack으로 구성하고, workspace와 monitor를 오가고,
floating·overview·lock·screenshot까지 사용할 수 있는 작고 정직한 Hyprland
workflow가 우선이다.

특히 Hyprland에는 scrolling column 전체를 workspace나 monitor로 원자적으로 옮기는
dispatcher가 없다. Active window 이동을 같은 키에 배치하면 익숙해 보이지만 stacked
column을 조용히 분리한다. 별도 Lua transaction으로 창들을 재조립하는 방식도
원자성, row 순서, destination column 보존을 보장하지 못한다.

이 결정은 ADR 0018의 specialisation, session, shell lifecycle, theme와 biometric
경계를 바꾸지 않는다. 고정된 matrix 안의 실제 사용 workflow만 보완한다.

## 결정

### 앱과 shell 진입점

- 네 session 모두 `Super+Enter`, `Super+E`, `Super+B`로 Ghostty, Yazi, Zen Browser를
  연다. Shell launcher, control center, settings, lock은 각각 `Super+Space`,
  `Super+S`, `Super+,`, `Super+Escape`를 사용한다.
- 내부 공통 action은 실제로 공통되지 않은 `lock-and-suspend`라는 이름 대신
  `session-power`라고 부른다. 같은 `Super+Shift+Escape`에서 Noctalia는 ordered
  lock-and-suspend를 수행하고, DMS는 자체 power menu를 연다. 비동기 lock IPC 뒤에
  임의로 suspend를 이어 붙이지 않는다.
- Niri의 `Super+Tab`은 native Overview다. Hyprland의 같은 키는 선택된 shell의
  frontend를 사용한다. Noctalia에서는 window switcher, DMS에서는 Hypr overview다.
- Hyprland screenshot은 DMS shell의 실행 여부와 무관한 DMS 1.5.3 CLI를 사용한다.
  Region, focused output, active window를 `Print`, `Ctrl+Print`, `Alt+Print`에 둔다.

### Scrolling 공간 모델

- 기본 layout은 native `scrolling`이다. Tape는 오른쪽으로 자라고 기본 column 폭은
  75%다. 단일 column 자동 full width는 끈다. `Super+R`은 50%와 75%를 순환하고
  `Super+C`는 현재 column을 중앙에 둔다.
- `Super+H/L`은 column focus, `Super+Shift+H/L`은 `consume_or_expel`,
  `Super+Ctrl+H/L`은 whole-column `swapcol`이다. Focus와 swap은 tape 끝에서 wrap하지
  않는다.
- `Super+K/J`은 stack 안에서 window를 focus하고 top/bottom edge에서는 인접 numeric
  workspace로 이동한다. `Super+Shift+K/J`은 stack 안에서 active window를
  재배치하고 edge에서는 그 window를 인접 workspace로 보내며 따라간다. Lua는
  0-based `index_in_column`과 column의 `windows` sequence만 읽는다.
- `Super+Ctrl+K/J`은 Hyprland에서 비워 둔다. Niri의 whole-column workspace 이동과
  의미가 다른 active-window fallback을 제공하지 않는다. `Super+Shift+1..0`은
  목적지가 명시적인 Hyprland native active-window 전송이며 focus는 현재 workspace에
  남긴다.
- `Super+G`는 반대 floating/tiled layer를 focus하고 `Super+Shift+G`는 active
  window의 floating 상태를 전환한다. `Super+F`는 active-window maximize,
  `Super+Shift+F`는 fullscreen이다. 이를 Niri의 column maximize와 동일하다고 부르지
  않는다.

### 입력, monitor와 gesture

- `follow_mouse = 0`으로 두어 pointer가 column 위를 지나가기만 해도 keyboard focus와
  tape 위치가 바뀌지 않게 한다. Click focus는 유지한다.
- 내장 `eDP-1` 규칙 뒤에 empty-output fallback을 둔다. 이름을 모르는 외부 monitor는
  preferred mode, automatic position과 scale로 활성화한다.
- Hyprland의 `Super+M`은 다음 monitor를 focus하고 `Super+Shift+M`은 active
  window를 다음 monitor로 보내고 따라간다. 지원하지 않는 whole-column 의미를
  가장하지 않는다. Niri의 초기 동명 binding은 2026-11-04 공통 단축키 개편으로
  제거했다. 현재 Niri는 `Super+방향키`로 monitor focus,
  `Super+Ctrl+방향키`로 whole-column 전송을 하며 `Super+M`은 일반 최대화다.
- 세 손가락 가로 swipe는 Hyprland tape `scroll_move`, 세로 swipe는 relative
  workspace 이동이다. Native one-to-one overview가 아닌 four-finger approximation은
  추가하지 않는다.

### 검증 경계

- Static contract는 exact 4-session inventory, compositor-owned single-shell startup,
  theme/portal/PAM 경계와 함께 scrolling option의 필요한 subset, 사용자-visible
  binding, monitor fallback, 금지된 fake column binding을 검사한다.
- Lua helper 전문이나 공백은 계약으로 고정하지 않는다. 생성된 Lua는 `luac -p`로
  parsing하고, runtime artifact 검사는 desktop/launcher/helper 경계에 집중한다.

## 결과와 감수한 비용

- Hyprland 실험 session은 앱 실행부터 stack 생성·분리, column 이동·폭 조절,
  workspace/monitor 이동, floating, overview, screenshot과 session 종료 동작까지
  독립적으로 사용할 수 있다. 추가 plugin, daemon, 재시작 protocol은 없다.
- Numeric workspace 1에서 `r-1`은 clamp된다. Niri의
  `empty-workspace-above-first`와 dynamic workspace identity는 재현하지 않는다.
- Niri는 `Ctrl+J/K`, `Ctrl+1..9,0`, `Ctrl+방향키`로 whole column을 옮길 수 있지만,
  Hyprland는 각각 unbound 또는 active-window 이동이다. 이 차이는 누락이 아니라
  compositor가 보장하는 최소 단위의 차이다.
- Empty-output monitor fallback은 처음 보는 dock에서도 안전한 출발점이지만 정확한
  물리적 좌우 배치, refresh rate, per-monitor scale은 runtime 관찰 뒤 connector별
  규칙이 필요할 수 있다.
- DMS screenshot CLI는 shell process에 의존하지 않지만 Wayland screencopy와 window
  mode의 Hyprland IPC가 실제 session에서 동작하는지는 별도 runtime 사실이다.
- Static evaluation은 gesture 방향감, focus/warp, fullscreen, multi-window edge,
  monitor hotplug, lock/suspend, screen sharing과 장시간 안정성을 증명하지 않는다.
  네 조합에서 README의 workflow smoke test를 통과하기 전까지 모두 `UNPROVEN`이다.

## 근거

- [Hyprland scrolling layout](https://wiki.hypr.land/configuring/layouts/scrolling-layout/)
- [Hyprland Lua dispatchers](https://wiki.hypr.land/configuring/core/dispatchers/)
- [Hyprland `follow_mouse`](https://wiki.hypr.land/configuring/core/config-options/#follow-mouse)
- [DMS 1.5.3 screenshot command](https://github.com/AvengeMedia/DankMaterialShell/blob/v1.5.3/core/cmd/dms/commands_screenshot.go)

## 재검토 trigger

- Hyprland가 row 순서와 destination column을 보존하며 whole scrolling column을
  workspace 또는 monitor로 원자적으로 옮기는 dispatcher를 제공한다.
- Numeric workspace의 상단 clamp 없이 Niri식 dynamic empty workspace를 안정적으로
  표현할 수 있다.
- Hyprland 또는 채택한 shell이 Niri Overview와 동등한 workspace/window overview와
  one-to-one gesture 계약을 제공한다.
- Runtime에서 center 방식, width preset, gesture 방향, monitor cycle 또는
  active-window 전송이 반복적으로 실제 workflow를 방해한다.

이 ADR은 repository 선언과 정적 검증 경계만 정하며 NixOS switch, Home Manager
activation 또는 Hyprland runtime 검증을 수행했다는 증거가 아니다.
