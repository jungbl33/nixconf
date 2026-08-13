# ADR 0005: 검토된 Noctalia community inventory를 runtime projection으로 적용한다

- 상태: Accepted
- 날짜: 2026-08-13

## 맥락

Torvalds의 palette가 바뀔 때 설치된 앱도 사람의 재설정 없이 따라와야 한다. Noctalia 5 community template는 이 결과를 제공하지만, 항목마다 출력 경로·필수 도구·root config 변경·shell hook이 다르고 catalog와 내용은 Nix 평가 이후에도 갱신된다. 특히 Discord Midnight는 생성된 CSS 안에서 외부 stylesheet를 다시 import한다.

## 결정

- Nix가 template topology와 소비자 selector의 조합 권위다. Noctalia는 palette·mode, community cache, 생성 leaf와 hook 실행의 수명 주기 소유자다. Templates UI는 두 번째 topology 권위로 사용하지 않는다.
- community inventory는 정확히 `bat`, `discord`, `fastfetch`, `lazygit`, `obsidian`, `yazi`, `zed`, `zen-browser`다. 각각 Bat, Vesktop, Fastfetch, Lazygit, Obsidian, Yazi, Zed, Zen Browser라는 실제 소비자와 연결된다.
- Noctalia에는 wildcard가 없고, catalog 전체 자동 발견도 만들지 않는다. 새 ID의 자동 채택은 새 출력 경로와 user 권한 hook까지 묵시적으로 승인한다. 설치되지 않은 앱에 상태를 만들 수 있고, Steam처럼 별도 Material Theme가 필요하거나 현재 icon 권위와 충돌하는 항목도 있으므로 ID 추가는 root 소유권·선행조건·효력 시점·복구를 검토한 변경이어야 한다. 선택된 8개 ID의 upstream 내용 갱신만 자동으로 받는다.
- pinned package의 Btop, Ghostty, GTK, Helix, Niri, Qt, Starship user template는 기존의 제한된 projection과 reload 계약을 유지한다. 같은 Vesktop output을 쓰던 local CSS와 Stylix Vesktop target은 제거하고, Discord community template의 `noctalia.theme.css` 하나만 Vencord에서 선택한다.

## Runtime 쓰기 경계와 효력

Noctalia cache는 `$XDG_STATE_HOME/noctalia/community-templates`에, 생성물과 hook 변경은 다음 runtime 영역에 남는다.

| ID | runtime-owned 영역 | 소비 효력 |
|---|---|---|
| `bat` | Bat theme leaf와 mutable `bat/config`의 theme selector; bootstrap도 같은 root의 Ghostty syntax mapping을 합의된 별도 line으로 유지 | 다음 실행과 `bat cache --build` |
| `discord` | Vesktop theme leaf; upstream manifest가 다른 Discord client용 비선택 leaf도 만들 수 있음 | Vencord의 CSS 감시, 실제 live 반영은 runtime 증거 필요 |
| `fastfetch` | theme leaf와 strict-JSON `fastfetch/config.jsonc`의 `logo`·`display` | 다음 실행 |
| `lazygit` | theme leaf와 mutable `lazygit/config.yml`의 `gui.theme`; Home Manager의 빈 config entry는 비활성 | 다음 실행 |
| `obsidian` | 발견한 각 vault의 snippet leaf와 `appearance.json.enabledCssSnippets` | 생성·선택 뒤 앱 reload 여부는 별도 runtime 사실 |
| `yazi` | flavor leaves와 mutable `yazi/theme.toml`의 `flavor` section | 다음 실행 또는 앱 reload |
| `zed` | theme leaf; Nix가 mutable Zed settings의 dark/light selector key를 activation 때 재주장 | Zed 감시의 실제 live 반영은 runtime 증거 필요 |
| `zen-browser` | Noctalia cache CSS와 발견한 profile의 import line 및 두 preference line | 다음 browser start |

여기서 runtime-owned root는 앱의 나머지 설정까지 Noctalia가 의미 권위를 가진다는 뜻이 아니다. Obsidian·Zen처럼 앱 또는 사용자가 함께 쓰는 문서에서는 hook이 명시된 field나 line만 병합한다. Home Manager는 같은 leaf나 field를 동시에 생성하지 않는다.

## 최초 fetch 제한 우회와 열화

Pinned Noctalia 5.0은 clean cache에서 최초 palette render가 community download보다 먼저 일어나고, download-ready callback의 같은 palette request가 deduplicate될 수 있다. Niri session의 제한된 bootstrap은 Bat·Fastfetch의 필요한 mutable root를 없을 때만 초기화하고, 최대 90초 동안 선택된 catalog file의 존재와 Noctalia cache metadata가 catalog md5를 기록했는지 기다린 뒤 `templates-apply`를 한 번 강제한다.

같은 bootstrap은 제거된 local Vesktop template의 고유 description marker가 있는 기존 `noctalia.theme.css`만 삭제한다. community Midnight marker가 있거나 다른 CSS인 파일은 건드리지 않는다. 이는 network 실패 때 낡은 부분 theme가 계속 선택되는 이행 상태를 제거하며, rollback한 이전 generation은 필요하면 local template를 다시 렌더할 수 있다.

Timeout, network 실패, hook 실패는 desktop session을 막지 않는다. 유효한 이전 cache와 출력은 계속 쓸 수 있지만 일부 앱은 이전·기본·부분 theme인 열화 상태가 된다. bootstrap 성공은 apply request 접수까지만 뜻하며 각 hook과 실행 중 소비자의 성공을 보장하지 않는다.

## 신뢰 경계와 복구

[Noctalia community templates](https://github.com/noctalia-dev/community-templates)는 runtime에 갱신되며 hook은 로그인 사용자 권한으로 실행된다. HTTPS와 catalog md5는 전송 일관성에는 도움이 되지만 Nix content pin이나 독립 signature가 아니고, 같은 원격 공급자가 catalog와 digest를 함께 통제한다. Discord Midnight leaf는 [Midnight Discord](https://github.com/refact0r/midnight-discord)의 원격 CSS를 import하므로 그 endpoint가 없으면 Vesktop이 부분 theme으로 열화하고, 그 endpoint의 변경은 Nix·Noctalia cache 검토 밖에서 UI에 들어온다.

의심스러운 갱신에는 먼저 fetch를 중단하고 영향을 받은 community ID와 그 selector를 함께 Nix inventory에서 제거한 뒤 rebuild하고 소비자를 재시작한다. 생성 leaf, community cache, vault/profile/root mutation은 ID 제거 또는 Nix generation rollback으로 자동 삭제되지 않는다. 소비자를 종료한 상태에서 위 표의 해당 runtime artifact를 검사·제거하고 앱 소유 문서는 백업이나 앱의 정상 설정으로 복원한다. 따라서 이 선택은 자동 업데이트 편의와 교환해 user-home 범위의 공급망 및 수동 복구 비용을 감수한다.

## 증거와 한계

Flake check는 정확한 inventory, 설치 소비자, selector, runtime 선행도구와 Home Manager writer 비활성을 검증한다. Doctor는 effective policy, cache manifest, 생성물 구조와 관찰 가능한 selector를 읽기 전용으로 확인한다. 이 증거는 network fetch의 신뢰성, remote CSS의 현재 내용, hook의 모든 부작용, 실행 중 앱의 hot reload, 시각적 정확성 또는 장기 안정성을 증명하지 않는다. Clean Torvalds Niri session에서 최초 fetch를 거친 뒤 palette를 바꾸고 각 실행 중 소비자와 재시작 소비자를 확인해야 종단 결과가 증명된다.

## 재검토 trigger

- pinned Noctalia가 clean-profile 최초 sync 뒤 별도 IPC 없이 community template를 확실히 render한다는 통합 증거가 생기면 90초 cache polling과 forced apply를 제거한다. Bat mapping과 Fastfetch root initializer는 각 upstream hook이 그 전제를 직접 안전하게 소유하거나 별도 단일-writer 경계로 옮겨진 뒤에만 함께 제거한다.
- hook이 선언 범위 밖을 반복해서 변경하거나, 공급망·복구 비용이 자동 갱신 가치보다 커지거나, signature·content pin·transactional rollback이 제공되면 inventory별 pinning 또는 local template로 전환한다.
- 앱 추가·제거, community manifest의 output/hook/prerequisite 변경, live reload 실패가 관찰되면 해당 ID의 채택과 효력 계약을 다시 검토한다.
