# Orion native 탭의 원격 Take control

상태: 2026-10-23 운영 적용과 실제 원격 Take control 로그인·같은 탭 계정 읽기 확인.
이 문서는 `docs/personal-workflow`에 보존된 2026-10 전환 기록이며, 아래에 나오는 일회성
격리 검증 스크립트(`checks/t3-native-viewport-test.cjs`, `checks/t3-native-profile-test.mjs`)는
상류 반영 후 2026-11-25 정리되었다.

## 결과 계약

휴대폰 또는 원격 desktop/web client의 미리보기에서 사용자가 Take control을
누르고, 로그인 화면을 클릭하고 글자를 입력하며 직접 인증을 마칠 수 있어야 한다.
Release control 뒤 agent가 같은 native Default 탭의 실제 계정을 읽는다.
비밀번호와 2단계 인증은 사용자가 해당 화면에만 입력한다.

제공업체 콘솔에서 대신 로그인한 결과나 agent의 직접 CDP 입력만으로 원격 제어가
해결됐다고 판단하지 않는다. 브라우저의 Orion native 실행 위치는 이미 확인됐다.
Torvalds 전원 OFF는 이 목표의 검증 항목이 아니다.

## 원인과 최소 수정

T3 0.1.1의 native CDP page는 `viewportSize()`가 null이다. 원래
`ServerBrowser.broadcastViewport`는 이때 아무 메시지도 보내지 않는다. 원격
`ServerBrowserSurface.pagePoint`는 viewport가 없으면 null을 반환하므로 영상과
제어권 표시가 있어도 클릭·터치 좌표를 만들 수 없다.

기존 `broadcastViewport`가 native 페이지에는 T3의 기존 `readPageMetrics`로 측정한
CSS width/height를 보내도록 수정한다. Viewer 연결 시 첫 전송을 기다리고,
`Page.frameResized` 때 같은 메시지를 갱신한다. Headless의 크기·zoom 계산,
제어권 판정, 입력 dispatch, 프로필과 native/headless 선택은 그대로다.

기존 cached overlay 한 곳에 이 수정을 포함한다. 원본 backend 전체 SHA256,
함수 preimage와 binding 및 4개 호출 위치를 정확히 검사한다. ESM entry는 원본
내용으로 복사해 수정된 backend의 로컬 import를 유지한다. T3 전체 소스 빌드,
새 GUI·네트워크·서비스·supervisor·입력 우회 경로는 추가하지 않는다.

## 검증 증거와 한계

`checks/t3-native-viewport-test.cjs`는 계정 데이터가 없는 별도 user-data 디렉터리와
현재 pin의 Electron 44.7.2를 사용한다. 실제 compiled backend 함수와 원래 client의
좌표 변환을 읽어 다음을 확인했다.

- 원본 native 경로는 viewport를 보내지 않고 원래 client가 입력 좌표를 버린다.
- 수정 후 idle 페이지도 최초 viewport를 보내고 실제 native 창 resize가 반영된다.
- 100%와 125% zoom에서 변환한 좌표의 클릭과 글자 입력이 실제 native input에 도달한다.
- 다른 viewer의 제어권에서는 client 좌표 생성이 거부되며 headless zoom 결과는 같다.

작은 Nix 출력과 기존 unit contract 빌드가 통과했다. 실제 Nix 출력으로 위 native
시험과 기존 Default/native context 6개 검사 및 서버 ESM entry 실행을 확인했다.
NixOS/Home Manager assertions도 통과했다.

명시적 승인 뒤 전체 시스템을 빌드하고 외부 SSH에서 백업·표준 `nh os switch`를
수행했다. 현재 실행과 부팅 기본값은 모두
`/nix/store/m0magkdki1i48c6d695arw9k95iiddch-nixos-system-orion-26.05.20261020.cd4ea8d`다.
Home Manager 결과 success, T3의 21:28:25 KST 새 실행과 실제 native Electron 탭을
확인했다. 백업 `~/.local/state/t3code-backups/20261023T212757+0900-remote-input.ywR5Hg`의
SHA256 검사도 다시 통과했다. 입력 시험용 새 탭은 Default이며 계정 데이터를
시험 입력에 사용하지 않는다.

운영 시험에서는 사용자의 제어권 반환 뒤 시험 페이지의
`입력 전달 확인: orion-test`를 읽었다. 이어 같은 탭에서 Google 로그인 화면을
열었다. 사용자가 원격 미리보기의 Take control로 로그인 완료 및 Release control을
보고했고, agent는 그 Default 탭의 실제 Google 계정 페이지에서 의도한 이름과
이메일을 확인했다. 로그인 전 같은 탭의 native Electron 44.7.2 실행도 확인했다.
원격 제어권 획득·입력·인증·반환·agent 읽기의 결과 계약을 이 경로에서 충족했다.
계정의 실제 값과 자격 증명은 저장소에 기록하지 않는다.

기존 `orion-auth` 인증 데이터는 유지한다. 모든 client 종류의 별도 반복 시험을
완료했다고 주장하지 않는다. Upstream에서 native viewport 전송이 수정되면 같은
원격 입력 시험으로 확인한 뒤 이 backend 보완을 제거한다.
전환 중 관찰된 desktop 종료 SIGTRAP는 후속 [종료 수정](orion-desktop-lifecycle.md)에서
원인을 재현하고 최소 설정으로 보완했다. 2026-10-24 운영 적용 후 2초 내 코드 0
종료와 재시작한 native Default에서 재인증 없는 동일 계정 읽기까지 확인했다.

## 2026-10-25 입력 갱신 검토

T3 0.1.2와 `v0.1.3-nightly.20261024.3630`도 `broadcastViewport`가 여전히
`layoutSize(tab)`에 의존하고 `HostedBrowserWebview`의 `renderingActive`에
`serverDriven`을 포함하지 않는다. 따라서 두 보정을 제거하지 않고 0.1.2의
실제 cached client/backend hash, preimage, binding과 호출 개수를 다시 확인해
pin을 갱신했다. 이 검토는 새 버전의 운영 인증 시험을 대신하지 않는다.

0.1.2의 실제 cached 출력에 보정을 적용한 Nix 빌드와 unit 계약 빌드가 통과했다.
Default/native context 6개 검사와 private Xvfb의 실제 클릭·문자 입력, 100%/125%
zoom, resize 전달 및 제어권 거부 검사도 통과했다. Resize 검사는 X11의 device
scale 반올림을 고려해 창에 요청한 크기가 아니라 실제 페이지의 CSS 크기와 비교한다.
새 runner의 PATH에서 실제 Tailscale MagicDNS 조회도 성공했다. 전체 시스템 적용과
새 버전의 계정 로그인 유지 확인은 이 격리 검증에 포함하지 않는다.

- [0.1.2 viewport](https://github.com/pingdotgg/t3code/blob/v0.1.2/apps/server/src/preview/ServerBrowser.ts)
- [0.1.2 rendering](https://github.com/pingdotgg/t3code/blob/v0.1.2/apps/web/src/browser/HostedBrowserWebview.tsx)
- [nightly viewport](https://github.com/pingdotgg/t3code/blob/v0.1.3-nightly.20261024.3630/apps/server/src/preview/ServerBrowser.ts)

## 2026-10-28 입력 갱신 검토

T3 0.1.3은 `DesktopBrowserHost.syncPainting`의 캡처 상태를
`usePreviewBridge.createCaptureActivity`로 전달해 숨은 native guest도 캡처 중에는
그리도록 한다. 따라서 기존 frontend rendering 보정은 제거하고 cached client를
그대로 사용한다. `broadcastViewport`의 null viewport 문제는 남아 있어 backend
보정만 유지하며, 새 cached backend와 entry의 전체 hash 및 함수·호출 개수 검사를
갱신했다. 프로필 선택과 native attach 실패 처리는 upstream 동작을 유지한다.

캐시된 원본에 이 보정만 적용한 작은 Nix 출력
`/nix/store/h53m7a6324d5j4f2i4r185mghp9r3b6m-t3code-orion-session-0.1.3`의 빌드가
통과했다. 이 출력의 실제 backend와 upstream client 좌표 변환을 사용해 private
Xvfb에서 idle/resize viewport 전달, 100%/125% zoom의 클릭·문자 입력, 다른 viewer의
제어권 거부와 headless 계산 보존을 확인했다. Default/native context 6개 검사도
통과했고, 실제 0.1.3 provider 설정 변환에 기존 정책을 적용해 Codex만 활성화되는
것을 확인했다. 전체 flake의 빌드 없는 평가도 통과했다.

이 검토에서는 시스템과 서비스를 전환하지 않았다. 0.1.3의 전체 native stream,
실제 원격 Take control과 계정 세션 유지는 적용 승인 뒤 확인할 항목이며,
기존 버전의 운영 인증 증거를 새 버전의 성공으로 간주하지 않는다.

- [0.1.3 capture painting](https://github.com/pingdotgg/t3code/blob/v0.1.3/apps/server/src/preview/DesktopBrowserHost.ts)
- [0.1.3 capture activity](https://github.com/pingdotgg/t3code/blob/v0.1.3/apps/web/src/components/preview/usePreviewBridge.ts)
- [0.1.3 viewport](https://github.com/pingdotgg/t3code/blob/v0.1.3/apps/server/src/preview/ServerBrowser.ts)

## 2026-11-08 입력 갱신 검토

T3 0.1.7의 `ServerBrowser`는 native 페이지의 CSS 크기를 isolated world에서 읽고,
viewer 연결과 resize·페이지 로드·dialog 종료 때 크기를 전달한다. 읽기가 실패하면
마지막 유효한 크기를 유지하며, 연속 측정도 직렬화한다. 숨은 guest의 capture painting
경로도 upstream에 남아 있다. 기존 backend 보정과 symlink overlay를 제거하고
`t3CodePackage.desktop`을 직접 사용한다. Electron 선택과 launcher/provider PATH는
캐시된 upstream wrapper가 소유한다.

캐시에서 받은 수정 없는 0.1.7 backend와 같은 패키지의 Electron 44.9.3으로
`checks/t3-native-viewport-test.cjs`를 실행했다. 계정이 없는 별도 프로필과 Xauthority로
보호한 임시 Xvfb에서 최초 viewport, resize, 100%/125% 확대의 실제 클릭·문자 입력,
다른 viewer의 제어권 거부, headless 크기 계산이 통과했다. 검사는 T3 backend를
시작하거나 기존 프로필에 접속하지 않는다. `checks/t3-native-profile-test.mjs`의
Default/native 선택 6개 검사도 통과했다.
기존 Nix 설정 정책을 실제 0.1.7 설정 변환 함수에 적용한 네 가지 검사에서도
Codex만 활성화되고 지정한 실행 경로·home·`--strict-config`가 유지됐다.

운영 T3는 전환하지 않았다. 실제 원격 Take control, 같은 계정 페이지 읽기,
승인된 재시작 뒤 세션 유지 확인은 적용 후 남은 검증이다. 이전 버전의 운영 증거와
이번 격리 검사를 0.1.7의 운영 로그인 성공으로 합치지 않는다.

- [0.1.7 viewport와 이벤트 처리](https://github.com/pingdotgg/t3code/blob/v0.1.7/apps/server/src/preview/ServerBrowser.ts)
- [0.1.7 native viewport upstream 검사](https://github.com/pingdotgg/t3code/blob/v0.1.7/apps/server/src/preview/ServerBrowser.test.ts)
- [0.1.7 capture painting](https://github.com/pingdotgg/t3code/blob/v0.1.7/apps/desktop/src/preview/DesktopBrowserHost.ts)
