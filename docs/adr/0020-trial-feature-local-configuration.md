# ADR 0020: 기능별 Nix 구성 배치를 채택한다

- 상태: Accepted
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

## 결정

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
- 활동 수집 구현과 그 설정을 Orion의 같은 디렉터리에 둔다.
  잠금, durable ACK, 재시도와 SQLite snapshot의 계약을 보존한다.
- flake는 입력·외부 패키지 바인딩·호스트 조립을 드러내고, 검사는 `checks/default.nix`가
  기능별 파일을 명시적으로 조합한다. 기존 check 이름과 회귀 조건을 보존한다.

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
선언 구조의 역할과 평가된 최종 결과의 가독성은 별개다. 파일 배치는
[Home 안내](../../home/README.md)에서, 합쳐진 설정은 [구성 조회](../inspection.md)에서 확인한다.

## 2026-11-25: 공동 변경 기준과 실용적 경계 보완

기능별 배치를 실제 운영과 리팩터링에 적용하면서 다음 기준을 명시적으로 굳혔다.

- **DRY는 우연한 유사성이 아니라 공동 변경(co-change)을 따른다.** 워크스테이션 3대의
  호스트 manifest, 호스트별 `power.nix`·`memory.nix`, 워크스테이션과 Orion의 Grok Bot은
  현재 값이 비슷하더라도 변경 축이 독립적이므로 합치지 않는다. 반면 하나가 바뀌면 다른
  쪽도 반드시 함께 움직여야 하는 내부 프로토콜·경로·해시는 해당 서브시스템 안의 단일
  계약 모듈(`hosts/orion/secondbrain/contract.nix`, `home/desktop/theme/protocol.nix`)로
  모은다.
- **수직 OS + Niri 경계는 role에서 완결한다.** `browser-vault.nix`·`onepassword.nix`와
  같은 방식으로 `roles/jungblee-workstation/input-method.nix`가 `fcitx5` OS 선언과 Niri
  IM 환경변수를 함께 소유한다.
- **마찰 제거 자체보다 트레이드오프와 실용성을 먼저 따진다.** 결합 방향만 뒤집히는
  이동(`ghostty.nix`↔`onepassword.nix`의 2줄), 변경 빈도가 극히 낮은 값(`appearance`의
  이름/패키지 분리), 다단 인자 전달 체인을 되살리는 `_module.args` 제거, 작은 파일에
  폴더 대칭을 강제하는 분해(`btop.nix`), 새 `lib.mkForce` 우선순위를 들이는 조기
  추상화(`starship`)는 의도적으로 하지 않는다.
- **진단과 개발 진입점도 같은 실용성 기준을 따른다.** `scripts/doctor.nu`는 얇은
  진입점으로 두고 `scripts/doctor/{common,t3,workstation,orion}.nu`로 분리했다
  (2026-12-13 테마 인증 루프 퇴역에 따라 `theme-formats.nu`·`theme-pipeline.nu`는 제거). 루트
  `.envrc`는 `nix-direnv`의 `use flake`가 멀티 호스트 `flake.lock` 전체 입력을
  `nix flake archive`로 다운로드하는 비용이 커서 제거하고, 필요할 때만 `nix develop`을
  직접 사용한다.

## 보존·검증

변경 전후 네 호스트의 패키지, 앱 설정, 생성 파일, 서비스·타이머, Niri 구성을
평가하여 비교한다. 소스 파일을 옮기면 store 경로와 파생물 identity가 바뀔 수 있으므로
그 차이를 실제 설정·스크립트 본문의 변경과 구분한다. 기존의 경량 contract와
fixture 검사를 유지하며, 큰 패키지 closure나 전체 시스템 빌드는 별도 범위로 남긴다.

T3의 provider·데이터 경로·포트·단일 backend, 수집기의 cursor와 중복 제외,
SecondBrain 권위, 로그인 프로필, 샌드박스, 서명 및 네트워크 정책을 보존한다.

## 비용과 재검토

파일을 옮길 때는 기존 경로를 사용하는 문서, 검사, 모듈의 참조도 바뀐다.
후속 앱 변경에서 필요한 정보를 쉽게 찾고 수정할 수 있는지 확인한다.
전달용 파일이나 조합 부담이 늘면 해당 경계를 다시 검토한다. 파일 이동 시
runtime 상태와 사용자 데이터의 경로는 유지한다.
