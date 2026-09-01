# ADR 0006: Noctalia 정책을 매 시작 시 수렴시키고 community 실패를 격리한다

- 상태: Superseded by [ADR 0017](0017-separate-noctalia-liveness-from-theme-maintenance.md)
- 날짜: 2026-08-13

활성 launcher가 더 이상 존재하지 않는 store source의 sanitizer를 참조해
Noctalia 자체가 시작되지 않는 장애가 관찰되었다. Mutable UI state를 시작 전에
강제로 수렴시키는 것보다 shell liveness와 best-effort theme 보조 작업을 분리하기로
했다. 현재 결정은 [ADR 0017](0017-separate-noctalia-liveness-from-theme-maintenance.md)이
대체하며, 아래 내용은 당시의 집행·retry 판단을 보존한 역사 기록이다.

## 맥락

[ADR 0005](0005-use-reviewed-noctalia-community-theme-inventory.md)는 Nix를 selected-ID inventory와 consumer selector의 조합 권위로 정했지만, 기존 launcher는 mutable override를 marker가 없을 때 한 번만 제거했다. Noctalia Templates UI는 이후에도 `settings.toml`에 더 높은 우선순위의 `theme.templates`를 기록할 수 있었다. 또한 최초 community fetch 보강은 선택한 8개 cache가 모두 완전해야 한 번 적용하여, 한 ID의 network 또는 cache 실패가 나머지 current ID를 위한 retry scheduling까지 막았다.

## 결정

- Niri가 관리하는 정상 Noctalia 시작 직전에 mutable `settings.toml`을 수렴시킨다. transformer는 `theme.templates` 전체와 Nix가 소유하는 `lockscreen.enabled`, `lockscreen.lock_before_suspend`, `lockscreen.fingerprint`만 제거한다. 다른 UI 상태는 보존한다. PATH의 raw executable 직접 실행은 이 경계를 우회하는 비지원 경로다.
- 입력은 regular non-symlink file만 허용한다. parse와 Noctalia validation을 통과한 same-directory staging file만 mode를 보존해 atomic rename하며, 내용이 같으면 쓰지 않는다. 실패하면 정책을 우회한 Noctalia를 시작하지 않는다.
- upstream에 managed-key 기능이 없으므로 실행 중 Templates UI가 만든 override를 상시 watcher로 경쟁해서 지우지 않는다. 현재 process 안의 일시 drift는 허용된 열화 상태이고 Doctor가 `FAIL`로 관찰한다. 다음 Niri-managed 시작 경계에서 Nix 정책으로 수렴한다.
- community cache는 ID별로 current 여부와 catalog row에서 파생한 content generation을 판정한다. 기존 cache가 즉시 current여도 90초 전체 관찰창을 유지하고, 준비된 ID-generation frontier가 늘 때마다 forced apply request를 보내므로 같은 ID의 비동기 remote 갱신도 과거 완료로 오인하지 않는다. 한 ID의 fetch 준비 실패가 다른 current ID의 request scheduling을 막지 않으며 관찰창 종료는 desktop 시작을 막지 않는다.
- apply IPC 성공은 queue 접수 증거뿐이다. 마지막 local user template은 mode·대표 palette·active inspector hash와 receipt 시점 cache frontier를 atomic publish한다. Retry는 request 시작과 receipt 시점 양쪽에 있던 동일 generation만 local retry set에서 완료 처리한다. 중간에 새로 current가 된 generation은 다음 request를 요구한다. 전체 current frontier에 request scheduling과 later terminal observation이 생기면 active inspector, exact receipt hash와 frontier를 별도 status로 atomic publish한다. 이후 같은 frontier의 정상 palette receipt는 status의 receipt hash도 atomic 갱신하지만, frontier가 바뀌면 status를 그대로 둔다. Upstream이 request identifier를 노출하지 않아 later receipt가 pre-existing worker에서 왔을 수 있으므로 Doctor는 exact queue correlation을 항상 `UNPROVEN`으로 둔다. Status는 current palette나 개별 성공 증거도 아니다.
- pinned Noctalia는 ID별 apply를 제공하지 않는다. Frontier는 request를 보낼 시점의 scheduling evidence이지 실행 범위가 아니다. Global apply는 current가 아닌 stale-but-runnable cache까지 포함해 선택된 manifest 전체를 시도하므로 hook의 멱등성이 전제다. Hook은 순차 실행되고 timeout도 없어 오래 멈춘 hook은 뒤 projection과 terminal receipt를 함께 지연시킬 수 있다. 실패 격리는 fetch readiness 관찰에 한정되며, cache currentness, 생성 산출물과 selector는 Doctor가 별도로 관찰하고 실제 palette 소비와 hot reload는 Neumann, Torvalds 또는 Turing 통합 검증으로 남긴다.

## 배제한 대안

- Home Manager activation에서만 정리하면 activation 뒤 UI drift와 다음 시작 사이를 닫지 못한다.
- `settings.toml` 전체를 store-backed 또는 read-only로 만들면 wallpaper, palette, layout 등 Noctalia가 정당하게 소유하는 상태까지 막는다.
- systemd path watcher는 Noctalia의 atomic writer와 경쟁하고 feedback loop와 새 daemon 수명 주기를 만든다.
- Noctalia를 fork해 UI를 숨기거나 key write를 거부하면 즉시 불변식은 강하지만 upstream 추적 비용이 현재 위험보다 크다.

## 열화와 복구

- 실행 중 UI override는 재시작 전까지 effective policy를 바꿀 수 있다. Doctor로 확인하고 Noctalia를 재시작하면 launcher가 수렴시킨다.
- 일부 community ID가 current하지 않으면 해당 소비자는 이전·기본·부분 theme일 수 있다. 다른 current ID를 위한 request는 계속 scheduling하지만 global batch의 stale manifest나 장시간 hook이 뒤 작업을 지연시킬 수 있다. cache를 조사하거나 해당 ID를 inventory에서 제거한 뒤 rebuild한다.
- request 접수 뒤 receipt가 갱신되지 않거나 완료 status가 현재 inspector·receipt hash·frontier와 다르면 Doctor의 cache·receipt·projection·selector 증거로 관찰 가능한 가장 앞 구간을 좁힌다. Historical receipt나 status는 `UNPROVEN`이며, status가 맞아도 current palette와의 정확한 상관관계는 미증명이다. 자동 retry가 최초 원인을 완전히 보존한다고 주장하지 않는다.

## 증거와 재검토

- Flake fixture는 forbidden subtree만 제거됨, 보존 키 유지, idempotence와 invalid input 거부를 검사한다. 구성 check는 reconciled launcher wiring, 정확 inventory, 소비자·실제 Home file target writer·선행도구와 terminal receipt publish wiring을 검사한다.
- Doctor는 forbidden override, 활성 세대 inspector의 ID별 catalog/cache byte currentness, worker terminal receipt, request scheduling과 later terminal observation을 묶은 retry status, 산출물의 대표 구조 marker와 selector를 읽기 전용으로 검사한다. Exact request correlation은 `UNPROVEN`이다. Receipt palette와 Vesktop/Zed leaf의 대표 색도 대조하지만 current Noctalia palette, 개별 hook 성공 또는 consumer refresh를 증명하지 않고, 대표 marker는 전체 산출물 완전성이나 실행 중 앱의 시각적 반영을 증명하지 않는다.
- upstream이 managed/read-only key를 제공하면 launcher reconciliation을 그 기능으로 대체한다. clean-profile download 뒤 강제 IPC 없이 확실히 render된다는 통합 증거가 생기면 90초 retry를 제거한다.
