# Orion T3의 종료와 로그인 유지

Orion에서는 표준 LightDM/Xfce 세션에서 T3 desktop 하나가 서버와 native 브라우저를 소유하고, 사람과 agent가 영속 Default 프로필을 공유한다. `hosts/orion/t3/t3-runtime.nix`는 `KillMode=mixed`와 `TimeoutStopSec=45`를 선언해 systemd 종료 시 T3가 정상 종료하고 native 로그인 상태를 유지하도록 한다.

## 원인과 유지보수 이유

기본 `KillMode=control-group`에서는 systemd가 본체와 Chromium 보조 프로세스에 동시에 SIGTERM을 보낸다.

1. T3 본체가 비동기 종료를 진행하는 동안 Chromium zygote가 먼저 종료된다.
2. GPU 프로세스 재실행이 `error_code=1002`로 실패하며 본체가 SIGTRAP로 중단된다.

`KillMode=mixed`는 SIGTERM을 본체에만 먼저 전달해 T3가 브라우저와 backend를 정리할 기회를 주고, 본체 종료 또는 45초 제한 뒤 unit에 남은 프로세스를 systemd가 정리한다. `Restart=always`, 단일 backend(`127.0.0.1:39773`), `gnome-libsecret`, 프로필과 기존 hardening(`NoNewPrivileges`, `RestrictSUIDSGID`)은 그대로 유지하며, GPU 드라이버 변경이나 sandbox 해제는 하지 않는다.

## 검증 및 운영 제약

- Electron은 본체와 일부 자식을 별도 app scope로 옮길 수 있으므로 unit 설정만으로 모든 자식 정리를 증명할 수는 없다. 재시작 검증 시 종료 전 본체의 app scope와 service cgroup을 함께 기록하고, 종료 후 두 그룹과 39773 포트가 비었는지 확인한다.
- 정상 재시작 확인 조건:
  1. 이전 T3가 45초 안에 코드 0으로 종료하고 기존 service/app scope와 포트가 비었다.
  2. 새 PID의 단일 backend가 같은 state, native Default 프로필, `gnome_libsecret` 저장소를 사용한다.
  3. 재시작 후 새 탭에서 기존 계정 페이지가 재인증 없이 열린다.
- 계정 이메일, 암호, 쿠키 값은 저장소와 운영 기록에 남기지 않는다. 재부팅 후 키링 잠금 해제는 별도 절차([t3-operations.md](t3-operations.md))를 따르며, 세션 내 앱 재시작 검증을 재부팅 후 복구의 증거로 사용하지 않는다.

근거: [systemd.kill의 mixed 동작](https://www.freedesktop.org/software/systemd/man/259/systemd.kill.html), [유사한 Chromium 종료 경쟁 보고](https://github.com/NousResearch/hermes-agent/issues/111598).
