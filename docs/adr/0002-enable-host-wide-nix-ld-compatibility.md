# ADR 0002: 호스트 전체 nix-ld 호환 경계를 명시적으로 채택한다

- 상태: Accepted
- 날짜: 2026-08-13

## 맥락

Zed marketplace extension이 내려받는 일반 Linux 동적 바이너리는 전통적 FHS loader를 기대할 수 있다. Neumann, Torvalds, Turing의 local Zed와 Orion의 Zed Remote 실행 경계에서 이 호환 경로가 필요하다. 이는 사용자 Home 편의가 아니라 호스트 ABI 정책이다.

## 결정

- `profiles/nix-ld.nix`가 `programs.nix-ld.enable`을 소유한다.
- Neumann, Orion, Torvalds, Turing manifest가 이 profile을 각각 명시적으로 import한다. user capsule이 암묵적으로 호스트 ABI를 바꾸지 않는다.
- Nixpkgs package나 project dev shell을 안정된 도구의 기본 provider로 유지하고, nix-ld는 신뢰하는 editor-managed 바이너리의 호환 fallback으로만 사용한다.
- nix-ld는 바이너리의 신뢰성을 검증하거나 sandbox하지 않는다. 활성화된 호스트의 모든 local user에게 호환 표면을 연다.

## 결과와 검증

네 호스트의 ABI 정책이 선택 지점에 보이는 대신, 기본 NixOS보다 넓은 실행 표면을 감수한다. 네 호스트 평가·build 후 local·remote editor extension의 실제 provider 경로를 새 세션에서 확인한다. 이 ADR은 그 runtime 검증이 이미 완료되었다고 주장하지 않는다.

## 재검토 trigger

editor extension이 Nix package로 대체되어 호환 경로가 필요 없어지거나, 비신뢰 소비자가 nix-ld에 의존하거나, 추가 library 목록과 예외가 반복되면 profile의 제거·축소·명시적 package 전환을 재판정한다.
