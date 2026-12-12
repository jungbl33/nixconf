# Orion T3 운영

Orion의 T3 desktop이 단일 backend와 native 브라우저를 소유한다. 서버 주소는
`127.0.0.1:39773`이다. Nix는 패키지와 서비스 수명을 관리한다. 계정, 프로젝트,
Connect 연결, 사이트 로그인은 앱에서 관리한다.

## 접속

워크스테이션의 T3 Code에서 Orion과 같은 Connect 계정으로 로그인하고
**Environments → Orion**을 선택한다. 관리되는 NixOS 워크스테이션은
`t3-workstation-prepare-runtime`이 `localEnvironmentEnabled: false`를 자동
기록하며, 별도의 Orion 전용 데스크톱 클라이언트는 **Local environment**를
직접 끈다. 휴대폰에서도 같은 계정과 환경을 사용한다.
Orion의 **Sharing & access**에서 환경 링크와 활동 알림을 관리한다.

사이트 로그인에는 Orion의 native **Default** 서버 탭을 사용한다. **Take control**로
로그인과 2단계 인증을 마치고 **Release control** 후 에이전트가 같은 탭을 읽게 한다.
native 연결이 붙지 않으면 별도 headless 세션이 열릴 수 있다. 계정과 실제 탭
런타임을 확인한다.

## 진단과 SSH 복구

Orion에 외부 SSH로 접속해서 상태를 확인한다.

```sh
systemctl --user status t3code
journalctl --user -u t3code -b
t3 connect status --base-dir ~/.local/state/t3code/orion
nu scripts/doctor.nu --host orion
```

사용자 유닛이 `active`여도 키링을 기다리는 중이면 backend는 아직 준비되지
않았다. Connect 장애 시 클라이언트에서 다음 포워딩을 유지한다.

```sh
ssh -NT -o ExitOnForwardFailure=yes -L 127.0.0.1:39773:127.0.0.1:39773 orion
```

Orion의 다른 SSH 세션에서 `t3-orion-pair --base-url http://127.0.0.1:39773`(또는
`host-setup t3-pair`)를 실행한다. 반환된 임시 페어링 링크를 포워딩을 열어 둔
클라이언트에서 연다.

## 키링 해제와 상태 복구

미등록 구성은 재부팅할 때 기존 로그인 키링이 열릴 때까지 기다린다. Orion의 해당
사용자로 SSH에 접속한 뒤 Bash에서 암호를 한 번 입력한다.

```bash
export DBUS_SESSION_BUS_ADDRESS="unix:path=$XDG_RUNTIME_DIR/bus"
IFS= read -r -s -p 'Login keyring password: ' orion_keyring_password
printf '\n'
printf '%s\n' "$orion_keyring_password" | t3-orion-unlock-keyring
unset orion_keyring_password
```

이 명령은 GUI 세션의 기존 영속 로그인 키링을 연다. 자동 해제 등록은 기존 암호의
agenix 암호문과 호스트·독립 관리자 복구 수신자를 함께 지정한다. 암호문과
수신자 변경은 함께 검토한다. 복호화나 키링 해제에 실패하면 T3가 시작하지 않으므로
로그를 확인하고 기존 키링을 유지한 채 등록을 복구한다.

정상 종료 뒤 `~/.local/state/t3code/orion`, `~/.config/t3code-v2`,
`~/.local/share/keyrings`와 [활동 exporter의 상태][exporter]를 함께 백업한다.
DB migration 뒤 이전 세대로 돌아갈 때는 그 세대와 호환되는 백업을 함께 복원한다.
키링 암호를 회전할 때도 실제 키링과 등록된 암호문을 함께 갱신한다. 복구 작업은
T3와 독립된 외부 SSH를 확보한 뒤 수행한다.

[exporter]: ../hosts/orion/activity-capture/activity-capture-runtime.nix

## 활동 수집 오류 확인

`secondbrain-activity-capture.service`의 로그에서 `quarantine_count`가 0보다 크면
수동 확인이 필요하다. 브리지는 요청 자체가 거부된 경우 해당 교환을 격리하고
다음 교환을 처리한다. 성공 여부가 불확실하면 2분, 4분, 8분, 16분 간격으로
재시도하고 다섯 번째 실패 뒤에 격리한다. 수집 성공을 확인한 뒤 감사만 실패한
경우에는 다음 실행에서 감사를 다시 시도한다.

격리된 교환은 감사 대상에 남는다. `~/.local/state/t3code/orion/activity-capture/bridge-state.json`의
`quarantine`에는 대화 발췌문도 있으므로 파일을 로그나 이슈에 붙여 넣지 않는다.
격리 항목도 감사 한도 512개에 포함되므로 한도에 도달하기 전에 원인을 확인한다.

## Orion의 키링 등록과 Antigravity

Orion의 호스트 선언은 기존 영속 키링을 열기 위해 `login-keyring.age`를 선택한다.
복구 키는 운영 호스트와 독립적으로 보관한다. 호스트 키가 바뀌면
`hosts/orion/t3/agenix-rules.nix`의 수신자를 갱신하고, 해당 디렉터리에서
관리자 복구 키로 다시 암호화한다.

```sh
RULES=./agenix-rules.nix nix run ../../..#agenix -- --rekey -i /path/to/recovery.agekey
```

이 키는 기존 키링 암호문의 복구 권한을 가지며 저장소에 두지 않는다. 등록을 복구한
뒤의 재시작은 독립된 SSH 세션에서 수행한다.

T3의 **Settings → Providers → Antigravity → Sign in**에서 이 인스턴스의
Google 인증을 마친다(또는 `host-setup ai --status`로 독립 `agy` CLI와 T3 내부
Antigravity 토큰 상태를 함께 점검한다). Orion과 워크스테이션 3대 모두 Codex,
Antigravity CLI(`agy`), Claude Code를 T3 프로바이더로 활성화한다.

## 4대 호스트 T3 Link 상호연동

Orion(`127.0.0.1:39773`)과 워크스테이션(`neumann`, `torvalds`, `turing`:
`t3code.service`가 `127.0.0.1:3773`에서 상시 실행)은 모두 Tailscale 전용 HTTPS
프록시 `https://t3.<host>.tailscale.jungbl33.com`을 노출한다.

- 워크스테이션에서는 `t3code.service`의 `ExecStartPre`(`t3-workstation-prepare-runtime`)가
  `~/.t3/userdata/desktop-settings.json`에 `localEnvironmentEnabled: false`를 기록해
  GUI 앱(`t3code-desktop`)이 `~/.t3` 락이나 포트 `3773`을 두고 충돌하지 않게 유지한다.
- 데스크톱 앱과 모바일에서 각 호스트를 여는 경로는 [ADR 0021](adr/0021-use-connect-and-ssh-for-orion-t3.md)대로
  **T3 Connect**를 사용한다. 각 호스트에서 `host-setup t3-connect`를 실행하면
  `T3CODE_CLOUDFLARED_PATH`를 사용해 `t3 connect link` 등록 후 `t3code.service`를
  재시작하고 터널 도달 가능 상태(`host-setup t3-connect --status`)를 검증한다.
- 각 호스트에서 `host-setup t3-link --status`로 리스너와 3개 peer 링크 상태를
  점검하고, `host-setup t3-link`로 상호 페어링한다(워크스테이션에서 Orion 링크는
  SSH를 통해 자동 페어링 코드를 발급해 연결한다; HTTPS 인증서는 워크스테이션에서
  `host-setup age-key`로 `/etc/age/host.key`를 준비하고 Orion에서는 SSH 호스트
  키를 사용해 `tailscale-cloudflare-dns.age`를 등록한 뒤 발급된다).
