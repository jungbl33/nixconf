# ADR 0004: Orion의 Obsidian Sync를 수동 tmux 수명 주기로 운영한다

- 상태: Superseded by ADR 0008
- 날짜: 2026-08-13

무인 boot·crash 복구 요구가 생겨 이 결정의 재검토 trigger가 충족되었다.
현재 결정은 [ADR 0008](0008-run-secondbrain-sync-as-an-orion-user-service.md)이
대체한다. 아래 내용은 이전 수명 주기의 기록으로 보존한다.

## 맥락

Orion의 Obsidian Headless CLI는 npm을 통해 설치되고 account, credential, vault 설정을 사용자의 mutable 상태로 유지한다. SSH 연결 종료가 지속 sync를 종료하지 않게 할 필요는 있지만, 재부팅·process crash까지 무인 복구해야 한다는 요구는 아직 없다.

## 결정

- Orion Home은 Node.js, `~/.local/bin` PATH와 logout-persistent tmux socket 정책을 소유한다. 공유 Home은 tmux package·key binding과 `a` alias를 소유한다.
- npm package, Obsidian login, credential과 vault 상태는 Jungblee가 관리하는 mutable operator state다. root로 설치하거나 실행하지 않는다.
- `ob sync-setup --vault <remote> --path <absolute-local-path>`로 remote vault와 local path의 관계를 먼저 설정한다. 암호는 명령행이나 저장소에 기록하지 않고 대화형 prompt로 입력한다.
- `a`로 `main` tmux session을 생성·재접속하고 그 안에서 `ob sync --path <absolute-local-path> --continuous`를 실행한다. 현재 디렉터리에 의미를 맡기지 않으며, 이 경계는 SSH logout 지속성만 보장한다.
- 호스트 reboot, tmux server 종료, continuous sync crash 후 자동 재시작은 보장하지 않는 허용된 열화 상태다. 현재는 systemd user service를 추가하지 않는다.
- doctor는 provider, mutable setup, forwarded agent, tmux session과 sync 징후를 읽기 전용으로 관찰하고 생성·login·restart를 수행하지 않는다. 관찰할 수 없는 mutable 구간은 성공이 아니라 `UNPROVEN`으로 보고한다.

## 복구와 검증

처음에는 `npm install --global --prefix ~/.local obsidian-headless`, `ob login`, `ob sync-list-remote`, `ob sync-setup --vault <remote> --path <absolute-local-path>` 순서로 mutable setup을 완료한다. reboot나 crash 후에는 SSH로 재접속하고 `a`, `ob sync --path <absolute-local-path> --continuous`를 순서대로 실행한다. doctor를 실제 Orion SSH session에서 다시 실행해 상태를 확인한다. 이 ADR은 reboot·crash 복구 실험이 이미 완료되었다고 주장하지 않는다.

## 재검토 trigger

무인 복구가 요구되거나, reboot·crash 후 sync 누락이 반복되거나, 장애 허용 시간이 명시되거나, 여러 vault가 독립 수명 주기를 필요로 하면 credential 경계와 restart policy를 명시한 systemd user service로 승격한다.
