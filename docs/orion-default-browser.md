# Orion 후보 E: 기본 Default 프로필

상태: 2026-10-23 운영 적용, Default의 실제 계정 읽기 확인. 원격 Take control 입력은
E 자체에서 미해결이었다. 후속 [원격 입력 구성](orion-remote-input.md)을 운영에
적용한 뒤 실제 원격 Take control 로그인과 같은 탭의 계정 읽기까지 확인했다.
`orion/gui-default-native`는 D의 기록을 포함한
`orion/gui-session-native`에서 분기한다. 기존 A/B/C/D와 로그인 데이터는 보존한다.

## 결과 계약

사용자는 Orion의 T3 desktop에서 직접 로그인하고, agent는 Orion의 같은 영속
프로필에서 의도한 계정을 읽는다. 최종 목표는 원격 미리보기의 Take control로
사용자가 직접 로그인하는 것이다. 제공업체 콘솔에서의 로그인만으로는 부족하다.
Torvalds 전원 OFF는 요구되는 검증이 아니다.

로그인 여부는 실제 계정 페이지로 확인한다. GUI 실행, 프로필 이름 또는 native
구성만으로 인증을 주장하지 않는다. 세션이 없으면 이를 보고하고 사람이 인증한다.
다른 프로필이나 계정으로 자동 재시도하지 않는다.

## D에서 줄인 것

- 서버에만 `orion-auth`를 builtin으로 추가하던 변경을 제거한다. Client는 자체
  프로필 목록을 사용하므로 이 변경이 있어도 Orion 앱에 `Removed profile`이 보였다.
- `orion-auth`라는 ID에 결합한 native-only backend 검사도 제거한다. Backend의
  프로필 등록과 native/headless 선택 코드는 cached upstream을 그대로 사용한다.
- Agent 지침은 T3의 기본 영속 프로필 `profileId="default"`를 명시한다. Default의
  Electron 저장 범위는 해당 environment ID이며 Torvalds의 로컬 프로필과 다르다.

LightDM/Xfce, 사용자 D-Bus와 GNOME keyring은 D와 같다. 새 원격 desktop 서비스,
감시 프로세스, 전환 실행기, profile sentinel 또는 입력 우회 코드를 추가하지 않는다.

현재 남는 T3 수정은 기존 client asset의 background rendering 한 곳이다. SHA256과
정확한 preimage/binding을 검사하며 cached artifact를 재사용한다. Desktop의 boot와
main entry는 경로 해석을 위해 바이트 그대로 복사하고 backend는 원본을 참조한다.
따라서 E도 완전한 stock T3라고 부르지 않는다. 이 보완의 필요성은 upstream 수정과
원본 T3의 실제 background tab 동작으로 다시 판단한다.

## 기존 세션과 실패 의미

D에서 Google 로그인 후 기존 `orion-auth` 탭과 같은 프로필의 새 agent 탭에서
계정 이름·이메일 읽기에 성공했다. 이 결과를 E의 Default 인증 증거로 옮기지 않는다.
기존 프로필을 삭제하거나 이름을 바꾸지 않고 cookie·키링 항목도 읽거나 복사하지
않는다. Default는 별도 저장 범위이므로 사람이 다시 로그인해야 할 수 있다.

E는 backend의 native-only 거부를 제공하지 않는다. Upstream은 native tab이
붙지 않으면 별도 headless context를 사용할 수 있다. Agent는 실제 runtime과 의도한
계정의 인증을 확인하고, 세션 부재를 발견하면 중단해 설명한다. 이름을 바꾸거나
로그인 화면을 열었다는 이유로 성공 처리하지 않는다.

휴대폰과 Torvalds client에서 보고된 T3 원격 입력 실패는 이 변경의 해결 범위가
아니다. 제공업체 콘솔에서 Orion의 실제 T3 앱을 조작할 수 있으며 D의 로그인은
그 콘솔 확인 뒤에 이루어졌다. 별도 VNC 서버를 설치한 것은 아니다.

## 검증과 운영 적용

작은 overlay/runner 및 unit contract 빌드가 통과했다. 실제 출력의 backend 파일
21개는 upstream 원본을 참조하며 boot/main 내용도 원본과 같음을 확인했다.
기존 context 분기 검사에서 Default의 native 연결 성공·연결 오류·native 부재와
popup, incognito 등 6개 경우가 통과했다. NixOS/Home Manager assertions,
Python/JavaScript 문법과 변경 파일의 공백 검사도 통과했다.
이 검사는 실제 Default 계정 인증이나 GUI 입력 시험을 대신하지 않는다.
계정 데이터는 fixture로 사용하지 않았다.

명시적 승인 뒤 전체 시스템 빌드와 외부 SSH의 표준 `nh os switch`로 적용했다.
전환 전 T3와 관련 수집 작업을 멈추고 T3 state, exporter/collector cursor,
Electron 및 일반 키링을 함께 백업했다. 백업
`~/.local/state/t3code-backups/20261023T204349+0900-default.BFfdwR`의 archive와
SHA256 검사가 통과했다. 기존 D system·jj bookmark와 로그인 데이터도 유지한다.

첫 activation은 기존 사용자 D-Bus가 새 Xfconf 서비스를 찾지 못해 Home Manager
설정 적용에서 실패했다. 이미 공급된 서비스의 등록을 표준 D-Bus `ReloadConfig`로
다시 읽고 기존 xfconf 설정을 적용했다. Nix 보완이나 D-Bus 재시작은 하지 않았다.
이후 같은 system에 대한 `nh os switch`가 성공했다. `/run/current-system`과
`/nix/var/nix/profiles/system`은 모두
`/nix/store/6ndi4k9xhppca8mls6mzdw9ln1n3fjl5-nixos-system-orion-26.05.20261020.cd4ea8d`를
가리키며 Home Manager의 결과는 success다.

새 agent 탭을 명시적인 `profileId="default"`로 열고 사용자가 제어권을 반환한 뒤
실제 Google 계정의 이름·이메일을 읽었다. 같은 탭의 user agent는 T3CodeBeta
0.1.1 / Electron 44.7.2였고 headless fallback이 아닌 native 경로를 확인했다.
현재 desktop startup 기록의 safeStorage backend는 `gnome_libsecret`이다.

전환 중 이전 desktop 종료는 `SIGTRAP` / `core-dump`로 기록됐다. 현재 서비스의
정상 실행과 구분하며 정상 종료 검증을 통과한 것으로 쓰지 않는다. 원인과 표준
서비스 설정으로 해결 가능한지는 아직 확인하지 않았다. 원격 입력 해결을 우선하며
종료 진단을 선행 조건으로 두지 않는다. 사용자가 원격 미리보기에서 직접 입력하고
인증을 마치는 결과를 확인하기 전에는 최종 목표가 완료됐다고 기록하지 않는다.
