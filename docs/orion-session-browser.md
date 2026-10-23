# Orion 후보 D: 표준 GUI 세션의 T3 native browser

상태: `orion/gui-session-native`, 공통 기준 `80887954`에서 만든 비교용 구현.
저장소·작은 실행 번들을 검증했으며 운영 적용은 아직 하지 않았다.

## 실행 흐름과 소유권

1. NixOS의 LightDM이 기존 `jungblee` 계정으로 Xfce 세션을 만든다. Orion에서
   관찰한 connected Bochs 가상 화면과 1280×800 모드를 사용한다.
2. NixOS 세션 wrapper가 DISPLAY/XAUTHORITY와 사용자 D-Bus를 systemd에 넘긴다.
   기존 `t3code.service`는 `graphical-session.target`에 연결된다.
3. T3 runner는 잠금 해제된 persistent default 키링을 기다린다. 암호와 키링
   항목을 읽지 않고 현재 D-Bus owner의 ReadAlias/Locked 메타데이터만 조회한다.
   readiness 조회로 Secret Service를 자동 실행하지 않는다.
4. 사용자가 SSH에서 키링을 잠금 해제하면 Electron이 기존 Orion DB/39773/
   Connect 설정으로 단일 backend를 시작한다. Codex 정책과 수집 owner는 유지한다.
5. 사람은 지금 사용 중인 T3의 browser 화면에서 로그인하고 제어권을 돌려준다.
   agent는 같은 `orion-auth` 프로필을 명시하여 사용한다.

GUI 자동 로그인은 구성에 명시되어 있다. 암호화된 키링을 자동으로 여는 설정은
없다. SSH나 T3 클라이언트의 연결 종료는 그래픽 세션의 종료 조건이 아니다.
그래픽 세션 자체가 종료되면 T3 unit도 함께 정지한다.

RDP, VNC, 별도 원격 desktop port, private D-Bus/keyring, Openbox/Python GUI
supervisor와 root-owned profile sentinel을 추가하지 않는다. Firefox의 별도
로그인 세션을 T3에 복사하는 경로도 만들지 않는다.

## 남아 있는 T3 0.1.1 보완

배포판 GUI는 pinned T3의 다음 두 결손을 고치지 않는다: local panel이 없는
server webview의 background rendering, 마지막 remote client report에 따른
custom profile 등록 소실. 기존 후보 A의 hash/count 검증 overlay를 재사용한다.

여기에 `orion-auth`가 native attach에 실패하면 context 생성 전에 오류를 내는
작은 backend 검사를 추가한다. 다른 프로필의 upstream 동작은 유지한다.
이 검사는 기존 sentinel·root tmpfiles·감시 loop를 대체한다. 새 프로필로
headless fallback을 재시도하는 것은 adapter에서 금지한다.

이는 여전히 stock T3와의 차이다. CLI/desktop 원본 출력과 provider wrapper는
유지하고 cached Electron으로 작은 overlay만 만든다. T3 버전·원본 hash·정확한
표현이 바뀌면 빌드가 멈춘다. upstream이 같은 계약을 제공하면 overlay를 제거한다.
이 후보의 예외는 비교용 제안이며, 기존 Accepted ADR을 묵시적으로 확대하지 않는다.

Electron에만 T3 closure의 libsecret 경로를 공급한다. upstream child-env 특성상
이 단일 경로는 child backend에도 상속된다. host의 libc/glib 경로는 공급하지 않는다.
NoNewPrivileges, RestrictSUIDSGID와 browser sandbox는 유지한다.

## 승인 후 키링 초기 설정과 재부팅 복구

운영 전환이 끝난 뒤 외부 SSH의 `bash --norc`에서 실행한다. 아직 실행하지 않았다.
키링에 쓸 비어 있지 않은 암호는 직접 입력한다. 암호는 Nix·파일·명령 인자에 넣지 않는다.

```bash
export DBUS_SESSION_BUS_ADDRESS="unix:path=$XDG_RUNTIME_DIR/bus"
IFS= read -r -s -p 'Login keyring password: ' orion_keyring_password
printf '\n'
if test -n "$orion_keyring_password"; then
  printf '%s' "$orion_keyring_password" | gnome-keyring-daemon --replace --unlock
fi
unset orion_keyring_password
```

이 명령은 기존 GNOME keyring daemon을 교체하며 login 키링을 열거나 처음 생성한다.
T3가 키링을 기다리는 초기/재부팅 상태에서 사용한다. 별도 기존 persistent default
키링이 있다면 이를 임의로 바꾸지 않고 운영자가 default/login 관계를 확인한다.
`--unlock`만 추가로 실행하면 이미 동작 중인 Secret Service와 별개 인스턴스가
파일을 만들 수 있어, metadata가 준비됐는지 함께 확인해야 한다.

unit의 active 상태만으로 T3 준비를 판정하지 않는다. 실제 39773 응답, 동일한
environment ID, native tab의 화면·제어·계정 읽기를 확인한다. 계정 암호와 2FA는
T3 browser 화면에서 직접 입력한다. Google 수락 여부는 실제 인증 전에는 미확정이다.

## 전환 범위

이 후보는 system/HM 활성화와 기존 T3 backend의 교체가 필요하다. 별도 승인을
받기 전에는 전체 GUI build·활성화·서비스 조작을 실행하지 않는다. 이전 후보 A의
`approved-native-*` helper/system은 D를 적용하는 산출물이 아니므로 재사용하지 않는다.

승인 후 D workspace에서 전체 system을 먼저 빌드하고, 외부 SSH 관리자 경로에서
launch ingress와 수집 trigger → worker/exporter → T3 순서로 quiesce한다. 실제
cgroup과 port가 비어 있는지 확인한 뒤 state와 exporter/collector cursor를 함께
백업한다. 기존 Orion state, Electron `~/.config/t3code-v2`, **일반 키링 경로
`~/.local/share/keyrings`**, 기존 private 키링 state가 있으면 그것도 보존한다.
백업·이전 system 경로 기록 후 D system을 활성화하고 trigger/worker를 복원한다.
같은 DB를 여는 두 backend를 병행하지 않는다.

처음 GUI를 추가하는 live switch에서는 기존 user D-Bus가 새 Xfconf 서비스를
아직 모를 수 있다. 공급된 `xfconfd.service`는 system package의 표준 user unit
경로에 이미 있다. 전환 helper는 user daemon reload 뒤 해당 unit을 시작하고,
기존 사용자 bus에서 Home Manager 적용을 확인한다.
처음 추가된 display manager도 명시적으로 시작한 뒤 그래픽 target을 확인한다.
이 순서는 일회 전환 절차이며 별도 상시 supervisor를 추가하지 않는다.

실패 시 저장해 둔 이전 system으로 돌아가되 사용자 데이터는 지우지 않는다.
DB를 과거로 복구해야 할 때는 cursor도 같은 백업 시점으로 함께 복구한다.
native Electron 로그인 상태가 web headless 프로필로 옮겨진다고 가정하지 않는다.

## 현재 증거와 미검증 항목

- NixOS/HM assertion, 포맷·문법 검사와 작은 overlay/runner 빌드 통과.
- 실제 corrected backend의 context 생성 부분으로 6개 분기를 실행했다.
  native 부재/연결 오류에서 authenticated headless context 생성은 0회다.
- 별도 HOME/D-Bus/key링 fixture에서 최초 생성과 daemon 재시작을 시험했다.
  잠긴 상태에서 gate 대기 → 표준 CLI의 stdin unlock → gate 통과를 확인했다.
- T3 Connect 내용·기존 user service 이름·정적 네트워크와 방화벽은 기준과 같다.

실제 LightDM/Xfce 로그인·sandbox·native stream/제어, Google 인증, Torvalds OFF,
production 종료/cgroup·재부팅 복구는 운영 적용 후 확인할 항목이다. 과거 A의
격리 native 시험을 D의 운영 성공으로 옮겨 쓰지 않는다.
