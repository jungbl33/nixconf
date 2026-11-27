# Orion T3 운영

Orion의 T3 desktop이 단일 backend와 native 브라우저를 소유한다. 서버 주소는
`127.0.0.1:39773`이다. Nix는 패키지와 서비스 수명을 관리한다. 계정, 프로젝트,
Connect 연결, 사이트 로그인은 앱에서 관리한다.

## 접속

워크스테이션의 T3 Code에서 Orion과 같은 Connect 계정으로 로그인하고
**Environments → Orion**을 선택한다. Orion 전용으로 쓰는 클라이언트는
**Local environment**를 끈다. 휴대폰에서도 같은 계정과 환경을 사용한다.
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

Orion의 다른 SSH 세션에서 `t3-orion-pair --base-url http://127.0.0.1:39773`를
실행한다. 반환된 임시 페어링 링크를 포워딩을 열어 둔 클라이언트에서 연다.

## 키링 해제와 상태 복구

미등록 구성은 재부팅할 때 기존 로그인 키링이 열릴 때까지 기다린다. Orion의 해당
사용자로 SSH에 접속한 뒤 Bash에서 암호를 한 번 입력한다.

```bash
export DBUS_SESSION_BUS_ADDRESS="unix:path:$XDG_RUNTIME_DIR/bus"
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

T3의 **Settings → Providers → Orion → Antigravity → Sign in**에서 이 인스턴스의
Google 인증을 마친다. T3가 반환 URL을 요청하면 앱이 열린 로그인 입력란을 사용한다.
Codex는 기존 Conversation과 제목 생성을 담당한다. Antigravity는 저장소에서 새
스레드를 열 때 선택할 수 있다.
