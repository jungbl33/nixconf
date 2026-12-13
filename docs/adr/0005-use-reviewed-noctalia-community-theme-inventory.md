# ADR 0005: 검토된 Noctalia community inventory를 runtime projection으로 적용한다

- 상태: Accepted
- 날짜: 2026-08-13
- 수명 주기·실패 격리 보완: [ADR 0017](0017-separate-noctalia-liveness-from-theme-maintenance.md) (이후 pinned package user template 목록에는 `home/apps/luciole.nix`의 `nix_luciole`과 `home/desktop/toolkits.nix`의 동기 `nix_gtk_apply`가 추가됨)
- **2026-12-13 현행 반영:** 아래 본문의 JSON receipt, bootstrap status, store-backed MD5 cache inspector(`community-cache-ready.py`), Doctor 16개 포맷 파서(`theme-formats.nu`·`theme-pipeline.nu`)는 유지비 대비 효용 검토 결과 퇴역·제거했다. 현재는 `nix_gtk_apply`(`hook_async = false`) + Noctalia 기본 `sync_color_scheme`, 경량 콜드캐시 `apply-noctalia-community-themes` 워커(Bat/Fastfetch 초기 루트 + `template.toml` 관찰 시 `templates-apply`), Doctor의 경량 테마 상태 확인만 유지한다.

## 맥락

Neumann, Torvalds 또는 Turing의 palette가 바뀔 때 설치된 앱도 사람의 재설정 없이 따라와야 한다. Noctalia 5 community template는 이 결과를 제공하지만, 항목마다 출력 경로·필수 도구·root config 변경·shell hook이 다르고 catalog와 내용은 Nix 평가 이후에도 갱신된다. 특히 Discord Midnight는 생성된 CSS 안에서 외부 stylesheet를 다시 import한다.

## 결정

- Nix의 selected-ID inventory와 소비자 selector는 검토된 declarative default다. 선택된 ID 내부의 runtime 갱신 manifest·출력·hook topology는 신뢰한 community upstream의 권위이고, Noctalia는 palette·mode, cache, 생성 leaf와 hook 실행의 수명 주기 소유자다. 따라서 같은 ID의 topology 변경은 local pinning 전에는 사전 Nix 검토 없이 들어올 수 있다. Noctalia UI가 `settings.toml`에 기록한 selection은 effective local choice로 이 default보다 우선할 수 있으며, 별도 startup sanitizer로 되돌리지 않는다.
- community inventory는 정확히 `bat`, `discord`, `fastfetch`, `lazygit`, `obsidian`, `yazi`, `zed`, `zen-browser`다. 각각 Bat, Vesktop, Fastfetch, Lazygit, Obsidian, Yazi, Zed, Zen Browser라는 실제 소비자와 연결된다.
- Noctalia에는 wildcard가 없고, catalog 전체 자동 발견도 만들지 않는다. 새 ID의 자동 채택은 새 출력 경로와 user 권한 hook까지 묵시적으로 승인한다. 설치되지 않은 앱에 상태를 만들 수 있고, Steam처럼 별도 Material Theme가 필요하거나 현재 icon 권위와 충돌하는 항목도 있으므로 ID 추가는 root 소유권·선행조건·효력 시점·복구를 검토한 변경이어야 한다. 선택된 8개 ID의 upstream 내용 갱신만 자동으로 받는다.
- pinned package의 Btop, Ghostty, GTK, Helix, Niri, Qt, Starship user template는 기존의 제한된 projection과 reload 계약을 유지한다. 같은 Vesktop output을 쓰던 local CSS와 Stylix Vesktop target은 제거하고, Discord community template의 `noctalia.theme.css` 하나만 Vencord에서 선택한다. 이 workstation role은 Neumann, Torvalds, Turing이 공유한다.

## Runtime 쓰기 경계와 효력

Noctalia cache는 `$XDG_STATE_HOME/noctalia/community-templates`에, 생성물과 hook 변경은 다음 runtime 영역에 남는다.

| ID | runtime-owned 영역 | 소비 효력 |
|---|---|---|
| `bat` | Bat theme leaf와 mutable `bat/config`의 theme selector; 별도 theme worker도 같은 root의 Ghostty syntax mapping을 합의된 별도 line으로 유지 | 다음 실행과 `bat cache --build` |
| `discord` | Vesktop theme leaf; upstream manifest가 다른 Discord client용 비선택 leaf도 만들 수 있음 | Vencord의 CSS 감시, 실제 live 반영은 runtime 증거 필요 |
| `fastfetch` | theme leaf와 strict-JSON `fastfetch/config.jsonc`의 `logo`·`display` | 다음 실행 |
| `lazygit` | theme leaf와 mutable `lazygit/config.yml`의 `gui.theme`; Home Manager의 빈 config entry는 비활성 | 다음 실행 |
| `obsidian` | 발견한 각 vault의 snippet leaf와 `appearance.json.enabledCssSnippets` | 생성·선택 뒤 앱 reload 여부는 별도 runtime 사실 |
| `yazi` | flavor leaves와 mutable `yazi/theme.toml`의 `flavor` section | 다음 실행 또는 앱 reload |
| `zed` | theme leaf; Nix가 mutable Zed settings의 dark/light selector key를 activation 때 재주장 | Zed 감시의 실제 live 반영은 runtime 증거 필요 |
| `zen-browser` | Noctalia cache CSS와 발견한 profile의 import line 및 두 preference line | 다음 browser start |

여기서 runtime-owned root는 앱의 나머지 설정까지 Noctalia가 의미 권위를 가진다는 뜻이 아니다. Obsidian·Zen처럼 앱 또는 사용자가 함께 쓰는 문서에서는 hook이 명시된 field나 line만 병합한다. Home Manager는 같은 leaf나 field를 동시에 생성하지 않는다.

## 최초 fetch 제한 우회와 열화

Pinned Noctalia 5.0은 clean cache에서 최초 palette render가 community download보다 먼저 일어나고, download-ready callback의 같은 palette request가 deduplicate될 수 있다. Shell과 병렬로 시작하는 별도 `apply-noctalia-community-themes` worker는 Bat·Fastfetch의 필요한 mutable root를 없을 때만 초기화하고, 이미 current인 cache가 즉시 성공해도 90초 전체 관찰창 동안 cache currentness를 ID와 catalog-content generation별로 다시 판정해 준비된 frontier가 늘 때마다 `templates-apply`를 강제한다. 한 ID의 fetch 준비 실패가 다른 current ID의 request scheduling이나 Noctalia liveness를 막지는 않지만, frontier는 실행 대상 filter가 아니고 pinned Noctalia의 전역 batch는 render·hook 실패를 ID별로 격리하지 않는다.

같은 theme worker는 제거된 local Vesktop template의 고유 description marker가 있는 기존 `noctalia.theme.css`만 삭제하도록 도입되었으나, 이 일회성 이행 정리는 2026-11-25 퇴역·제거되었다([ADR 0017](0017-separate-noctalia-liveness-from-theme-maintenance.md) 참고). community Midnight marker가 있거나 다른 CSS인 파일은 건드리지 않는다.

Timeout, network 실패, hook 실패는 desktop session을 막지 않는다. 유효한 이전 cache와 출력은 계속 쓸 수 있지만 일부 앱은 이전·기본·부분 theme인 열화 상태가 된다. Retry는 queue 접수와 마지막 local receipt 갱신을 구분한다. Receipt는 user-template 끝에서 active inspector hash와 그 시점의 current cache frontier를 기록한다. Retry는 request 시작과 receipt 양쪽에 있던 generation만 local retry set에서 완료 처리하고, 전체 current frontier에 request scheduling과 later terminal observation이 생기면 receipt hash까지 묶은 별도 status를 atomic publish한다. Upstream이 per-request queue identifier를 노출하지 않아 pre-existing worker의 receipt일 수 있지만, Doctor는 게시된 status가 활성 inspector·receipt·현재 cache frontier와 일치하면 이 한계를 병기한 `PASS`로 보고하고, 셋 중 하나라도 달라지면 `UNPROVEN`으로 되돌린다. 이 status는 current Noctalia palette, 각 community hook과 실행 중 소비자의 성공도 보장하지 않는다.

## 신뢰 경계와 복구

[Noctalia community templates](https://github.com/noctalia-dev/community-templates)는 runtime에 갱신되며 manifest와 hook은 로그인 사용자 권한으로 실행된다. 선택된 동일 ID가 새 output root나 hook command를 추가하는 변경도 local pinning 전에는 자동으로 수용된다. HTTPS와 catalog md5는 전송 일관성에는 도움이 되지만 Nix content pin이나 독립 signature가 아니고, 같은 원격 공급자가 catalog와 digest를 함께 통제한다. Discord Midnight leaf는 [Midnight Discord](https://github.com/refact0r/midnight-discord)의 원격 CSS를 import하므로 그 endpoint가 없으면 Vesktop이 부분 theme으로 열화하고, 그 endpoint의 변경은 Nix·Noctalia cache 검토 밖에서 UI에 들어온다.

의심스러운 갱신에는 먼저 fetch를 중단하고 영향을 받은 community ID와 그 selector를 함께 Nix inventory에서 제거한 뒤 rebuild하고 소비자를 재시작한다. 생성 leaf, community cache, vault/profile/root mutation은 ID 제거 또는 Nix generation rollback으로 자동 삭제되지 않는다. 소비자를 종료한 상태에서 위 표의 해당 runtime artifact를 검사·제거하고 앱 소유 문서는 백업이나 앱의 정상 설정으로 복원한다. 따라서 이 선택은 자동 업데이트 편의와 교환해 user-home 범위의 공급망 및 수동 복구 비용을 감수한다.

## 증거와 한계

Flake check는 정확한 default inventory, 설치 소비자, selector, runtime 선행도구와 Home Manager writer 비활성을 검증한다. Doctor는 declared default, 활성 Home Manager generation이 투영한 store-backed inspector를 통한 ID별 catalog/cache byte currentness, terminal receipt와 completed bootstrap status, 대표 구조 marker와 관찰 가능한 selector를 읽기 전용으로 확인한다. UI overlay가 effective selection을 바꾼 사실 자체는 failure가 아니다. Receipt 색과 Vesktop/Zed leaf의 대표 색 일치도 검사하지만, 이 증거는 현재 Noctalia palette, network fetch의 신뢰성, remote CSS의 현재 내용, 개별 hook 성공이나 모든 부작용, 전체 생성물 완전성, 실행 중 앱의 hot reload, 시각적 정확성 또는 장기 안정성을 증명하지 않는다. Catalog와 MD5는 같은 upstream이 제공하므로 byte 일치는 signature나 독립적인 content pin도 아니다. Clean Neumann, Torvalds 또는 Turing Niri session에서 최초 fetch를 거친 뒤 palette를 바꾸고 각 실행 중 소비자와 재시작 소비자를 확인해야 종단 결과가 증명된다.

## 재검토 trigger

- pinned Noctalia가 clean-profile 최초 sync 뒤 별도 IPC 없이 community template를 확실히 render한다는 통합 증거가 생기면 90초 cache polling과 forced apply를 제거한다. Bat mapping과 Fastfetch root initializer는 각 upstream hook이 그 전제를 직접 안전하게 소유한 뒤에만 함께 제거한다.
- hook이 선언 범위 밖을 반복해서 변경하거나, 공급망·복구 비용이 자동 갱신 가치보다 커지거나, signature·content pin·transactional rollback이 제공되면 inventory별 pinning 또는 local template로 전환한다.
- 앱 추가·제거, community manifest의 output/hook/prerequisite 변경, live reload 실패가 관찰되면 해당 ID의 채택과 효력 계약을 다시 검토한다.
