# Architecture Decision Records

이 디렉터리는 `nixconf`의 현재 아키텍처 결정을 누적한다. 새 ADR은 기존 기록을 삭제하지 않고 후속 ADR로 대체하며, 상태·근거·감수한 비용·검증·재검토 trigger를 남긴다.

## Accepted

1. [명시적 조합과 Jungblee workstation role](0001-use-explicit-jungblee-workstation-role.md)
2. [호스트 전체 nix-ld 호환 경계](0002-enable-host-wide-nix-ld-compatibility.md)
3. [키 범위와 시간으로 Zed 설정 권위 분리](0003-split-zed-settings-authority-by-key-and-time.md)
5. [검토된 Noctalia community inventory와 runtime projection](0005-use-reviewed-noctalia-community-theme-inventory.md)
7. [T3를 목표 오케스트레이터로 채택하되 canonical 활성화를 잠근다](0007-adopt-t3-as-the-target-orchestrator-behind-an-activation-gate.md)
9. [T3 conversation runtime과 repository 작업의 단계적 분리](0009-separate-t3-conversation-runtime-from-repository-work.md) — SecondBrain/Conversation 워크스페이스 결합은 2026-12-13 퇴역, 저장소 checkpoint/revert 경계는 유지
10. [Orion T3 loopback 제한 운영의 즉시 활성화](0010-activate-the-orion-t3-loopback-rollout.md) — ingress·프로세스 소유권은 ADR 0021이 보완
16. [toolkit 구조와 Noctalia 동적 palette 권위 분리](0016-separate-toolkit-structure-from-noctalia-palette.md)
17. [Noctalia liveness와 theme 보조 작업 분리](0017-separate-noctalia-liveness-from-theme-maintenance.md)
20. [기능별 Nix 구성 배치](0020-trial-feature-local-configuration.md)
21. [Orion T3는 Connect와 SSH를 사용한다](0021-use-connect-and-ssh-for-orion-t3.md)
22. [Ritchie RDP를 FFmpeg·UDP 기반 SDL3 FreeRDP로 되돌리고 Remmina를 제거한다](0022-return-to-sdl3-freerdp-with-ffmpeg-and-udp-for-ritchie.md)

## Retired

8. [Orion의 SecondBrain Sync user service](0008-run-secondbrain-sync-as-an-orion-user-service.md) — 2026-12-13 퇴역 (Orion SecondBrain 연동·Obsidian Sync 서비스 제거)
14. [T3 활동 선행 수집과 별도 주간 비서 합성](0014-capture-t3-activity-before-weekly-secretary-synthesis.md) — 2026-12-13 퇴역 (SecondBrain 활동 수집·주간 비서 제거)
15. [cached T3와 read-only event sidecar의 운영 경계 분리](0015-preserve-t3-cache-with-a-read-only-event-sidecar.md) — 2026-12-13 퇴역 (ADR 0014와 함께 제거)
18. [Torvalds desktop matrix의 boot specialisation 격리](0018-isolate-torvalds-desktop-matrix-in-a-boot-specialisation.md) — 2026-11-25 퇴역 (Torvalds는 Niri + Noctalia 단독 운영)
19. [Hyprland native scrolling으로 독립적인 matrix workflow 구성](0019-approximate-niri-ux-with-hyprland-native-scrolling.md) — 2026-11-25 퇴역 (ADR 0018과 함께 제거)

## Superseded

4. [Orion의 tmux 기반 Obsidian Sync 수명 주기](0004-run-obsidian-sync-manually-in-tmux.md) — ADR 0008이 대체
6. [Noctalia 시작 시 정책 수렴과 community 실패 격리](0006-reconcile-noctalia-policy-at-launch.md) — ADR 0017이 대체
11. [Orion T3의 owner 전용 tailnet ingress](0011-adopt-tailnet-ingress-for-orion-t3.md) — ADR 0021이 대체
12. [Ritchie에 SDL3 기반 private tailnet RDP를 채택](0012-adopt-private-tailnet-rdp-for-ritchie.md) — ADR 0013이 대체
13. [Ritchie RDP에 Remmina와 FreeRDP 3을 채택](0013-adopt-remmina-over-freerdp-for-ritchie.md) — ADR 0022가 대체
