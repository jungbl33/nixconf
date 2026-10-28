# ADR 0018: Torvalds desktop matrix를 boot specialisation으로 격리한다

- 상태: Accepted
- 날짜: 2026-09-02
- 관련 결정:
  [ADR 0001](0001-use-explicit-jungblee-workstation-role.md),
  [ADR 0016](0016-separate-toolkit-structure-from-noctalia-palette.md),
  [ADR 0017](0017-separate-noctalia-liveness-from-theme-maintenance.md)

## 2026-10-28 운영 선택

사용하지 않는 매트릭스는 기본 import에서 제외한다. NixOS는 부팅에 선택하지 않은
specialisation도 정상 시스템과 함께 빌드하므로, 이 제외로 불필요한 Hyprland와 DMS
빌드를 막는다. 선언은 `hosts/torvalds/desktop-matrix-specialisation.nix`에 보존하며
다시 import하면 이 ADR의 네 조합과 전체 matrix contract를 복구한다. 비활성 상태의
contract는 정상 Niri/Noctalia 구성만 검사하며 matrix package를 요구하지 않는다.

## 맥락

Jungblee workstation role의 공통 결과는 Niri + Noctalia이며 Neumann과 Turing도 이를
사용한다. Torvalds에서 Niri/Hyprland와 Noctalia/DMS의 네 조합을 비교하려 하지만,
검증되지 않은 compositor와 shell을 공통 role이나 정상 boot의 복구 경로로 승격할
근거는 없다. 네 개의 별도 Home generation이나 동시에 실행되는 두 shell은 설정·상태
권위와 복구 비용도 불필요하게 늘린다.

## 결정

- Torvalds의 정상 generation과 다른 workstation host는 기존 Niri + Noctalia 직접
  startup을 유지한다. Torvalds에만 parent config를 상속하는 `desktop-matrix` boot
  specialisation을 추가하고 그 child에서만 Home Manager의 default-off matrix option을
  켠다.
- Matrix는 `niri-noctalia`, `niri-dms`, `hyprland-noctalia`, `hyprland-dms` 네 Wayland
  session만 하나의 package로 게시한다. 각 launcher는 `NIXCONF_DESKTOP_SHELL`을 정확히
  설정하고 Niri의 `niri-session` 또는 Hyprland의 `start-hyprland`를 실행한다. Raw
  compositor, UWSM와 Gamescope session은 matrix inventory에 섞지 않는다.
- Compositor가 선택된 shell 하나를 직접 시작한다. Noctalia와 DMS의 shell systemd
  service와 자동 재시작은 사용하지 않는다. Selector wrapper는 shell을 즉시 `exec`하며
  theme maintenance를 shell liveness와 결합하지 않는다. Home Manager의 Hyprland
  systemd integration은 graphical-session target과 XDG autostart용이며 shell을 감시하지
  않는다. `niriusd`는 Niri에서만, Noctalia community worker는 Noctalia 선택에서만
  실행한다.
- Noctalia가 전역 application palette의 유일한 writer다. DMS의 dynamic theming을 NixOS
  option과 `DMS_DISABLE_MATUGEN=1` 양쪽에서 막는다. DMS는 shell frontend의 자체 mutable
  state만 소유하고 기존 Noctalia projection을 덮어쓰지 않는다.
- Hyprland는 native Lua config, 자체 ScreenCast/Screenshot portal, GTK FileChooser, GNOME
  Keyring secret portal과 XDG autostart target을 사용한다. 두 compositor 모두 Ghostty,
  Zen, Yazi, 1Password와 selector-aware shell action을 제공한다.
- Torvalds의 biometric 권위는 확대하지 않는다. Noctalia가 fprintd를 직접 소비하고
  Polkit만 PAM fingerprint를 쓰며 DMS/swaylock은 password-only다. DMS의 비동기 lock
  IPC와 suspend를 순차 shell command로 연결하지 않고 power menu를 사용한다.
- Matrix Greeter에는 default session을 강제하지 않는다. 유효한 마지막 matrix 선택을
  보존하되 session 목록 순서를 가정하지 않는다. 저장된 선택이 없거나 정상 generation의
  `niri` 선택만 남았다면 사용자가 `Niri + Noctalia`를 명시적으로 고른다.

## 결과와 감수한 비용

- 정상 boot는 작은 Niri + Noctalia 복구 경로로 남고 matrix 실패는 Torvalds의 별도 boot
  선택에 한정된다. Neumann과 Turing의 role 결과도 변하지 않는다.
- 한 Home 결과에 두 compositor config와 두 shell package가 함께 존재하지만 각
  login에서는 selector가 shell 하나만 실행한다. 네 조합의 mutable state는 별도 Home으로
  격리되지 않으므로 이전 shell 설정과 마지막 Noctalia palette가 다음 비교에 남을 수 있다.
- DMS session은 전역 application palette를 새로 만들지 않으며 Noctalia worker도 실행하지
  않는다. Clean 또는 오래된 projection에서는 application 색이 이전값이나 기본값일 수
  있다.
- Shell crash는 자동 복구되지 않는다. 같은 session에 다시 로그인하거나 정상 Torvalds
  generation으로 부팅한다. 반복 crash와 명시적인 recovery 목표가 생기기 전에는
  supervisor를 추가하지 않는다.
- DMS lockscreen에는 fingerprint가 없고 `Super+Shift+Escape` 동작도 Noctalia와 완전히
  같지 않다. 이는 비동기 lock-before-suspend race보다 명시적인 power-menu interaction을
  택한 결과다.
- Static evaluation과 contract는 네 session의 조립, 단일 startup, portal, theme과 biometric
  경계를 증명한다. 실제 boot, Greeter 선택, compositor compatibility, lock/suspend, screen
  sharing, hot reload와 장시간 안정성은 activation 뒤 runtime 검증 전까지 `UNPROVEN`이다.

## 복구

Matrix session을 정상적으로 끝낼 수 있으면 logout 뒤 Greeter에서 다른 조합을 선택한다.
Login이나 compositor가 실패하면 재부팅하여 `desktop-matrix`가 아닌 정상 Torvalds boot
entry를 선택한다. Matrix specialisation은 정상 generation의 Niri + Noctalia 구성을
수정하지 않는다.

## 재검토 trigger

- 한 조합이 반복 사용으로 안정적인 기본값이 되어 정상 generation으로 승격할 근거가
  생긴다.
- 공유 mutable state가 조합 비교를 실제로 방해해 session별 state 격리가 필요해진다.
- 반복 shell crash로 자동 복구 목표와 허용 가능한 restart policy가 생긴다.
- DMS가 Noctalia의 전역 theme 권위와 공존할 수 있는 명시적인 read-only frontend 계약을
  제공하거나 biometric lock-before-suspend를 안전하게 보장한다.
- Greeter가 마지막 선택과 deterministic named fallback을 동시에 제공하는 계약을 추가한다.

이 ADR은 repository 선언과 정적 검증 경계만 정하며 NixOS switch, Home Manager
activation, boot 또는 runtime 성공을 주장하지 않는다.
