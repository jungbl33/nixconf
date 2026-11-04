# Home 구현과 선택

`users/jungblee/default.nix`는 계정과 공통 Home Manager 연결을 소유하며
`common.nix`를 선택한다. `roles/jungblee-workstation/default.nix`는 NixOS/Home의
그래픽 persona를 조합하며 `workstation.nix`를 선택한다. 두 manifest의 설정은 같은
사용자 Home에 합쳐진다. 파일 순서는 실행 일정이 아니며, 기존 목록 병합 순서는 유지한다.

| 수정할 내용 | 위치 |
| --- | --- |
| 모든 호스트에서 사용할 사용자 도구 | `common.nix` |
| workstation에서 사용할 GUI·연결 | `workstation.nix` |
| 공통 T3 Desktop·Grok Bot·Moonlight 선택과 Grok 콜백 | `workstation.nix` |
| Ghostty의 패키지·설정·세션·테마 연결 | `apps/ghostty.nix` |
| Luciole 파일 매니저·Noctalia 테마·MIME·피커 창 규칙 | `apps/luciole.nix` |
| Fastmail 계정·Noctalia JMAP 알림 플러그인 설정 | `apps/mail.nix` |
| 알림 클릭 시 aerc에서 해당 메일 열기 | `apps/aerc-open-mail.py` · `apps/aerc-view-uid.patch` |
| aerc 이미지 미리보기·Ghostty 종료 처리 | `apps/aerc-inline-octet-stream-images.patch` · `apps/aerc-no-sighup-reload.patch` |
| Zed 공통 언어 설정 / 로컬 GUI | `apps/zed/base.nix` / `desktop.nix` |
| Helix 공통 편집 설정 / 그래픽 연결 | `apps/helix/base.nix` / `desktop.nix` |
| Niri의 창 규칙·단축키·키보드 배치 | `desktop/niri.nix` |
| Noctalia shell·lockscreen·startup 순서 | `desktop/noctalia.nix` |
| 공통 theme 프로토콜·cold-cache bootstrap worker | `desktop/theme/default.nix` · `theme-runtime.py` |
| GTK·Qt endpoint / 공통 모양·폰트 | `desktop/toolkits.nix` / `appearance.nix` |
| 공통 언어 검사 / 설치 도구 | `language-policy.nix` / `common.nix` |
| 프롬프트 문법 | `prompt-policy.nix` |
| 에이전트 전역 안내(Grice 격률 · `jj-workflow` · `toolbox`) | `common.nix` · `agent-reply-policy.md` |
| 공용 원격 빌더 `grimoire` SSH 별칭·온디맨드 래퍼 | `grimoire.nix` · `grimoire-build.sh` |
| 공용 호스트 `grimoire`용 standalone Home Manager 구성 | `grimoire-standalone.nix` |

Helix·Zed의 `desktop.nix`는 `imports = [ ./base.nix ];`로 기본 구성을 함께 선택한다.
`common.nix`도 같은 파일 경로를 import하므로 Nix 모듈의 경로 기준 중복 제거를 사용한다.
호출자는 base의 설치·언어 설정과 desktop의 연결 규칙을 직접 조립하지 않는다.
공통 설정은 GUI 패키지나 persona 인자를 요구하지 않으며, Zed base는 로컬과 remote
양쪽에서 사용된다. Desktop 설정이 GUI 패키지와 환경별 연결을 추가한다.

일반 모듈은 Home Manager의 표준 `config`, `lib`, `pkgs`를 사용한다. Appearance·외부
JMAP 메일 플러그인·T3 Desktop·Grok Bot·Luciole·Niri·`niriWindowRules`는 persona의 제한된 Home 인자로 전달된다. 같은 파일 이름의
공통화나 일괄 variant 생성, 전역 입력 주입, 자동 discovery는 하지 않는다.

이 배치는 앱 구현을 찾는 비용을 줄이고, 적용 대상은 manifest에서 확인하는 탐색을
남긴다. 선택·범위·외부 계약을 제공하는 전달 계층은 유효하다. NixOS 정책과 Niri
세션 바인딩·환경을 함께 소유하는 `browser-vault`·`onepassword`·`input-method`는
role에, Orion의 서비스·데이터 소유권은 host에 남긴다. 단순 설치 선택은 해당
manifest에 직접 적는다.

모양 맞추기를 위해 작은 단일 파일(예: `apps/btop.nix`)을 `base`/`desktop` 폴더로
쪼개지 않으며, `ghostty.nix`의 1Password 환경변수처럼 옮겨 봐야 결합 방향만 뒤집히는
2줄 중복이나 변경 빈도가 극히 낮은 값(`appearance` 이름과 패키지 분리)은 억지로
추상화하지 않는다. 대신 반드시 함께 변해야 하는 내부 프로토콜(예: `desktop/theme/default.nix`)만
한 소유자로 모은다.

선언 파일에서 설정의 책임을 찾고, [구성 조회](../docs/inspection.md)에서 합쳐진 설정을 확인한다.
사용자 설정·로그인 프로필·서비스 상태는 기존 경로를 사용한다.
