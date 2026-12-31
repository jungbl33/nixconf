# 사용자 환경(Hjem) 구현과 선택

`users/jungblee/default.nix`는 계정과 공통 Hjem 연결을 소유하며
`hjem/jungblee.nix`(내부적으로 페르소나 중립 `hjem/base.nix`를 import)를 선택한다.
`roles/jungblee-workstation/default.nix`는 NixOS/Hjem의 그래픽 persona를 조합하며
`noctalia.hjemModules.default`, `luciole.hjemModules.default`, `home/workstation.nix`를
선택한다. 두 manifest의 설정은 같은 사용자 Hjem 프로필에 합쳐진다. 파일 순서는 실행 일정이
아니며, 기존 목록 병합 순서는 유지한다.

| 수정할 내용 | 위치 |
| --- | --- |
| 페르소나 중립 공통 CLI·셸·닷파일 연결 | `../hjem/base.nix` |
| jungblee 개인 CLI·SSH·서명·에이전트·Zed 동기화 | `../hjem/jungblee.nix` |
| workstation에서 사용할 GUI·연결·Obsidian 동기화 | `workstation.nix` |
| Ghostty의 패키지·설정·세션·테마 연결 | `apps/ghostty.nix` |
| Luciole 파일 매니저·Noctalia 테마·MIME·피커 창 규칙 | `apps/luciole.nix` |
| JMAP 메일(aerc)·Noctalia 알림 플러그인 설정 | `apps/mail.nix` |
| 알림 클릭 시 aerc에서 해당 메일 열기 | `apps/aerc-open-mail.py` · `apps/aerc-view-uid.patch` |
| aerc 이미지 미리보기·Ghostty 종료 처리 | `apps/aerc-inline-octet-stream-images.patch` · `apps/aerc-no-sighup-reload.patch` |
| Zed 공통 언어 설정 / 로컬 GUI·래퍼 | `apps/zed/base-settings.nix` / `apps/zed/desktop.nix` |
| Helix 순수 닷파일 원본 / 그래픽 연결 | `apps/helix/config.toml` / `apps/helix/desktop.nix` |
| Jujutsu 3층 분리(공용 기본 · 신원 · 서명) | `apps/jj-base.toml` · `apps/jj-identity.toml` · `apps/jj-signing.toml` |
| Niri의 창 규칙·단축키·키보드 배치(빌드 시 `niri validate`) | `desktop/niri.nix` |
| Noctalia shell·lockscreen·startup 순서 | `desktop/noctalia.nix` |
| 공통 theme 프로토콜·cold-cache bootstrap worker | `desktop/theme/default.nix` · `theme-runtime.py` |
| GTK·Qt endpoint / 커서·폰트·dconf 시스템 기본값 | `desktop/toolkits.nix` · `../roles/jungblee-workstation/system.nix` |
| 공통 언어 검사 / 설치 도구 | `language-policy.nix` · `../hjem/base.nix` |
| 프롬프트 문법 / 워크스테이션 동적 Starship | `prompt-policy.nix` · `apps/starship.nix` |
| 에이전트 전역 안내(Grice 격률 · `jj-workflow` · `toolbox`) | `../hjem/jungblee.nix` · `agent-reply-policy.md` |
| 공용 원격 빌더 `grimoire` SSH 별칭·온디맨드 래퍼 | `../hjem/jungblee.nix` · `grimoire-build.sh` |
| 공용 호스트 `grimoire`용 standalone Home Manager 구성 | `grimoire-standalone.nix` (및 `apps/{helix/base,zed/base,nushell,tmux}.nix`) |

Helix·Zed의 순수 설정 원본(`apps/helix/config.toml`, `apps/zed/base-settings.nix`)은
Hjem(`hjem/base.nix`·`hjem/jungblee.nix`·`apps/*/desktop.nix`), `portable-dotfiles`,
`grimoire-standalone.nix`가 같은 단일 원본을 공유한다. 워크스테이션에서는
`apps/zed/desktop.nix`가 로컬 GUI 키와 확장 목록을 `programs.zed-sync.settings`에
병합해 `zed-settings-sync.service` 하나로 조정한다.

NixOS 호스트 5대(`orion`, `torvalds`, `turing`, `neumann`, `vega`)는 모두 Home Manager와
Stylix 없이 동작한다. `home-manager` flake 입력은 외부 공용 호스트 `grimoire`용
standalone `homeConfigurations."jungblee@grimoire"`에만 남아 있다.

선언 파일에서 설정의 책임을 찾고, [구성 조회](../docs/inspection.md)에서 합쳐진 설정을 확인한다.
