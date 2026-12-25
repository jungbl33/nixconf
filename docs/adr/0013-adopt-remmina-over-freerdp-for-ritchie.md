# ADR 0013: Ritchie RDP에 Remmina와 FreeRDP 3을 채택한다

- 상태: Superseded by [ADR 0022](0022-return-to-sdl3-freerdp-with-ffmpeg-and-udp-for-ritchie.md)
- 날짜: 2026-08-27
- 선행 결정: [ADR 0012](0012-adopt-private-tailnet-rdp-for-ritchie.md)
- 대체 범위: ADR 0012의 SDL3 direct frontend와 immutable connection policy

## 맥락

ADR 0012는 한 Windows host를 여는 가장 작은 native Wayland 경로로
`sdl-freerdp`를 선택했다. 이후 사용자가 이미 Remmina에서 성공적으로 연결한 경험과,
현대적인 사용자 경험·풍부한 graphical control이 우선이라는 요구를 명시했다. 이 기준은
고정 command line의 작음보다 profile editor, session toolbar, dynamic resolution,
fullscreen, monitor, audio, clipboard, reconnect와 credential storage의 통합을 더 중요하게
만든다.

현재 lock에서 비교한 주요 후보는 다음과 같다.

- Remmina 1.4.43은 GTK3 native Wayland frontend이고, RDP plugin이 libfreerdp 3.30.0을
  직접 사용한다. H.264, NLA, dynamic resolution, multi-monitor, RDP-UDP, audio와 device
  redirection을 graphical profile과 session toolbar에서 관리하며 libsecret plugin을
  제공한다.
- KRDC 26.04.3은 Qt6/KF6로 toolkit은 더 새롭지만 RDP multi-monitor가 아직 완성되지
  않았고 clipboard와 profile 기능이 Remmina보다 제한적이다. 기존 Niri workstation의
  GNOME Keyring 대신 별도 KDE credential integration도 추가한다.
- GNOME Connections 50.0은 간결하지만 advanced RDP option, audio, device와 monitor
  control이 이 요구에 부족하다.
- `sdl-freerdp`는 같은 최신 backend를 가장 직접 사용하지만 graphical connection
  manager와 keyring-backed profile UX가 없다. `wlfreerdp`만 deprecated이며 FreeRDP
  library와 SDL/X11 clients는 유지되고 있다.

따라서 toolkit 세대만이 아니라 실제 product UX, RDP coverage, 현재 환경과의 통합,
backend 유지 상태를 함께 보면 Remmina frontend와 FreeRDP 3 backend의 조합이 가장
적절하다.

## 결정

Jungblee workstation role은 Neumann, Torvalds, Turing에 다음을 함께 제공한다.

- full Remmina application
- Noctalia에서 검색 가능한 **Ritchie Remote Desktop** entrypoint
- Tailscale MagicDNS `ritchie`, Windows identity `RITCHIE\User`, NLA와 certificate
  verification을 지정한 secret-free profile template
- GNOME Keyring/libsecret credential backend

Profile에는 Remmina가 보존하는 `nixconf_id=ritchie-rdp-v1` marker를 둔다. Remmina는
graphical save 때 profile filename을 name, group과 server에 맞춰 바꿀 수 있으므로
`ritchie-rdp`는 고정 filename 대신 `~/.local/share/remmina/`에서 이 marker가 있는
유일한 profile을 찾아 `--connect`로 연다. Marker가 없으면 연결하지 않고, 둘 이상이면
임의 선택하지 않고 오류를 낸다.

Home Manager는 marker가 있는 profile이 없을 때만 private seed path에 mode `0600`으로
template을 만들고, parent directory는 mode `0700`으로 만든다. Seed path에 marker 없는
파일이나 symbolic link가 이미 있으면 덮어쓰지 않고 activation을 중단한다. 이미
marker가 있는 profile은 현재 filename이나 내용에 관계없이 덮어쓰거나 삭제하지 않는다.

이 profile은 activation 이후 Remmina가 소유하는 의도적인 mutable seam이다. 사용자가
GUI에서 window, fullscreen, quality, monitor, clipboard와 device settings를 바꾸면 다음
activation도 그 선택을 보존한다. Nix는 안전한 첫 상태와 stable entrypoint를 소유하고,
매번 사용자 선택을 강제하지 않는다.

초기 profile은 다음을 선택한다.

- single window와 dynamic resolution
- automatic 32-bpp/GFX codec 및 network detection
- NLA와 certificate verification; certificate ignore 금지
- automatic reconnect, local audio, clipboard와 RDP-UDP multitransport
- multi-monitor, drive, microphone, USB, printer, serial, parallel, smart-card, gateway와
  SSH tunnel 비활성

Native Wayland multi-monitor는 upstream 제약이 있으므로 default는 single window다.
Remmina GUI는 기능을 감추지 않으며, 사용자가 현재 Niri layout에서 검증한 뒤
multi-monitor나 필요한 redirection을 명시적으로 켤 수 있다. RDP-UDP는 Tailscale의
WAN latency에서 interaction을 개선하기 위해 허용하지만, 개별 device redirection은
각각 계속 꺼 둔다.

## Credential과 network 경계

Template의 password field는 비어 있다. 첫 연결에서 실제 Windows account password를
입력하며 Windows Hello PIN은 사용하지 않는다. 저장을 선택하면 기존 workstation의
GNOME Keyring/libsecret service가 secret을 보관하고 profile의 password field에는 실제
secret 대신 `password=.` keyring marker만 남긴다. Nix store, repository, desktop entry와
process arguments에는 credential을 넣지 않는다.

RDP는 계속 tailnet 전용이다. Owner identity에서 Ritchie TCP와 UDP 3389만 허용하고,
Windows Firewall도 의도한 tailnet peers로 범위를 줄인다. Router port-forward와
Tailscale Funnel은 만들지 않는다.

## 감수한 비용과 복구

- Remmina UI는 GTK3 기반이며 Qt6 기반 KRDC보다 toolkit 자체는 오래됐다. 대신 현재
  요구의 session UX와 RDP option coverage가 더 성숙하다.
- Mutable profile은 activation 뒤 Nix가 모든 option을 강제하지 않는다는 뜻이다. 문제가
  생기면 profile을 Remmina GUI에서 검토한다. 명시적으로 marker profile을 치운 뒤 다음
  activation을 실행하면 template을 다시 seed하지만 자동 삭제나 overwrite는 하지 않는다.
- Keyring이 잠겼거나 Secret Service가 고장 나면 저장 credential을 사용할 수 없다.
  이 경우 profile에 암호를 넣지 말고 keyring session을 먼저 복구한다.
- Pinned FreeRDP는 H.264를 지원하지만 hardware decode는 활성화되지 않았다. 일반 desktop
  조종에는 충분하나 고프레임 영상이나 game streaming 용도는 아니다.
- `sdl-freerdp`는 primary launcher에서 제거한다. Remmina/GTK regression을 진단할 때만
  같은 pinned FreeRDP package를 임시 recovery client로 실행한다.

## 검증

Static contract는 Neumann, Torvalds, Turing이 동일한 Remmina package, launcher, desktop entry,
profile template과 seed policy를 받는지 검사한다. Remmina RDP plugin이 libfreerdp 3에,
secret plugin이 libsecret에 link되는지와 H.264/FreeRDP 3 runtime capability도 확인한다.
또한 template에서 credential, fixed tailnet IP, certificate bypass와 초기 device
redirection을 거부하고 GNOME Keyring, greetd PAM unlock과 Secret portal projection을
요구한다.

Activation 이후에는 Torvalds의 Niri session에서 첫 fingerprint, credential prompt와
keyring 저장, dynamic resize, reconnect, audio, clipboard와 UDP transport를 실제
Ritchie에 대해 확인한다. Multi-monitor는 별도 opt-in runtime test다.

## 재검토 trigger

- Remmina가 유지 중단되거나 FreeRDP 3 integration을 잃는다.
- Niri에서 재현되는 input, rendering, dynamic resolution 또는 toolbar regression이
  생긴다.
- KRDC의 multi-monitor, clipboard와 credential integration이 Remmina와 동등해지고
  workstation stack을 단순화한다.
- Hardware-accelerated high-frame-rate remote display가 요구되어 RDP 자체가 부적합해진다.
  (2026-11 보완: 고프레임 게임·영상 스트리밍 용도로 워크스테이션에 `moonlight-qt` +
  Ritchie Sunshine 경로를 별도로 추가했고, 일반 데스크톱 RDP 경로는 계속 Remmina가 담당한다.)
- Tailscale identity-aware RDP proxy나 Windows RDP authentication model이 바뀐다.
