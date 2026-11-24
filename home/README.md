# Home 구현과 선택

`users/jungblee/default.nix`는 계정과 채널별 Home Manager 연결을 소유하며
`common.nix`를 선택한다. `roles/jungblee-workstation/default.nix`는 NixOS/Home의
그래픽 persona를 조합하며 `workstation.nix`를 선택한다. 두 manifest의 설정은 같은
사용자 Home에 합쳐진다. 파일 순서는 실행 일정이 아니며, 기존 목록 병합 순서는 유지한다.

| 수정할 내용 | 위치 |
| --- | --- |
| 모든 호스트에서 사용할 사용자 도구 | `common.nix` |
| workstation에서 사용할 GUI·연결 | `workstation.nix` |
| 공통 T3 Desktop·Grok Bot·Moonlight 선택과 Grok 콜백 | `workstation.nix` |
| Ghostty의 패키지·설정·세션·테마 연결 | `apps/ghostty.nix` |
| Zed 공통 언어 설정 / 로컬 GUI | `apps/zed/base.nix` / `desktop.nix` |
| Helix 공통 편집 설정 / 그래픽 연결 | `apps/helix/base.nix` / `desktop.nix` |
| Niri의 창 규칙·단축키 | `desktop/niri.nix` |
| Noctalia shell·lockscreen·worker | `desktop/noctalia.nix` |
| 공통 theme 생성·receipt·검증 | `desktop/theme/` |
| GTK·Qt endpoint / 공통 모양·폰트 | `desktop/toolkits.nix` / `appearance.nix` |
| 공통 언어 검사 / 설치 도구 | `language-policy.nix` / `language-tools.nix` |
| 프롬프트 문법 | `prompt-policy.nix` |

Helix·Zed의 `desktop.nix`는 `imports = [ ./base.nix ];`로 기본 구성을 함께 선택한다.
`common.nix`도 같은 파일 경로를 import하므로 Nix 모듈의 경로 기준 중복 제거를 사용한다.
호출자는 base의 설치·언어 설정과 desktop의 연결 규칙을 직접 조립하지 않는다.
공통 설정은 GUI 패키지나 persona 인자를 요구하지 않으며, Zed base는 로컬과 remote
양쪽에서 사용된다. Desktop 설정이 GUI 패키지와 환경별 연결을 추가한다.

일반 모듈은 Home Manager의 표준 `config`, `lib`, `pkgs`를 사용한다. Appearance·외부
Zen·T3 Desktop·Grok Bot·선택 실험의 Niri 규칙은 persona의 제한된 Home 인자로 전달된다. 같은 파일 이름의
공통화나 일괄 variant 생성, 전역 입력 주입, 자동 discovery는 하지 않는다.

이 배치는 앱 구현을 찾는 비용을 줄이고, 적용 대상은 manifest에서 확인하는 탐색을
남긴다. 선택·범위·외부 계약을 제공하는 전달 계층은 유효하다. NixOS/Home 보안을 함께
구성하는 browser-vault·1Password는 role에, Orion의 서비스·데이터 소유권은 host에 남긴다.
단순 설치 선택은 해당 manifest에 직접 적는다.

선언의 변경 국소성과 평가 결과의 가독성은 별개다. 범위별 조회 도구는 이번 변경에
포함하지 않는다. 이 파일 이동은 사용자 설정·로그인 프로필·서비스 상태를 이동하거나
활성화하지 않는다.
