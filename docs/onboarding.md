# 새 머신 온보딩과 복구 절차

새 호스트를 설치하거나 재구성한 뒤, 선언형 NixOS 스위치만으로 복구되지 않는 단계를 시간 순서대로 마치는 체크리스트다. 각 호스트의 CLI 커맨드 목록·플래그·후속 명령은 `host-setup`과 `host-setup <name> --help`가 소유하며, 아키텍처와 일상 운영 상세는 [README](../README.md), [t3-operations.md](t3-operations.md), [orion-grok-bot.md](orion-grok-bot.md)가 소유한다.

## 1. 설치와 첫 전환 (공통)

1. **새 머신 설치**: 대상 디스크를 마운트하고 호스트별 하드웨어 구성을 확인한 뒤 설치 미디어에서 `sudo ./install <host>` (`orion`, `neumann`, `torvalds`, `turing`)를 실행한다.
2. **기존 머신 전환**: `~/nixconf`에서 `nh os switch`를 실행한다. 커널이나 NVIDIA 드라이버가 갱신된 경우 재부팅한 뒤 다음 단계로 넘어간다.
3. **체크아웃 규약**: 모든 호스트의 표준 저장소 경로는 `~/nixconf`이며, `.jj`/`.git` 소유권이 깨지지 않도록 `sudo jj`나 `sudo git`은 실행하지 않는다.

## 2. CLI 온보딩 (`host-setup`, 공통)

첫 로그인 뒤 `host-setup`으로 현재 호스트에 활성화된 CLI 설정·복구 커맨드만 모아 보고 실행한다(활성화된 `exp/*` 토픽 커맨드도 `$PATH`를 통해 자동 표시된다).

```nu
host-setup                 # 현재 호스트에 활성화된 host-setup-* 목록 확인
host-setup status          # 현재 호스트의 모든 host-setup-* --status 일괄 점검
host-setup <name> --status # 개별 적용 상태 점검
host-setup <name>          # 멱등 실행 또는 대화형 안내·검증
host-setup <name> --help   # 옵션 및 CLI 이후 수동 후속 단계 확인
```

공통으로 `host-setup tailscale`, `host-setup onepassword`, `host-setup ai` (`codex`, `claude`, `agy`), `host-setup gh`, `host-setup grok-bot`이 제공되며, 워크스테이션에는 `host-setup gui-apps`가 추가된다. 활성화된 `exp/*` 토픽(`host-setup age-key`, `host-setup aven`, `host-setup fastmail`, `host-setup t3-connect`, `host-setup t3-link` 등)도 같은 목록에 포함된다.

## 3. 워크스테이션 공통 설정 (`neumann`, `torvalds`, `turing`)

GUI 상태와 외부 계정 연결은 각 `host-setup-*` 래퍼가 앱 실행·안내·상태 검증을 맡고, 앱 내부 UI 토글만 남는 항목을 순서대로 마친다.

- **1Password 데스크톱** (`host-setup onepassword`, [README](../README.md#1password-desktop-cli-and-ssh-integration)):
  1. `host-setup onepassword`를 실행해 앱이 열려 있지 않으면 띄우고 안내에 따라 설정한다(이미 연동돼 있으면 즉시 통과).
  2. **Settings → Security**에서 **Unlock using system authentication**을 켠다.
  3. **Settings → Developer**에서 **Integrate with 1Password CLI**와 **Use the SSH Agent**를 켠다.
  4. 앱 자체의 **Start at login**은 끈 상태로 둔다(Niri가 시작 소유).
  5. 엔터를 누르면 `~/.1password/agent.sock`, JJ 서명 키, `/run/wrappers/bin/op` 연동을 한 번에 검증한다.
- **AI CLI & GitHub CLI**: `host-setup ai`(Codex · Claude Code · Antigravity CLI)와 `host-setup gh`로 로그인 상태를 확인하고 빠진 CLI 로그인을 마친다.
- **Grok Bot** (`host-setup grok-bot`, [README](../README.md#grok-bot-on-workstations-and-orion)): `host-setup grok-bot`을 실행해 브라우저 인증을 마치고 `egressTunnelEnabled=false` 정책을 검증한다. 워크스테이션 앱에서는 트래픽 라우팅을 끈 상태로 유지한다.
- **나머지 GUI 앱 초기화 및 로그인** (`host-setup gui-apps`): `host-setup gui-apps --status`로 핵심 앱(`t3`, `zen`, `obsidian`, `fastmail`) 및 선택 앱 초기화 여부와 로그인 체크리스트를 확인하고 `host-setup gui-apps --launch`(또는 `<app>`)로 실행해 로그인한다.
  - **T3 Code 데스크톱** ([README](../README.md#workstation-desktop-clients-for-orion)): `exp/t3-operations` 활성화 시 `t3code.service`의 `t3-workstation-prepare-runtime`이 `~/.t3/userdata/desktop-settings.json`에 `localEnvironmentEnabled: false`를 자동 기록하므로(단독 `main` 구성에서만 앱의 **Settings → Environments → Local environment**를 수동으로 끈다) Orion과 동일한 **T3 Connect** 계정으로 로그인해 **Orion** 등 연결된 호스트를 선택하고, 이 워크스테이션을 T3 Connect에 노출하려면 `host-setup t3-connect`를 실행한다(T3 내부 Antigravity 인증은 T3 UI **Settings → Providers → Antigravity → Sign in**에서 별도 완료).
- **활성화된 실험 토픽(`exp/*`)**: 토픽이 조합에 포함되어 있으면 해당 CLI 커맨드(`host-setup t3-connect`, `host-setup t3-link`, `host-setup fastmail` 등)가 `host-setup` 목록에 자동으로 나타난다. CLI 이후 필요한 앱 내·외부 콘솔 단계는 `host-setup <name> --help`, [t3-operations.md](t3-operations.md), [README](../README.md)의 해당 섹션을 따른다.

## 4. 워크스테이션 호스트별 추가 항목

- **`torvalds`**:
  - BIOS **Config → Power → Sleep State**가 **Linux**로 유지되어 있는지 확인한다.
  - 최초 셋업 시 지문 리더기 펌웨어를 점검·갱신한다(`lsusb | find 06cb:00bd`, `fwupdmgr get-devices`, `sudo fwupdmgr refresh`, `sudo fwupdmgr get-updates`, `sudo fwupdmgr update`; 펌웨어 반영 시 완전 전원 종료 후 재부팅 필요). 이어서 `host-setup fingerprint`와 `host-setup fingerprint --verify`를 실행한다.
- **`neumann`**:
  - `host-setup sober` 완료 후 Sober를 실행하고 첫 화면에서 **Automatic** Roblox 설치를 유지한 채 로그인한다(런처에 표시되지 않으면 로그아웃 후 다시 로그인).
- **`turing`**: 호스트 전용 추가 수동 절차 없음.

## 5. Orion 서버 수동 설정 및 복구 (`orion`)

- **Tailscale Exit Node 승인**: `host-setup tailscale` 완료 후 Tailscale Admin Console → **Machines → `orion` → Edit route settings**에서 **Use as exit node**를 승인한다(제한 ACL 사용 시 소유자의 `autogroup:internet` 접근 허용 포함).
- **로그인 키링 해제**: 자동 해제가 미등록된 상태에서 재부팅했다면 외부 SSH 세션에서 `t3-orion-unlock-keyring`으로 기존 로그인 키링을 연다([t3-operations.md](t3-operations.md)).
- **CLI 연동 후속 확인**:
  - `host-setup obsidian-sync` 실행 중 원격 vault를 선택하고 E2EE 암호를 대화형으로 입력한다.
  - `host-setup onepassword` 후 Nushell에서 `op-login`, `api42` 동작을 확인한다.
  - T3 Connect 장애 복구가 필요할 때만 워크스테이션에서 SSH 로컬 포트 포워딩을 연 뒤 `host-setup t3-pair`로 임시 페어링 링크를 만든다([t3-operations.md](t3-operations.md)).
- **Exo 체크아웃 및 초기화** ([README](../README.md#exo-on-orion)): 새 SSH 세션에서 `systemctl --user start docker`, `docker info`, `git clone https://github.com/exoharness/exo.git ~/Projects/exo`, `cd ~/Projects/exo && bash setup.sh`를 실행한다(`--install-deps`는 넘기지 않는다).
- **Orion Grok Bot (선택: 웹 egress 라우팅 사용 시)**: 최초 적용에서 `~/.config/mimeapps.list` 충돌이 나면 기존 파일을 한 번 백업하고, `host-setup grok-bot`(또는 Xfce Chrome 콜백)으로 로그인한 뒤 앱 설정에서 **Route traffic through this computer**를 켠다([orion-grok-bot.md](orion-grok-bot.md)).

## 6. 검증 (`doctor.nu`, 공통)

모든 단계가 끝나면 새 로그인 세션에서 진단 스크립트를 실행해 선언 상태와 런타임·외부 전제가 일치하는지 확인한다.

```nu
nu scripts/doctor.nu
```

- 종료 코드 `0`: 검증 가능한 항목 모두 `PASS`.
- 종료 코드 `2`: `FAIL`은 없고 외부·가변 상태 확인이 필요한 `UNPROVEN` 항목만 남음.
- 종료 코드 `1`: `FAIL` 존재. 실패 항목에 해당하는 `host-setup <name>` 또는 위 수동 단계를 수행한 뒤 `nu scripts/doctor.nu`를 다시 실행한다.
