# ADR 0012: Ritchie에 SDL3 기반 private tailnet RDP를 채택한다

- 상태: Superseded by [ADR 0013](0013-adopt-remmina-over-freerdp-for-ritchie.md)
- 날짜: 2026-08-27
- 선행 결정: [ADR 0001](0001-use-explicit-jungblee-workstation-role.md), [ADR 0011](0011-adopt-tailnet-ingress-for-orion-t3.md)

## 맥락

Windows 11 host `ritchie`가 기존 개인 tailnet에 등록됐고, Torvalds에서 이를 즉시
조종할 RDP client가 필요하다. Ritchie는 NixOS fleet member가 아니므로 Windows의
RDP server, 방화벽, 전원과 Tailscale daemon 상태를 이 repository가 선언할 수는 없다.
반면 Torvalds와 Turing은 같은 Jungblee workstation persona를 사용하므로 client와
고정 entrypoint는 Home Manager가 소유할 수 있다.

FreeRDP project 자체와 X11 client는 계속 유지되지만, 기존 `wlfreerdp` frontend는
deprecated다. 현재 pinned nixpkgs의 FreeRDP 3.30.0은 SDL3와 Wayland를 함께 활성화한
`sdl-freerdp`를 제공한다. Remmina는 여러 connection profile과 mutable credential
저장이 필요한 환경에는 유용하지만, 고정 host 하나를 선언적으로 여는 이 경우에는
추가 profile authority가 된다.

## 결정

`roles/jungblee-workstation/home/remote-access.nix`가 `ritchie-rdp` 실행 파일과
Noctalia에서 검색 가능한 desktop entry를 함께 제공한다. 따라서 Torvalds와 Turing은
동일한 client contract를 받는다.

Launcher는 SDL3 native Wayland client를 사용하고 다음 정책을 고정한다.

- destination은 mutable IP가 아니라 Tailscale MagicDNS name `ritchie`다.
- local Windows identity는 명시적으로 `RITCHIE\User`다.
- NLA를 강제하고 server certificate는 TOFU로 고정한다.
- dynamic resolution, bounded automatic reconnect, remote audio와 text clipboard를
  허용한다.
- file clipboard, drive, microphone과 printer redirection은 열지 않는다.
- password나 Windows Hello PIN을 Nix store, desktop entry 또는 process arguments에
  넣지 않는다. SDL credential dialog에서 실제 Windows password를 받는다.

`wlfreerdp`, XWayland `xfreerdp`, Remmina의 자동 fallback은 추가하지 않는다. Native
SDL3 client의 실제 Ritchie 호환 문제가 확인될 때 증거와 함께 fallback을 별도
결정한다. 자동 fallback은 장애를 숨기고 서로 다른 credential/certificate state를
만들 수 있다.

## Private network 경계

RDP는 Tailscale 안에서만 사용한다. Router port-forward와 Funnel은 만들지 않는다.
Tailnet policy의 목표는 owner identity에서 Ritchie TCP와 UDP 3389만 허용하는 별도
grant다. 기존 broad allow rule은 additive policy 때문에 함께 제거하거나 줄여야 한다.
Windows Firewall은 끄지 않고, 가능하면 허용된 개별 tailnet peer address로 RDP rule의
remote scope를 줄인다.

Ritchie의 Remote Desktop/NLA enablement, Tailscale unattended mode, Windows Firewall,
전원과 sleep policy는 외부 mutable 운영 상태다. Nix contract는 이를 적용했다고
주장하지 않는다.

## 감수한 비용과 복구

- Ritchie가 꺼지거나 잠들거나 Tailscale에서 이탈하면 launcher만으로 복구할 수 없다.
- 첫 연결의 certificate가 신뢰 기준이 된다. 이후 예상하지 못한 변경은 우회하지
  않고 Ritchie의 identity와 rebuild 여부를 확인해야 한다.
- Windows Hello PIN 대신 RDP가 검증할 수 있는 실제 account password가 필요하다.
- SDL3 client에서 Ritchie에 영향을 주는 regression이 확인되면 같은 FreeRDP package의
  `xfreerdp`를 명시적 XWayland recovery path로 재검토할 수 있다.

## 검증

Static contract는 Torvalds와 Turing이 동일한 package와 desktop entry를 투영하는지,
pinned FreeRDP가 SDL3/Wayland build인지, launcher가 MagicDNS, `User`, NLA, TOFU와 제한된
redirection policy를 유지하는지 검사한다. 또한 deprecated client, password argument,
certificate bypass, fixed tailnet IP와 추가 device redirection을 거부한다.

Activation 뒤 runtime evidence는 Torvalds Niri session에서 launcher를 열고 credential
dialog, certificate TOFU, dynamic resize, keyboard grab과 reconnect를 실제 Ritchie를
상대로 확인하는 것이다. Ritchie의 online 상태와 TCP/UDP policy는 별도로 관찰한다.

## 재검토 trigger

- SDL3 FreeRDP client가 deprecated되거나 pinned build가 Wayland support를 잃는다.
- Ritchie에서 재현되는 SDL3 rendering, input, clipboard 또는 reconnect regression이
  생긴다.
- 복수 Windows host, saved credential 또는 profile editing이 필요해져 Remmina 같은
  connection manager의 비용보다 이점이 커진다.
- Tailscale identity-aware RDP proxy나 Windows RDP authentication model이 바뀐다.
