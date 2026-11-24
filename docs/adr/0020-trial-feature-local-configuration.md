# ADR 0020: 기능별 Nix 구성 배치를 채택한다

- 상태: 구성 배치와 검사 조립 채택. 실행 코드 재작성은 `exp/code-locality`에서 검증 중.
- 날짜: 2026-11-10
- 범위: 명시적 호스트·사용자·workstation 선택과 외부 동작을 보존하며 모든 코드·설정의 내부 경계를 재검토한다.

## 근거

Ghostty 하나의 패키지 선택, 기본 설정, systemd 연결과 테마 선택을 이해하려면
flake, 역할 조립, session, theme 파일을 따라가야 했다. 넓은 `apps`, `development`,
`editor` 파일명도 앱 설정의 위치를 충분히 설명하지 못했다. flake의 Doctor fixture와
하나의 대형 contracts 파일은 호스트 조립과 기능별 검사를 읽는 동선을 길게 만들었다.

독립적으로 변경할 수 있다는 사실만으로 정보를 나눌 이유가 생기지는 않는다.
정보 은닉과 집중된 작업 공간의 이점을 원자성 요구와 별도로 평가하도록 F2를
수정한다. 파일 수나 줄 수를 줄이는 것 자체는 성공 조건이 아니다.

## 실험

기본 출발점은 클래스 없는 한 소스의 주 절차다. 현재 파일·함수·클래스 배치를
기본값으로 두지 않는다. Nix에서는 이에 해당하는 직접적인 attrset·표준 모듈 식에서
시작한다. 함수·객체·파일은 감추는 지식, 상태·자원 소유 또는 실제 외부 호출 계약이
탐색·인자·조정 비용보다 이로울 때 유지하거나 도입한다. 기존 테스트나 ADR의 존재만으로
경계가 정당화되지는 않는다. 명확한 코드는 줄을 바꾸기 위해 다시 쓰지 않는다.

- 호스트 manifest는 실제 채택 기능, 하드웨어와 호스트 예외를 명시한다.
- 공통 사용자 환경과 workstation Home manifest는 앱·기능 이름의 모듈을 선택한다.
  앱의 기본 설정, 패키지 선택과 연결 코드는 해당 기능 안에서 읽도록 모은다.
- Ghostty, Zed, Helix, Vesktop, Starship, Btop은 이름으로 찾는다. 공통 LSP 정책은
  한 곳에 두며 Zed Remote와 로컬 GUI의 실행 위치 차이는 명시적인 별도 모듈로 유지한다.
- Noctalia 공통 테마 조정, GTK/Qt endpoint와 공통 appearance는 각자의 범위를 유지한다.
  앱별 selector와 hook을 모은다고 palette 권위나 compositor 일반 정책을 복제하지 않는다.
- Orion의 T3, 활동 수집과 SecondBrain 유지보수는 별도 디렉터리로 구성한다.
  Grok·Chrome·로그인 브라우저 연결은 호스트의 Grok 모듈로 모은다.
- 일반 패키지는 소비 모듈의 표준 `pkgs`에서 고른다. 외부 Zen·T3 Desktop·Grok Bot 패키지와 공통
  appearance는 이 persona의 Home `_module.args`로 전달하고 소비 모듈이 필요한
  인자를 명시한다. imports는 정적이며 전역 입력 주입이나 전달용 생성자 체인을 만들지 않는다.
- 설치 플래그만 있는 작은 앱과 패키지 목록은 manifest에 직접 남긴다.
- 활동 bridge는 `run_once`가 잠금·정리·모드 순서를 소유한다. 상태 없는 설정 클래스와
  JSON report 변환 계층은 제거한다. durable ACK·재시도와 SQLite snapshot은 완료·실패
  경계가 실제로 달라서 유지한다.
- Doctor는 주 관측 절차와 작업 region을 한 파일에서 읽는다. 필요한 해석·검증만
  완료된 helper로 유지한다. 시험도 기본형과 비교하되 unittest·HTTP·Electron의 실제
  callback 규약과 자원 정리 책임은 지킨다.
- flake는 입력·외부 패키지 바인딩·호스트 조립을 드러내고, 검사는 `checks/default.nix`가
  기능별 파일을 명시적으로 조합한다. 기존 check 이름과 회귀 조건을 보존한다.

공용 `main`은 Nix 파일 배치, 기능별 검사 조립과 활동 수집 파일 이동을 채택한다.
Doctor와 활동 수집기의 기존 실행 코드 및 회귀 검사는 유지한다. 남은
`exp/code-locality`는 실행 코드와 그에 맞춘 검사 변경을 담는다.

## 2026-11-11: 선택 범위와 Home 구현의 위치를 분리한다

사용자 capsule과 workstation persona는 각각 `home/common.nix`,
`home/workstation.nix`를 선택한다. 계정·채널 연결, persona 범위, 외부 모듈과 제한된
Home 인자는 기존 조합 지점에 남긴다. 전달만 하더라도 선택·적용 범위·계약을 제공하는
계층의 역할을 보존한다.

일반 Home 앱 구현은 `home/apps/`, compositor·shell·toolkit과 공통 theme은
`home/desktop/`에서 찾는다. Helix·Zed의 실제 공통/desktop 변형은 같은 앱 디렉터리에
두고 desktop이 정적으로 같은 `./base.nix` 경로를 import한다. 호출자는 desktop 변형의
기본 조립 규칙을 반복하지 않는다. 공통/desktop의 적용 대상은 섞지 않고, 앱별 variant를
위한 전역 flag나 새로운 옵션 DSL은 추가하지 않는다.

NixOS와 Home의 보안 연결을 함께 소유하는 browser-vault·1Password는 role에 남긴다.
Orion의 서비스·데이터 수명도 host-local로 유지한다. 작은 설치 선택은 manifest에 직접
남기며 모든 앱에 동일한 폴더/variant 형식을 강제하지 않는다.

이 변경은 앱별 발견성을 얻고, 구현과 적용 대상 manifest 사이의 탐색을 감수한다.
선언 구조의 역할과 평가된 최종 결과의 가독성은 별개다. 범위별 조회 도구는 후속으로
미루며 이번 변경에 `inspect` 명령이나 별도 구성 registry를 추가하지 않는다.
자세한 경로와 사용 계약은 [Home 안내](../../home/README.md)에 둔다.

## 보존·검증

변경 전후 네 호스트의 패키지, 앱 설정, 생성 파일, 서비스·타이머, Niri 구성을
평가하여 비교한다. 소스 파일을 옮기면 store 경로와 파생물 identity가 바뀔 수 있으므로
그 차이를 실제 설정·스크립트 본문의 변경과 구분한다. 기존의 경량 contract와
fixture 검사를 유지하며, 큰 패키지 closure나 전체 시스템 빌드는 별도 범위로 남긴다.

T3의 provider·데이터 경로·포트·단일 backend, 수집기의 cursor와 중복 제외,
SecondBrain 권위, 로그인 프로필, 샌드박스, 서명 및 네트워크 정책을 보존한다.
이 실험은 배포·로그아웃·앱 실행·서비스 재시작을 승인하지 않는다.

전수 검토 범위와 파일별 판정은 [검토 기록](../code-locality-review.md)에 남긴다.

## 비용과 재검토

파일 이동은 기존 경로를 참조하는 문서·검사와 다른 실험의 merge 비용을 만든다.
기존 bookmark의 과거 판본에는 과거 경로가 남는다. 현재 파일 위치는 README의
탐색 표와 각 manifest를 따른다.

후속 앱 변경에서 필요한 정보를 쉽게 찾고 수정할 수 있는지 확인한다. 전달용 파일이나
조합 부담이 늘면 해당 경계를 다시 검토한다. 실행 코드 실험을 중단하려면
`megamerge`에서 `exp/code-locality`만 제외한다. 채택한 Nix 배치는 공용 `main`에서
계속 쓰인다. 파일 이동만으로 runtime 상태나 사용자 데이터가 이동하지 않는다.
