# ADR 0022: Ritchie RDP를 FFmpeg·UDP 기반 SDL3 FreeRDP로 되돌리고 Remmina를 제거한다

- 상태: Accepted
- 날짜: 2026-12-26
- 선행 결정: [ADR 0012](0012-adopt-private-tailnet-rdp-for-ritchie.md), [ADR 0013](0013-adopt-remmina-over-freerdp-for-ritchie.md)
- 대체 범위: ADR 0013의 Remmina frontend, mutable profile seeding과 기본 FreeRDP build 옵션

## 맥락

Ritchie는 가족 공용 공간에 둔 Windows 11 호스트이며, 원격 조종 중 물리 모니터를 OS(Winlogon) 수준에서 잠금 상태로 고정해야 하는 프라이버시 요구 때문에 Sunshine/Moonlight 콘솔 공유 대신 RDP가 주 경로다.

실기 점검에서 ADR 0013의 Remmina + nixpkgs 기본 `freerdp` 조합은 세 가지 구조적 병목과 결함을 드러냈다.

1. **OpenH264 우선 선택으로 인한 GPU H.264/AVC444 화면 깨짐**: Ritchie(AMD Radeon RX 570, `AMDh264Encoder`)에서 `AVC444ModePreferred=1`과 `AVCHardwareEncodePreferred=1`로 전체 화면 GPU 인코딩(`RdpCoreTS` Event ID 162 `Initial profile: 2048`, Event ID 170 `AVC hardware encoder enabled: 1`)을 켜면, nixpkgs 기본 `freerdp`가 `libfreerdp/codec/h264.c`에서 `OpenH264`를 FFmpeg `libavcodec`보다 먼저 선택해 YUV chroma stride가 어긋난 초록·보라 색 분리와 프레임 깨짐을 일으켰다. `openh264 = null`로 FFmpeg `libavcodec`을 선택하자 고정 해상도와 Niri 동적 해상도(`+dynamic-resolution`) 모두에서 깨짐이 사라졌다.
2. **Remmina의 GTK3/Cairo CPU 블리팅 지연**: 동일한 FFmpeg 기반 `freerdp`로 Remmina와 `sdl-freerdp`를 비교했을 때, Remmina(`FreeRDP_SoftwareGdi = TRUE`, GTK3/Cairo 렌더링)는 SDL3 네이티브 Wayland GPU 텍스처 렌더링을 쓰는 `sdl-freerdp`보다 체감 반응속도가 뚜렷하게 느렸다.
3. **UDP 멀티트랜스포트 미빌드**: nixpkgs `freerdp`는 `WITH_RDPEUDP=OFF` 기본값이라 Remmina의 `multitransport=1` 설정과 무관하게 22ms Tailscale 직결 링크에서 TCP 전용으로만 연결됐다. `WITH_RDPEUDP=ON`과 `/multitransport:udp`를 활성화하자 Ritchie `RdpCoreTS` Event ID 131에서 실제 UDP 세션 수락이 확인됐다.

또한 사용자가 Ritchie 계정 비밀번호를 키링 저장 대신 직접 입력하는 편을 선호하므로, Remmina의 mutable profile seeding과 marker discovery를 유지할 이유가 사라졌다.

## 결정

`home/desktop/remote-access.nix`에서 `pkgs.remmina`, mutable `.remmina` 시드 템플릿, `seedRitchieRemminaProfile` Home Manager activation 스크립트를 제거하고, `home.packages`에 로컬 오버라이드한 `freerdp`와 선언형 `ritchie-rdp` 런처를 제공한다.

- `freerdp`는 `remote-access.nix` 내부에서만 `(pkgs.freerdp.override { openh264 = null; }).overrideAttrs`로 `-DWITH_RDPEUDP:BOOL=TRUE`를 추가한다(전역 overlay는 두지 않는다).
- `ritchie-rdp`는 `SDL_VIDEO_DRIVER=wayland`로 `sdl-freerdp`를 실행하고 다음 인자를 고정한다:
  - `/v:ritchie`, `/u:User`, `/d:RITCHIE`
  - `/sec:nla`, `/cert:tofu`
  - `/gfx:avc444`, `/multitransport:udp`, `/network:auto`
  - `+dynamic-resolution`, `+auto-reconnect`, `/auto-reconnect-max-retries:10`
  - `/clipboard:direction-to:all,files-to:off`, `/sound:sys:pulse`
  - `/t:Ritchie`, `/wm-class:ritchie-rdp`
- 데스크톱 엔트리 `ritchie-rdp.desktop`은 `StartupWMClass=ritchie-rdp`, `icon = "computer"`를 사용한다.
- `host-setup-gui-apps`의 `ritchie` 초기화 마커는 Remmina 설정 파일 대신 FreeRDP 3의 TOFU 인증서 저장 디렉터리(`$XDG_CONFIG_HOME/freerdp/server`)와 Moonlight 설정 디렉터리를 확인한다.
- 워크스테이션 GNOME Keyring · `greetd` PAM unlock · Secret portal 검증은 `ritchie-rdp-contract`에서 분리하지 않고 `workstation-clients-contract`로 옮겨 계속 유지한다.

## Private network 및 Windows 호스트 경계

Tailscale 전용 경계(TCP/UDP 3389, 포트 포워딩 및 Funnel 금지), NLA, TOFU 인증서 검증, 비밀번호 비저장(SDL 대화창 직접 입력) 및 파일 클립보드·장치 리디렉션 차단은 ADR 0012와 동일하게 유지한다.

Ritchie(Windows 11)의 GPU 렌더링·60fps·H.264 하드웨어 인코딩 정책(`bEnumerateHWBeforeSW=1`, `AVCHardwareEncodePreferred=1`, `AVC444ModePreferred=1`, `DWMFRAMEINTERVAL=15`)은 Windows 측 mutable 운영 상태로 남는다.

## 감수한 비용과 복구

- `freerdp`를 로컬 오버라이드하므로 `nixpkgs` 갱신 시 `freerdp` 1개 패키지의 소스 빌드가 필요하다(Vega 아침 빌드가 Attic 캐시에 미리 올린다).
- `WITH_RDPEUDP`는 FreeRDP 3.34 기준 실험적 기능이다. 특정 네트워크에서 UDP 세션이 불안정하면 PATH에 함께 제공되는 `sdl-freerdp`에 `/multitransport:tcp-only`를 넘겨 우회·진단하거나, 게임 등 대역폭 절감이 필요할 때 `/gfx:avc420`을 수동 테스트할 수 있다.
- 매 연결 시 SDL 인증 대화창에 Windows 계정 비밀번호를 직접 입력한다.

## 검증

- `checks/access.nix`의 `ritchie-rdp-contract`는 Neumann·Torvalds·Turing이 동일한 `ritchie-rdp`, 오버라이드된 `freerdp`, 데스크톱 엔트리를 공유하고 `remmina` 및 구 activation이 제거됐는지, `cmakeFlags`와 `sdl-freerdp +buildconfig`가 `WITH_CLIENT_SDL3`, `WITH_OPENH264=OFF/FALSE`, `WITH_VIDEO_FFMPEG`, `WITH_GFX_H264`, `WITH_RDPEUDP=ON/TRUE`를 만족하는지, 런처가 필수 인자와 `SDL_VIDEO_DRIVER=wayland`를 넘기고 비밀·우회·장치 리디렉션·추가 인자를 거부하는지 검증한다.
- 실기 근거는 Torvalds Niri 세션에서 Ritchie(RX 570, Windows 11 24H2)를 상대로 `Initial profile: 2048`, `AMDh264Encoder` Event ID 170, `+dynamic-resolution` 정상 표시, Remmina 대비 응답속도 우위, Event ID 131 UDP 수락을 확인한 기록이다.

## 재검토 trigger

- nixpkgs `freerdp`가 기본으로 OpenH264 대신 FFmpeg `libavcodec`을 선택하고 `WITH_RDPEUDP`를 기본 활성화해 로컬 오버라이드가 불필요해진다.
- FreeRDP 업스트림 변경으로 `WITH_RDPEUDP` 빌드 또는 런타임이 깨지거나 SDL3 Wayland 입력·렌더링 회귀가 생긴다.
- 복수 Windows 호스트나 저장된 자격 증명 관리가 다시 필요해진다.
