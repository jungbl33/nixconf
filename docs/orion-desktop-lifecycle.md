# Orion T3의 종료와 로그인 유지

상태: 2026-10-24 운영 적용 완료. 실제 T3가 코드 0으로 정상 종료했고,
재시작한 native Default에서 재인증 없이 같은 Google 계정 읽기를 확인했다.
현재 `KillMode=mixed`와 `TimeoutStopSec=45`는 `hosts/orion/t3/t3-desktop.nix`에
그대로 유지된다. 아래 2026-10-24 기록에 나오는 launch broker는 이후
[ADR 0021](adr/0021-use-connect-and-ssh-for-orion-t3.md)(Connect + SSH)로
퇴역했고, 당시 격리 재현 스크립트는 수정 안정화 뒤 정리했다.

현재 인증 구조를 유지한다. 표준 LightDM/Xfce 세션에서 T3 desktop 하나가 서버와
native 브라우저를 소유하고, 사람과 agent는 Orion의 영속 Default를 공유한다.
이번 수정은 systemd의 종료 순서 한 곳이며 새 supervisor나 브라우저 패치를
추가하지 않는다. 기본 작업공간은 `~/nixconf`다.

## 원인과 수정

운영 종료 기록과 격리 실행에서 같은 순서를 확인했다.

1. `KillMode=control-group`이 본체와 Chromium 보조 프로세스에 SIGTERM을 보낸다.
2. T3 본체는 비동기 종료 중이지만 Chromium의 zygote는 이미 종료된다.
3. GPU 프로세스 재실행이 `error_code=1002`로 실패하며 본체가 SIGTRAP로 중단된다.

운영 로그에는 `before-quit received`, zygote 통신 실패, `GPU process isn't usable`
순서가 남아 있다. 현재 본체의 SIGTERM handler와 코어 덤프의 신호 mask도
SIGTERM이 전달된 뒤였음을 뒷받침한다. GPU 드라이버 변경이나 sandbox 해제는 하지 않는다.

`KillMode=mixed`는 SIGTERM을 본체에 먼저 전달한다. T3가 브라우저와 backend를
정리할 기회를 갖고, 본체 종료 또는 45초 제한 뒤 unit에 남은 프로세스는 systemd가
정리한다. `Restart=always`, 단일 backend, libsecret, 프로필과 hardening은 유지한다.

Electron은 본체와 일부 자식을 별도 app scope로 옮길 수 있다. 따라서 unit의
설정만으로 모든 자식 정리를 증명하지 않는다. 운영 검증에서는 종료 전 본체의
app scope와 service cgroup을 함께 기록하고, 종료 후 두 그룹과 39773 포트가
비었는지 확인한다. 비정상 종료의 모든 orphan 정리를 보장했다는 주장은 하지 않는다.

## 확인한 증거

실제 cached T3 desktop 0.1.1 / Electron 44.7.2를 빈 상태·별도 프로필·인증된
private Xvfb와 private D-Bus에서 실행했다. 운영 로그인이나 브라우저 파일은 사용하지
않았다. fixture의 `basic` 저장소는 비밀 없는 시험에만 쓰며 운영은 계속 libsecret이다.

- 전체 트리에 SIGTERM: 운영과 같은 GPU fatal과 SIGTRAP 재현.
- 본체에만 SIGTERM: 코드 0, 약 0.5–1초, 남은 fixture 자식 0, backend 포트 닫힘.
- 생성 unit 검사: `KillMode=mixed`, `TimeoutStopSec=45`, 기존 hardening 유지.

당시 사용한 격리 회귀 실행기(`t3-desktop-shutdown-test.py`, 2026-11-25 정리)는
`tree`를 원래 실패의 대조군으로, `main`을 mixed의 정상 종료 단계로 검사했다.
두 모드에 같은 evaluated Electron, desktop 디렉터리, Xvfb, xauth, dbus-daemon을
`--electron`, `--desktop`, `--xvfb`, `--xauth`, `--dbus-daemon`으로 전달했다.
운영 서비스의 실제 systemd stop 결과와 로그인 유지는 별도 검증이다.

2026-10-25에 T3 0.1.2 / Electron 44.7.2로 같은 격리 검사를 다시 실행했다.
본체부터 종료하면 약 1초에 코드 0으로 끝나고 자식과 포트도 남지 않았다.
전체 트리 종료는 약 3.5초 뒤 같은 GPU fatal과 SIGTRAP를 재현했다.
따라서 입력 갱신 후에도 `KillMode=mixed`를 유지한다.

## 운영 적용과 검증

외부 Orion 터미널에서 준비된 적용 명령을 사용한다. 현재 T3 제공자 아래의
NoNewPrivileges를 우회하지 않는다. 재시작과 일관 백업을 위해 기존 launch broker,
수집 writer와 trigger를 잠시 중지하고 기존 활성 상태대로 재개한다.

적용 명령은 기존 unit을 처음 정지할 때도 SIGTRAP가 나지 않도록 일회성
`/run/user/1000/systemd/user/t3code.service.d/90-orion-shutdown-cutover.conf`에
`KillMode=mixed`를 지정하고 daemon-reload한다. 새 Nix 구성 적용 후 이 명령이 만든
파일만 제거한다. 이후 운영 설정의 권위는 다시 Nix가 생성한 unit 하나다.

T3 state, SecondBrain exporter/collector cursor, Electron profile, 사용자 keyring을
정지 상태에서 함께 보관하고 archive checksum과 읽기 가능 여부를 검사한다.
백업의 `system-path`는 복구할 기존 시스템을 가리킨다. 같은 복구 대상은
`nh os switch --no-nom --offline "$(cat "$backup_dir/system-path")"`로 선택한다.
이 명령은 시스템 선택을 복구하며 state archive를 자동으로 덮어쓰지는 않는다.

운영 확인 조건은 다음과 같다.

1. 이전 T3가 45초 안에 코드 0으로 정지했고 기존 service/app scope와 포트가 비었다.
2. 새 PID의 단일 backend가 같은 state, native Default와 libsecret을 사용한다.
3. 같은 Google 계정 페이지가 재인증 없이 열리고, 적용 전후 계정 fingerprint가 같다.
4. 일회성 unit override가 제거됐고 원래 활성 trigger와 broker가 재개됐다.

2026-10-24 12:08 KST 적용 결과:

- 기존 본체 PID 1549522가 2초 안에 코드 0으로 종료했다. systemd가 남은 zygote
  3개를 SIGKILL로 정리했으며 이번 종료에는 SIGTRAP와 GPU fatal이 없었다.
- 적용 명령의 이전 service/app scope 및 포트 비움 검사가 통과했고, 이후에도 이전
  app scope가 사라진 것을 확인했다.
- 현재 실행과 부팅 기본값은 모두
  `/nix/store/isai414313ajz5kr9k7bcb819z3g4r9r-nixos-system-orion-26.05.20261020.cd4ea8d`다.
  새 본체 PID는 1578373, 시작 시각은 12:08:38 KST다. `KillMode=mixed`, 45초 제한,
  NoNewPrivileges와 RestrictSUIDSGID가 유지됐고, backend listener는
  `127.0.0.1:39773` 하나였다. startup의 safeStorage backend는 `gnome_libsecret`이다.
- 재시작 뒤 새 agent 탭을 명시적 Default로 열어 실제 Google 계정 페이지를 읽었다.
  Electron 44.7.2 native runtime과 재시작 전후 계정 fingerprint 일치를 확인했다.
  이전 페이지의 캐시나 headless fallback을 인증 유지의 증거로 사용하지 않았다.
- 일회성 override는 제거됐다. Home Manager 결과는 success이고, launch broker와
  기존 timer/path가 재개됐다. 백업
  `~/.local/state/t3code-backups/20261024T120807+0900-stability.kPZSQ3`의 checksum도
  다시 통과했다. 백업 archive는 약 407 MiB다.

별도로 `t3-activity-export.service`는 `T3 event-store ancestry changed at the cursor`로
실패하고 주간 요약은 그 선행 검사에서 재시도 중이다. 적용 전 12:05와 12:08:04에도
같은 오류가 남아 있어 이번 종료 수정으로 새로 생긴 실패는 아니다. collector cursor를
초기화하거나 이 검사를 우회하지 않았다. timer/path의 재개를 수집·요약 성공으로
표현하지 않는다.

계정 이메일, 암호, 쿠키 값은 저장소와 운영 결과에 기록하지 않는다. 재부팅 후에는
이전과 같이 사람이 암호화 키링을 잠금 해제해야 한다. 현재 세션의 앱 재시작 검증을
재부팅 후 무인 잠금 해제의 증거로 사용하지 않는다.

근거: [systemd.kill의 mixed 동작](https://www.freedesktop.org/software/systemd/man/259/systemd.kill.html),
[유사한 Chromium 종료 경쟁 보고](https://github.com/NousResearch/hermes-agent/issues/111598).
이 보고만으로 원인을 단정하지 않고 Orion 로그와 실제 T3 격리 재현을 대조했다.
