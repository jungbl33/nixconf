# Orion GUI 구성 후보

> 2026-11-25 정리: 아래 기록은 2026-10-23~25 비교 당시의 이력이다. T3 0.1.7에서
> upstream이 native viewport 전송을 포함해 로컬 overlay는 제거됐고, 이미 `main`으로
> 승격·대체된 bookmark(`orion/gui-native-custom`, `comparison`, `session-v1`,
> `session-native`, `default-native`, `remote-input`)와 `~/nixconf-variants`
> 작업공간은 정리했다. 미검증 대안 bookmark인 `orion/gui-xfce-xrdp`(`oyqqukrm`)와
> `orion/gui-gnome-rdp`(`mmpqprxs`)만 jj에 보존한다.

현재 운영은 E에서 분기한 `orion/gui-remote-input`과 후속 종료 순서 보완이다.
사용자가 원격 미리보기의
Take control로 Google 로그인을 마치고 제어권을 반환한 뒤, agent가 같은 native
Default 탭에서 의도한 계정의 이름·이메일을 읽었다. 기존 A/B/C/D/E는 보존한다.

2026-10-24. 기본 작업공간 `~/nixconf`도 검증된 운영안의 후속 change로 맞췄다.
`NH_FLAKE`와 배포 경로는 계속 `~/nixconf`이며 새 경로를 추가하지 않았다.
이전 기본 작업공간의 비교 기록은 `orion/gui-comparison`에 보존했다.
후속 [종료 수정](orion-desktop-lifecycle.md)도 운영에 적용했고, 실제 2초 내 정상 종료와
재시작 뒤 동일 Google 계정의 로그인 유지를 확인했다.

## 이전 D 전환 기록

2026-10-23. 현재 구현을 보존하고, native 전용 구성을 추가하기 전의 공통 기준
`ullwlmps / 80887954`에서 GUI 후보들을 만들었다. **최초 D의 운영 전환 권고는
철회했었다.** D의 전체 시스템 빌드는 통과했으나 최초 전환은 GUI 초기 적용에서
실패했고 이전 system/web T3가 복구됐다. 표준 GUI와 수정하지 않은 T3의 인증·
프로필 동작을 먼저 확인한 뒤 운영 후보를 다시 판단한다.
그 뒤 외부 SSH 전환과 사용자 키링 입력으로 D가 실제 적용됐다. 현재 GUI·키링·
T3 native 페이지 읽기를 확인했다. 사용자가 로그인하고 제어권을 반환한 뒤에는
기존 `orion-auth` 탭과 같은 프로필의 새 agent 탭에서 실제 Google 계정의 이름·
이메일을 읽었다. 브라우저 재실행 유지는 미검증이다.
이는 기존 overlay를 포함한 D의 실행 확인이며 최소 표준 해법의
확정이나 원본 T3 검증을 뜻하지 않는다.
당시 D 클라이언트의 전용 프로필 표시는 `Removed profile`이며 사용자 제어 입력이
실패했다. 제공업체 콘솔에 Xfce가 보인다는 사용자 확인 이후 로그인과 agent의
계정 읽기는 성공했지만 D의 원격 입력 결손은 남아 있었다. 그 인증 증거와 이후의
원격 입력 수정을 구분한다.

## jj에서 보존한 결과

- `orion/gui-native-custom`: 기존 `mwzqvllt / a16f281f88d7`을 그대로 보존한다.
  그 자식인 문서 비교 change는 `orion/gui-comparison`에 보존한다. 기본
  `~/nixconf` 작업공간은 현재 운영안으로 진행했으며 이전 구현은 jj에서 남는다.
- `orion/gui-xfce-xrdp`: `oyqqukrm`, 작업공간 `~/nixconf-variants/orion-xfce`.
  공통 기준에 Xfce와 XRDP의 표준 NixOS 설정을 추가한다.
- `orion/gui-gnome-rdp`: `mmpqprxs`, 작업공간 `~/nixconf-variants/orion-gnome`.
  공통 기준에 GNOME/GDM과 GNOME Remote Desktop의 Remote Login을 추가한다.
- `orion/gui-session-native`: 작업공간 `~/nixconf-variants/orion-session`.
  기존 Bochs 화면의 LightDM/Xfce 세션에 T3 native 단일 backend를 연결한다.
  RDP/VNC를 추가하지 않고 키링 잠금 해제는 SSH에서 직접 한다.
  원래 구현 `nuwwyymr / 8c9c87e1`은 `orion/gui-session-v1`에 보존하고,
  그 자식에는 최초 전환 결과와 재검토 문서를 기록했다.
- `orion/gui-default-native`: 작업공간 `~/nixconf-variants/orion-default`.
  D의 기록에서 분기해 T3의 기본 영속 Default 프로필을 사용한다. 서버에만 추가한
  `orion-auth` 등록과 그 ID에 결합한 native-only 검사를 제거한다. Backend는 원본을
  참조하고 기존 background-rendering client 보완만 유지한다. D와 로그인 데이터는
  보존한다. E는 승인된 운영 전환과 부팅 기본값 등록을 마쳤고 실제 native Default
  탭에서 의도한 Google 계정의 이름·이메일을 읽었다. 원격 Take control 입력은
  아직 해결되지 않았다.
- `orion/gui-remote-input`: 작업공간 `~/nixconf-variants/orion-remote-input`.
  E를 보존한 자식에서 native 페이지의 실제 CSS viewport를 기존 원격 viewer에
  전달한다. 기존 T3 입력과 제어권 경로를 연결하는 수정이며 작은 Nix 출력 빌드와
  실제 Electron의 격리 클릭·입력 시험을 통과했다. 승인된 백업·전체 시스템 빌드와
  표준 전환을 마쳤고 현재 운영 및 부팅 기본값에 적용됐다. 실제 원격 Take control
  로그인 완료·제어권 반환 후 같은 Default 탭의 계정 읽기까지 확인했다.

위 비교 당시 `dev` bookmark는 `80887954`에 유지했고 입력 갱신과 push는 하지 않았다.
2026-10-25 후속 작업은 모든 flake 입력을 최신 조회하고 선택한 운영 계보를
`main`으로 게시한다. 비교용 bookmark와 workspace는 그대로 보존한다.
이 비교를 자동으로 Accepted ADR로 승격하지 않는다. 현재 실행으로 확인한 선택은
`orion/gui-remote-input`이며 cached overlay의 pin 갱신·제거 비용은 남는다.

```sh
jj workspace list
jj log -r 'orion/gui-native-custom | orion/gui-xfce-xrdp | orion/gui-gnome-rdp | orion/gui-session-native | ullwlmps | @'
jj diff --from ullwlmps --to orion/gui-xfce-xrdp
jj diff --from ullwlmps --to orion/gui-gnome-rdp
jj diff --from ullwlmps --to orion/gui-session-native
```

각 B/C workspace의 `docs/orion-gui-candidate.md`, D의
`docs/orion-session-browser.md`에 범위·운영 전제와 미검증 항목을 기록했다.
선택 전에는 비교용 변경을 서로 합치지 않는다.

## 같은 목표와 현재 범위

최종 목표는 원격 미리보기의 Take control로 사람이 직접 로그인하고, 제어권을
반환한 뒤 agent가 Orion의 같은 브라우저 프로필에서 계정을 읽는 것이다.
제공업체 콘솔의 로그인 성공은 원격 입력의 성공을 대신하지 않는다. Orion native
실행 위치는 확인됐으므로 Torvalds 전원 OFF를 별도 검증 조건으로 두지 않는다.

후보 A는 GUI 기반과 T3 native 연결을 함께 구현했다. 후보 B/C는 표준 GUI
기반을 비교할 수 있게 구현한 단계다. 일반 Firefox의 로그인 상태는 기존 T3
headless 브라우저에 전달되지 않는다. B/C의 변경량이 작다는 사실만으로 최종
목표를 더 싸게 달성했다고 결론 내릴 수 없다. T3 연결 비용까지 확인해야 한다.
D는 GUI 기반뿐 아니라 실제 desktop/backend 선택과 키링·native 프로필 연결까지
구현한다. 운영 Google 계정 인증과 agent 읽기는 확인했으며, 원격 Take control
입력 문제는 남아 있다.

## 후보별 비용 장부

### A: 기존 native 전용 구성

Xvnc, Openbox, private D-Bus/keyring, Python runner, profile sentinel과
pinned T3 client/backend overlay를 직접 조합한다. native attach 실패 뒤 다른
프로필로 진행하는 상태를 막고 T3의 배경 rendering/profile 등록 문제를 보완한다.
대신 세션 수명, 키링, upstream bundle 갱신과 운영 복구를 저장소가 소유한다.

작은 overlay 빌드와 격리된 native stream/control/세션 유지 증거가 있다.
생산 서비스 전환, 실제 Google 인증과 Torvalds OFF에서의 종단 성공은 미검증이다.
후속 전환 기록과 제한은 [GUI 세션 기록](orion-session-browser.md)에서 확인한다.

### B: Xfce + XRDP

NixOS가 원격 Xorg 세션과 로그인 서비스를 소유하고 PAM이 일반 계정 인증과
키링을 연결한다. Home Manager가 앱·유휴 절전·별도 SSH agent 설정을 소유한다.
새 자체 supervisor나 T3 bundle 변경을 추가하지 않는다.

직접 관리할 개념은 XRDP와 Xfce 세션이다. stock 모듈의 설정과 로그로 진단한다.
현재 T3 연결 결손은 남아 있고, disconnect 후 지속성과 키링 자동 unlock은
Orion에서 확인해야 한다. 실제 메모리나 CPU 절감은 아직 측정하지 않았다.

### C: GNOME + Remote Login

NixOS의 GNOME/GDM/Remote Desktop 모듈이 로그인·키링·데스크톱을 통합한다.
GNOME Remote Desktop 50.2의 system Remote Login 경로를 채택하고 기존 unit을
`graphical.target`에 연결한다. TLS와 시스템 접속 자격 증명은 운영자 상태다.

데스크톱 통합의 이점과 GNOME 기본 앱·서비스의 비용이 함께 생긴다. 정적
네트워크, SSH agent와 기존 ingress를 유지하도록 NetworkManager/GCR agent/Avahi를
채택하지 않는다. T3 연결, 가상 GPU 렌더링, handover와 자원 사용량은 미검증이다.

### D: 표준 Xfce 세션 + T3 native

Orion에는 connected Bochs 가상 화면이 이미 있다. LightDM/Xfce가 이를 소유하고
정상 사용자 그래픽 세션을 만들며, 기존 T3 unit이 그 세션에 연결된다. 키링을
기다린 뒤 cached Electron이 기존 state/port/Connect의 backend를 단독 소유한다.
바탕화면 원격 접속 서버는 넣지 않는다. GUI 자동 로그인과 암호화 키링 잠금 해제는
구별하며, 재부팅 뒤 키링 암호는 사용자가 SSH에서 입력한다.

VNC·private D-Bus/keyring·Python GUI supervisor와 root sentinel을 제거한
구조다. T3의 rendering/profile 결손에 대한 bounded overlay는 남고, native가
없으면 authenticated context 생성 전에 거부하는 검사를 추가한다. 모든 동작을
stock이라고 주장하지 않는다. 새 native-only 검사의 근거·제거 조건은 D 문서에
제안으로 남겼고 기존 Accepted ADR을 확대하지 않았다.

### E: 같은 GUI에서 T3 기본 Default 사용

GUI와 서비스 구조는 D를 재사용하고 별도 프로필 정책을 제거한다. D의 서버 전용
등록은 Orion 현지 앱의 프로필 목록에도 반영되지 않아 `Removed profile`이 보였다.
Default는 upstream의 영속 프로필이며 해당 environment에 저장 범위를 가진다.

작은 출력과 unit contract 빌드, NixOS/HM assertions가 통과했다. 출력의 backend
파일 21개가 원본을 참조함을 확인했고 Default/native context의 6개 분기를 검사했다.
기존 `orion-auth` 인증은 별도 저장 범위에 보존한다. 승인 뒤 일관 백업과 전체
시스템 빌드를 수행하고 표준 `nh os switch`로 E를 적용했다. 현재 system과 부팅
기본값이 같고 Home Manager는 success다. 처음의 Xfconf 적용 실패는 이미 공급된
서비스를 사용자 D-Bus의 `ReloadConfig`로 다시 읽은 뒤 해소했다. 새 Nix 보완이나
D-Bus 재시작은 하지 않았다.

새 agent Default 탭의 실제 계정 이름·이메일 읽기와 Electron 44.7.2 native
runtime을 확인했다. 원격 Take control 입력은 아직 해결하지 않았다. 전환 중
desktop 종료가 SIGTRAP/core-dump로 기록돼 정상 종료도 미해결로 남긴다.

Native가 붙지 않으면 upstream의 headless fallback이 가능하므로 이름만으로 인증을
판정하지 않는다. 실제 runtime과 계정 읽기를 확인한다. 원격 입력 실패도 해결됐다고
주장하지 않는다. 범위와 남은 검증은 E 작업공간의 `docs/orion-default-browser.md`에 있다.

### E의 후속: 원격 Take control 입력 수정

같은 표준 GUI와 Default를 사용한다. Native CDP page의 `viewportSize()`가 null일 때
원래 서버가 viewport를 보내지 않아 원격 client가 좌표를 만들지 못하는 오류를
수정한다. 기존 `readPageMetrics`로 CSS 크기를 읽고, viewer 연결과 native resize에
기존 viewport 메시지를 보낸다. 제어권·입력 dispatch·프로필 정책은 바꾸지 않는다.

기존 overlay에 정확한 SHA/preimage 검사를 가진 backend 보완을 포함한다. 이로 인해
원본 backend와 ESM entry의 로컬 복사 및 pin 갱신 때 재검토 비용이 생긴다. 별도
GUI·원격 desktop 서비스·Nix supervisor·입력 우회 경로를 추가하지 않는다.

실제 Nix 출력으로 원본의 입력 거부를 재현하고 native 100%/125% zoom의 클릭·입력과
resize, 기존 제어권 및 headless 동작을 확인했다. 운영에서는 사용자의 원격 Google
로그인 완료 보고 뒤 agent가 같은 native Default 탭에서 의도한 계정을 읽었다.
자세한 근거는 후속 작업공간의 `docs/orion-remote-input.md`에 기록한다. Upstream의
native viewport 전송 수정이 같은 시험을 통과하면 이 backend 보완을 제거한다.

## 저장소 원칙 적용

[판정 방법의 비용 비교](02_decision_method.md#7단계-패턴-후보를-비용-장부로-비교한다)에
따라 제거할 무효 상태, 새 개념, 진단·변경 비용을 함께 기록한다. B/C는 실제
소비자가 하나인 Orion 호스트에만 조합하며 새 범용 role이나 옵션 체계를 만들지 않는다.
GUI lifecycle은 배포판 모듈, 사용자 앱·환경 설정은 Home Manager에 둔다.
실험은 jj change/workspace에 남기고 운영의 별도 activation 경로를 만들지 않는다.

## 검증 범위와 다음 판정

B/C에 대해 pinned 입력으로 offline Nix 평가를 수행했다.

- NixOS/Home Manager assertion 모두 통과, 수정한 Nix 파일의 nixfmt 검사 통과.
- T3 user unit 전체, Codex 설정 출력, Connect 설정 내용과 기존 user service
  이름들이 `80887954`와 같다. T3 runner도 현재 web runner와 같은 store path다.
- 정적 주소·gateway·DNS·전역 firewall port 목록을 유지한다. 새 방화벽 허용은
  `tailscale0`의 TCP 3389뿐이며 autologin은 꺼져 있다.
- flake/lock, T3 runtime/adapter, SecondBrain·수집 runtime 소스를 바꾸지 않았다.

이는 설정 증거다. 전체 패키지 빌드, 새 서비스 실행, 실제 RDP·키링·Google
로그인은 검증하지 않았다. 실행 증거를 설정 평가로 대체하지 않는다.

D도 NixOS/HM assertion·네트워크/Connect 보존 평가와 작은 실행 번들 빌드를
통과했다. 실제 corrected backend에서 native/fallback 6개 분기, 별도 키링에서
최초 생성·daemon 재시작 후 stdin unlock, 설정 helper의 점유 port/JSON/소유 파일
보존·symlink 거부를 격리 검증했다. 이후 GUI 전체 빌드는 통과했으나 최초
live switch에서는 Xfconf 설정 적용이 실패했고 display manager도 시작되지 않았다.
외부 SSH 실행기는 이전 system/web T3를 복구했으며 첫 백업은 검증 후 보존했다.

추가 전환 실행기·bundle 보완보다 표준 GUI와 원본 T3의 실제 사용을 먼저 검증한다.
Google은 자동화·앱 내장 브라우저 로그인을 거절할 수 있으므로 native 전환 자체가
해결 근거가 되지 않는다. 공식 세션 가져오기도 현재 pin에서는 앱의 로컬 저장소에
기록하므로 Torvalds에서 Orion으로의 원격 전달을 보장하지 않는다. 자세한 근거와
표준 경로 우선 원칙은 D의 재검토 문서에 기록했다. A/B/C/D와 백업은 보존한다.
