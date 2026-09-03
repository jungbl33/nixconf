# ADR 0019: Hyprland native scrolling으로 Niri UX를 근사한다

- 상태: Accepted
- 날짜: 2026-09-03
- 보완 결정:
  [ADR 0018](0018-isolate-torvalds-desktop-matrix-in-a-boot-specialisation.md)
- 관련 결정:
  [ADR 0017](0017-separate-noctalia-liveness-from-theme-maintenance.md)

## 맥락

ADR 0018은 Torvalds의 네 compositor/shell 조합을 별도 boot specialisation에
격리했지만, 최초 Hyprland session은 `dwindle` binary tree와 일반 directional
dispatcher를 사용했다. 키 이름은 Niri와 비슷해도 column 폭 변경, consume/expel,
column 이동과 scrollable tape라는 공간 의미는 달랐다. 이 차이는 shell 비교에
compositor 조작 차이를 불필요하게 섞는다.

고정된 Hyprland 0.56.2는 plugin 없이 native `scrolling` layout, column introspection,
`focus`, `consume_or_expel`, `swapcol`, `colresize`, `center` layout message와
`scroll_move` gesture를 제공한다. 가능한 동작은 이 native interface로 Niri에
대응시키되, 제공되지 않는 whole-column workspace transaction이나 compositor-native
overview를 별도 script와 추측으로 가장하지 않아야 한다.

이 결정은 ADR 0018의 specialisation, session, shell lifecycle, theme와 biometric
경계를 바꾸거나 과거 기록을 수정하지 않는다. 그 안의 Hyprland 조작 계약만 보완한다.

## 결정

- Hyprland의 기본 layout을 `scrolling`으로 정한다. Tape는 오른쪽으로 자라고 기본
  column 폭은 75%다. 단일 column을 자동 full width로 만드는 동작은 끈다. Focus된
  column은 Niri의 overflow 중심 배치에 가장 가까운 center 방식으로 가져온다.
- Configured width는 50%와 75%를 오름차순으로 선언한다. `Super+R`은
  `colresize +conf`로 이 둘을 순환하고 `Super+C`는 `center`로 현재 column을
  중앙에 둔다.
- `Super+H/L`은 scrolling layout의 column focus, `Super+Shift+H/L`은
  `consume_or_expel prev/next`, `Super+Ctrl+H/L`은 `swapcol l/r`에 대응한다. Focus와
  column swap은 tape 끝에서 wrap하지 않는다.
- `Super+K/J`은 현재 column 안에서 위·아래 window를 focus한다. 끝에 도달하면
  `r-1` 또는 `r+1` workspace로 이동한다. `Super+Shift+K/J`도 column 안에서는
  window를 이동하고 끝에서는 active window를 인접 workspace로 보내며 함께
  따라간다. 이 판정은 Hyprland Lua가 제공하는 0-based `index_in_column`과 해당
  column의 `windows` sequence를 읽는다.
- `Super+G`는 현재 workspace의 반대 floating/tiling layer를 focus하고
  `Super+Shift+G`는 active window의 floating 상태를 전환한다.
- `Super+F`와 `Super+Shift+F`는 각각 layout-aware maximized/fullscreen window
  toggle을 유지한다. Native scrolling fullscreen handler를 사용하지만 Niri의
  column 단위 maximize와 같은 계약으로 부르지 않는다.
- 세 손가락 가로 swipe는 `scroll_move`, 세 손가락 세로 swipe는 workspace gesture로
  연결한다. Tape release는 native snap을 사용한다. `Super+Tab`은 계속 선택된
  Noctalia 또는 DMS의 overview action을 호출한다.
- Hyprland에 whole scrolling column을 workspace로 원자적으로 보내는 dispatcher가
  없으므로 `Super+Ctrl+K/J`와 `Super+Shift+1..0`은 active-window-only fallback으로
  남긴다. 여러 window를 Lua에서 순회 이동해 destination column을 재조립하지 않는다.
  그런 sequence는 원자적이지 않고 기존 destination column과 row 순서를 안전하게
  보존하지 못한다.

## 결과와 감수한 비용

- Hyprland도 창 수에 따라 기존 창을 계속 축소하는 tree 대신 화면 밖으로 확장되는
  native tape를 사용한다. Column focus, 폭 순환, 중앙 정렬, consume/expel과 좌우
  재배치의 주요 muscle memory가 Niri와 대응한다.
- Hyprland의 numeric workspace 1에서 `r-1`은 1로 clamp된다. 따라서 Niri의
  `empty-workspace-above-first`와 위쪽 새 workspace 생성은 재현하지 못한다. 아래쪽
  workspace 생성과 기존 인접 workspace 이동도 Niri의 dynamic workspace index와
  완전히 같은 정체성 계약은 아니다.
- Whole-column workspace 이동 fallback은 active window만 이동하므로 stacked column을
  분리할 수 있다. 숫자 workspace도 Niri의 best-effort dynamic index가 아니라
  Hyprland의 numeric workspace ID다.
- Hyprland maximize는 active window에 적용된다. 여러 window가 든 column 전체의 폭을
  toggle하는 Niri `maximize-column`과는 다르며 `Super+R`의 명시적 폭 순환이 실제
  column-width 조작 경로다.
- Hyprland에는 이 구성에서 Niri와 동등한 compositor-native overview가 없다.
  Noctalia의 window switcher와 DMS의 Hypr overview는 shell별 frontend이고,
  `Super+Tab`으로만 호출한다. Niri Overview의 workspace zoom, drag-and-drop과
  one-to-one 동작을 가장하지 않도록 four-finger overview gesture는 구성하지 않는다.
- Native three-finger gestures는 touchpad tape/workspace 조작을 제공하지만 Niri의
  `Super`+middle-button 자유 scroll과 동일한 Hyprland mouse dispatcher는 없다.
- Static contract는 layout 이름, option, dispatcher와 gesture wiring을 검사할 수 있다.
  실제 gesture 방향감, focus/warp, fullscreen, multi-window column과 workspace-edge
  동작은 activation 뒤 real session에서 확인하기 전까지 `UNPROVEN`이다.

## 재검토 trigger

- Hyprland가 whole scrolling column을 workspace로 원자적으로 이동하고 row 순서를
  보존하는 dispatcher를 제공한다.
- Numeric workspace의 상단 clamp 없이 Niri식 dynamic empty workspace를 안정적으로
  표현할 수 있다.
- Hyprland 또는 채택한 shell이 Niri Overview와 동등한 workspace/window overview 및
  one-to-one gesture 계약을 제공한다.
- Runtime 사용에서 center 방식, width preset, gesture 방향 또는 active-window fallback이
  반복적으로 Niri muscle memory를 방해한다.

이 ADR은 repository 선언과 정적 검증 경계만 정하며 NixOS switch, Home Manager
activation 또는 Hyprland runtime 검증을 수행했다는 증거가 아니다.
