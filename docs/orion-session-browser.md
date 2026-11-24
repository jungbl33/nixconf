# Orion 후보 D: 표준 GUI 세션의 T3 native browser

상태: `orion/gui-session-native`, 공통 기준 `80887954`에서 만든 비교용 구현.
2026-10-23 전체 시스템 빌드는 통과했으나 첫 운영 전환은 Xfconf 적용과 GUI
초기 시작에서 실패했다. 이전 system과 web T3를 복구했으며 DB/cursor를 되감지
않았다. 첫 백업은 원본 tar의 SHA256과 일치하는 gzip으로 보존했다.

후속 외부 SSH 전환과 사용자 키링 입력 뒤 D가 실제 current system으로 적용됐다.
LightDM/Xfce·Home Manager·T3는 정상 실행 중이고 persistent `login` 키링의
Locked=false를 메타데이터로 확인했다. 기존 environment ID를 유지한 채
`orion-auth` 탭에서 Electron 44.7.2의 실제 웹페이지 읽기를 확인했다.
첫 switch 호출의 exit 4와 이후 Home Manager 재시도 성공은 별도 결과로 구분한다.
2026-10-23 사용자가 로그인한 뒤 제어권을 반환했고, agent가 기존 `orion-auth`
탭의 실제 Google 계정 페이지에서 의도한 이름·이메일을 읽었다. 같은 프로필로
새 agent 탭을 열어도 추가 인증 없이 같은 계정이 읽혔다. 확인용 새 탭은 닫았으며
기존 사용자 로그인 탭은 유지했다. 브라우저 재실행 유지·Torvalds OFF는 미검증이다.
현재 실행에는 기존 D overlay가 포함되어 있으며 원본 T3의 검증으로 간주하지 않는다.
현재 클라이언트에서는 `orion-auth`가 `Removed profile`로 표시되고 사용자
Take control 입력이 되지 않는다는 보고를 받았다. 이는 해당 ID가 클라이언트의
프로필 목록에 없는 경우의 UI 표기다. 별도 비로그인 페이지에서는 agent 클릭으로
카운터가 바뀌었다. 이후 사용자가 제공업체 콘솔에 Xfce가 보인다고 확인하고
로그인을 완료했다. 이는 현재 세션의 인증과 agent 읽기를 입증하며, T3의 원격
입력 문제가 해결됐다는 증거로 사용하지 않는다.

### 원격 입력 경로 조사

휴대폰과 desktop 모두 Release control이 유지되는데 입력되지 않는다고 확인됐다.
현재 native 탭의 `preview_status`에는 `viewport`가 없다. Pin된 소스에서
`layoutSize()`는 `page.viewportSize()`를 반환하고, null이면 `broadcastViewport()`는
크기 메시지를 보내지 않는다. Client `ServerBrowserSurface.pagePoint()`는 크기
정보가 없으면 입력 좌표를 만들지 않는다. Native 탭의 resize 경로도 생략된다.
이 코드 경로와 실행 상태가 보고된 증상을 설명한다. WebSocket packet capture나
수정 후 사람의 종단 입력 검증을 수행한 것은 아니다.

공식 v0.1.2의 ServerBrowser, ServerBrowserContexts, ServerBrowserSurface에서도
해당 경로가 남아 있음을 읽기로 확인했다. 단순 업데이트로 해결된다고 보장할
근거는 없다. 추가 Nix/bundle 패치를 적용하지 않고, 현재 GUI를 직접 조작하는
표준 콘솔 경로와 upstream의 수정 여부를 확인한다. 기존 D 구성은 완성된 사람의
원격 로그인 경로로 취급하지 않는다.

## 재검토: 표준 기능의 실제 결과를 먼저 확인한다

현재 실행 중인 D를 최소 표준 해법으로 확정하지 않는다. 기존 `session-apply` 재실행
안내도 철회한다. 구현·빌드 출력·백업·이전 jj 후보는 비교 자료로 보존한다.

먼저 표준 NixOS GUI 세션과 수정하지 않은 T3 desktop에서 사람이 기능을 확인한다.
인증·프로필·원격 읽기·재실행 유지가 실제로 성립하는 범위만 Nix에 고정한다.
기본 세션이 작동하기 전에 전환 실행기나 T3 bundle 보완을 더하지 않는다.

- [NixOS 매뉴얼](https://nixos.org/manual/nixos/stable/#sec-xfce)은 Xfce와 display
  manager의 표준 구성을 제공한다. GUI 초기 동작은 이 경로로 먼저 확인한다.
- [T3 세션 가져오기](https://github.com/pingdotgg/t3code/blob/main/docs/user/browser-import.md)는
  공식 기능이다. 현재 pin의 `apps/desktop/src/ipc/methods/preview.ts`와
  `BrowserImport.ts`에서는 데스크톱 앱의 로컬 Electron partition에 기록한다.
  environment ID는 저장 scope이며 Torvalds에서 Orion 서버로 세션을 전송하는
  기능이라고 해석할 수 없다. 현재 source 목록에는 Zen이 없다.
- [Google 안내](https://support.google.com/accounts/answer/7675428?co=GENIE.Platform%3DDesktop&hl=ko)는
  자동화·앱 내장 브라우저의 로그인이 거절될 수 있다고 설명한다. GUI 또는
  Electron native 전환 자체를 Google 로그인 해결의 근거로 삼지 않는다.

아래 내용은 보존한 D 구현의 설명이며 운영 성공 증거가 아니다.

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

실제 LightDM/Xfce·T3 실행, persistent login 키링의 잠금 해제 메타데이터,
native 페이지·Google 계정 읽기와 같은 프로필의 새 탭 인증 공유를 확인했다.
T3 원격 입력은 실패한 상태이며, sandbox 실제 동작·브라우저 재실행 후 인증 유지·
Torvalds OFF·production 종료/cgroup·재부팅 복구는 아직 확인하지 않았다.
과거 A의 격리 native 시험을 D의 운영 성공으로 옮겨 쓰지 않는다.
