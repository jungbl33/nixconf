# ADR 0008: Orion의 SecondBrain Sync를 user service로 운영한다

- 상태: Retired (2026-12-13)
- 날짜: 2026-08-22

## 2026-12-13 퇴역

Orion의 SecondBrain 연동(`obsidian-sync.service`, 일간 maintenance, 활동 수집,
주간 비서 및 T3 SecondBrain MCP/Conversation 결합)은 실사용 종료에 따라
저장소에서 제거했다. 디스크의 기존 체크아웃은 Nix가 삭제하지 않는다. 아래
내용은 퇴역 전 설계 기록으로 보존한다.

## 맥락

ADR 0004는 Obsidian Headless의 continuous sync를 수동 tmux process로
운영했다. 그 결정은 SSH logout만 견디고 reboot, tmux 종료와 sync process
crash 뒤에는 operator가 직접 복구하는 열화를 허용했다. 이제 Orion의 개인
AI 환경은 사용자가 기억하지 않아도 local SecondBrain replica transport가
boot 뒤 시작되고 일반적인 process failure 뒤 복구되기를 요구한다. 따라서
ADR 0004에 기록한 systemd user service 승격 trigger가 충족되었다.

Obsidian Markdown은 task, 일정, 학습 상태, 결정과 durable knowledge의
semantic authority다. Obsidian Sync는 replica transport일 뿐 schema, conflict
의미나 backup의 권위가 아니다. npm으로 설치한 `ob`, account login, token,
remote/local vault mapping과 vault content도 사용자의 mutable state다.

## 결정

- Orion의 host-local `secondbrain-runtime.nix`가 `jungblee`의
  `obsidian-sync.service`와 user manager linger를 소유한다. 다른 host나 공유
  user capsule에는 이 lifecycle을 넣지 않는다.
- service는 root가 아니라 `jungblee` user manager에서 실행한다. Nix가 pin한
  Node.js로 mutable `~/.local/bin/ob`를 실행하며, absolute
  `/home/jungblee/Projects/SecondBrain` path와 `--continuous`를 명시한다.
- unit은 executable, vault directory와 auth token이 있을 때만 시작한다.
  token 내용, vault content와 npm package를 Nix store에 복사하지 않는다.
- service는 `default.target`에 연결하고 `Restart=always`, 15초 restart delay,
  5분 동안 5회 start limit을 둔다. 반복 실패는 무한 고속 loop가 아니라
  failed unit과 journal로 드러난다.
- 기존 tmux sync process를 자동으로 종료하거나 입양하지 않는다. 첫 switch
  전에 operator가 이전 process를 중지해야 하며, doctor는 continuous sync가
  정확히 하나이고 unit의 main PID인지 확인한다.
- Nix는 process lifecycle과 관찰 경계만 소유한다. SecondBrain의 task·일정
  판단, conversation reconciliation과 semantic audit command를 unit 안에
  복제하지 않는다. 안정된 provider-neutral command가 아직 없으므로 audit
  timer도 이번 결과에 포함하지 않는다.

## 결과와 열화 계약

- **완전 상태**: Orion boot 뒤 SSH login과 무관하게 user manager가 존재하고,
  unit 하나가 명시적 SecondBrain path의 continuous sync process 하나를
  실행한다. process가 종료되면 start limit 안에서 다시 시작한다.
- **허용 열화**: remote network나 provider가 실패해도 local vault write는
  남는다. unit 또는 login 상태의 실패는 doctor와 user journal에서 보이며,
  SSH로 직접 복구할 수 있다.
- **금지 상태**: root process, token이나 vault의 Nix-store 반입, path가 없는
  암묵적 sync, manual process와 unit의 중복 실행, sync 실행만으로 semantic
  reconciliation이나 backup 성공을 주장하는 상태다.
- **미증명 상태**: `ob sync-status`는 vault 구성 정보를 제공하지만 안정된
  last-success timestamp나 replication lag를 제공하지 않는다. 따라서 unit이
  active여도 원격 replica freshness는 `UNPROVEN`이며, 실제 reboot·crash·remote
  outage 복구도 activation 뒤 runtime exercise 전에는 미증명이다.

## 전환과 복구

첫 switch 전에 기존 tmux pane의 `ob sync`를 `Ctrl-C`로 중지하고 continuous
sync process가 남지 않았는지 확인한다. switch 뒤에는 다음 경계를 사용한다.

```nu
systemctl --user status obsidian-sync.service
journalctl --user -u obsidian-sync.service -f
systemctl --user restart obsidian-sync.service
```

start limit에 걸렸다면 원인을 고친 뒤 `systemctl --user reset-failed
obsidian-sync.service`와 restart를 실행한다. executable, login token 또는 vault
mapping이 없으면 mutable setup을 먼저 복구한다. doctor는 관찰만 하며 package
설치, login, unit restart나 remote mutation을 수행하지 않는다.

## 증거와 재검토

Nix 평가와 build는 linger, unit graph, 실행 사용자, exact command, restart
policy와 public firewall 비변경만 증명한다. activation 뒤에는 다음을 별도로
확인한다.

1. boot와 SSH logout 뒤 unit이 active인지,
2. main PID와 explicit path의 continuous process가 정확히 하나인지,
3. process kill 뒤 재시작하는지,
4. remote outage 동안 local change가 보존되고 복구 뒤 전파되는지.

여러 vault가 독립 lifecycle을 요구하거나, provider가 안정된 last-success
health interface를 제공하거나, sync와 semantic writer 사이에 별도
serialization이 필요해지면 이 결정을 재검토한다.
