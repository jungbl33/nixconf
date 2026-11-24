# 경계의 설계

소프트웨어 집약 시스템에서 변화·권한·실행·증거를 정렬하기 위한 설계 자료다. 정해진 구조를 처방하기보다, 서로 충돌하는 가치 사이에서 조건부 결론을 내리고 그 결론을 검증·수정하는 방법을 다룬다.

## 문서의 권위

- 평가된 Nix 구성과 실제 실행 상태가 현재의 기계적 사실을 결정한다.
- 이 디렉터리의 00–04 문서가 설계 방법론의 정본이다.
- [ADR](adr/README.md)은 이 저장소에 채택된 구체적 판정과 재검토 조건을 기록한다.
- 루트 [README](../README.md)는 현재 구성을 사용·검증·복구하는 운영 가이드다.
- [참고 자료](reference/README.md)는 비규범적 snapshot이며 앞의 권위들과 경쟁하지 않는다.

문서와 구현이 다르면 구현을 현재 사실로 다루고, README와 ADR의 의도가 아직 유효한지 판정한 뒤 drift를 수정한다. 이 규칙은 오래된 구현이 설계 결정을 묵시해도 된다는 뜻이 아니다.

## 문서 지도

1. [분석의 언어](00_scope_and_language.md) — 무엇을 분석 단위로 삼고 어떤 품질을 평가하는가
2. [경계의 논리](01_foundations.md) — 경계를 긋는 핵심 원리와 강한 반례
3. [판정 절차](02_decision_method.md) — 모호한 문제를 검증 가능한 결정으로 바꾸는 방법
4. [패턴 언어](03_pattern_language.md) — 판정 결과를 구조로 표현하는 선택지
5. [진화와 증거](04_evolution_and_evidence.md) — 경계를 승격·해체하고 위험에 맞게 검증하는 방법

새 구조를 설계할 때는 1→4 순서로 읽는다. 구조를 재평가하거나 증거 수준을 정할 때는 5의 감사 절차에서 시작한다.

## 프로젝트 판정과 참고

- [Architecture Decision Records](adr/README.md) — 현재 채택된 프로젝트 결정
- [비규범 참고 자료](reference/README.md) — 현재 문서군과 독립적으로 작성된 snapshot

## 운영 가이드와 실행 메모

- [새 머신 온보딩과 복구 절차](onboarding.md) — 설치 후 `host-setup`, 수동 GUI·외부 설정, `doctor.nu` 검증 순서
- [Orion T3 운영 절차](t3-operations.md) — T3 Connect, SSH 복구, 키링 해제와 재시작 절차
- [Orion T3 종료와 로그인 유지](orion-desktop-lifecycle.md) — `KillMode=mixed` 정책 근거와 검증 기준
- [Orion Grok Bot 준비 메모](orion-grok-bot.md) — Orion Grok Bot 설치 구성과 적용 후 확인 항목
- [Bootvine 부트·종료 화면](bootvine.md) — 워크스테이션 부팅/종료 콘솔 설정과 확인
- [구성 조회 (`./inspect`)](inspection.md) — `nix-inspect`로 평가된 호스트 구성을 탐색하는 방법
- [입력 갱신 절차](input-updates.md) — 별도 후보 lock으로 flake input을 검토하고 반영하는 절차
- [개인 개발 워크플로우](development-workflow.md) — `main`과 `megamerge` 토픽 운영 규칙
