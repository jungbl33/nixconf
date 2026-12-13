# ADR 0017: Noctalia liveness와 theme 보조 작업을 분리한다

- 상태: Accepted
- 날짜: 2026-09-01
- 대체 결정: [ADR 0006](0006-reconcile-noctalia-policy-at-launch.md)
- 관련 결정:
  [ADR 0005](0005-use-reviewed-noctalia-community-theme-inventory.md),
  [ADR 0016](0016-separate-toolkit-structure-from-noctalia-palette.md)

## 2026-12-13 현행 반영

- 본문에 언급된 Torvalds `desktop-matrix`([ADR 0018](0018-isolate-torvalds-desktop-matrix-in-a-boot-specialisation.md)),
  일회성 legacy Vesktop cleanup, 그리고 별도 JSON receipt·bootstrap status·MD5 cache inspector·Doctor 포맷 파서 검증 루프는 퇴역·제거했다.
- `apply-noctalia-community-themes` 경량 워커(Bat/Fastfetch 루트 준비 + 콜드캐시 `template.toml` 관찰 시 `templates-apply`)는 `home/desktop/theme/theme-runtime.py`와 `home/desktop/theme/default.nix`가
  소유하며, GTK `apply.sh` 동기 호출은 `home/desktop/toolkits.nix`의 `nix_gtk_apply`(`hook_async = false`)로 직접 연결했다. 워커와 Noctalia
  프로세스의 liveness 분리 원칙은 그대로 유지한다.

## 맥락

ADR 0006의 startup launcher는 Noctalia를 실행하기 전에 mutable
`settings.toml`을 정리하고, Bat·Fastfetch root 초기화와 legacy leaf 정리까지
수행했다. 활성 launcher가 참조한 sanitizer의 store source가 존재하지 않자 wrapper가
Noctalia 실행 전에 종료했고, 같은 session에서 raw `noctalia`는 정상 실행됐다. Theme
정책 보조 작업 하나의 실패가 desktop shell 전체의 liveness를 막는 구조였다.

Noctalia v5의 configuration model은 declarative config 위에 GUI가 기록한
`$XDG_STATE_HOME/noctalia/settings.toml`을 마지막으로 병합한다. Upstream의 의도된 UI
override를 별도 sanitizer로 되돌리면 두 writer가 같은 설정의 권위를 다투게 된다.
현재 v5는 systemd user service도 지원하지만, 이 workstation은 supervisor와 자동
재시작보다 Niri session에 결합된 단순한 수명 주기를 선택한다.

## 결정

- 기본 generation의 Niri `spawn-at-startup`은 foreground `noctalia` executable을 직접
  실행한다. Wrapper, daemon mode, systemd user service, 별도 supervisor와 자동 재시작을
  두지 않는다. Torvalds의 선택적 desktop matrix는 이 수명 주기 결정을 유지하면서
  compositor별 shell 선택만
  [ADR 0018](0018-isolate-torvalds-desktop-matrix-in-a-boot-specialisation.md)에 따라
  dispatch한다.
- `programs.noctalia.settings`는 검토된 declarative default다. Noctalia UI가 기록한
  `settings.toml` overlay는 정상적인 effective user choice로 허용한다. 이는
  `theme.templates`와 lockscreen 값을 포함하며, 해당 override를 launch-time에
  삭제하거나 Doctor failure로 취급하지 않는다.
- `apply-noctalia-community-themes`는 Niri가 Noctalia와 병렬로 시작하는 독립된
  best-effort worker다. Bat·Fastfetch root 준비, 정확한 legacy Vesktop cleanup, bounded
  cache 관찰과 forced `templates-apply` 요청을 담당한다. Noctalia를 실행·감시·재시작하지
  않으며 worker의 실패나 90초 관찰 종료는 shell 시작과 생존을 막지 않는다.
- ADR 0005의 inventory는 Nix가 제공하고 worker가 관찰하는 검토된 default 범위다.
  사용자가 Templates UI에서 effective selection을 바꾸면 local runtime 선택이 Nix
  default보다 우선한다. 이를 다시 default로 돌리는 일은 UI override를 명시적으로
  reset하는 사용자 작업이다.

## 감수한 비용과 복구

- Noctalia가 crash하면 자동 복구되지 않는다. terminal에서 `noctalia`를 다시 실행하거나
  새 Niri session을 시작한다. 반복 장애가 실제로 관찰되기 전에는 restart policy를
  추가하지 않는다.
- Nix default 변경은 기존 UI override에 가려질 수 있다. 이는 drift failure가 아니라
  명시적으로 허용한 local state이며, default를 다시 채택할 때 해당 UI 설정을 reset한다.
- Theme worker의 cache, hook 또는 IPC 실패는 일부 consumer가 이전·기본·부분 theme을
  쓰게 할 수 있지만 shell liveness와 같은 성공으로 묶지 않는다. ADR 0005의 receipt와
  Doctor 관찰 경계가 이 열화를 계속 다룬다.
- 잠금 중 crash나 수동 종료의 안전한 복구를 supervisor가 보장한다고 주장하지 않는다.
  Niri의 session-lock failsafe와 별도 operator recovery가 보안 경계다.

## 재검토 trigger

- 반복 crash로 명시적인 자동 복구 목표와 허용 가능한 restart policy가 생긴다.
- Upstream이 UI 선택을 보존하면서 일부 key만 managed/read-only로 선언하는 interface를
  제공한다.
- Noctalia가 clean profile의 community template를 별도 forced apply 없이 확실히
  render하면 bounded theme worker를 축소하거나 제거한다.

이 ADR은 repository의 선언과 검증 경계만 정한다. NixOS switch, Home Manager
activation, logout 또는 runtime 복구를 수행했다는 증거가 아니다.
