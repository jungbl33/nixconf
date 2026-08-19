# ADR 0001: 명시적 조합과 Jungblee workstation role을 사용한다

- 상태: Accepted
- 날짜: 2026-08-13

## 맥락

저장소는 세 호스트와 한 사용자를 운영한다. Torvalds와 Turing의 Niri·Noctalia·Stylix 시스템 조각, Home Manager 세션·테마·앱·개발 환경, Zen–1Password 신뢰 관계, SSH signer와 Orion 접속 정책은 현재 Jungblee의 개인 workstation 결과로서 함께 채택되고 검증된다.

## 결정

- `hosts/<name>/default.nix`가 hardware, role, host-local capability와 예외를 명시적으로 선택한다. 파일 스캔과 암묵적 discovery는 사용하지 않는다.
- `roles/jungblee-workstation/`은 일반 workstation 추상화가 아니라 현재 persona의 정확한 그래픽 환경을 조립하는 public role이다. NixOS 그래픽 통합과 Home session의 쌍은 원자적이며, 내부 Home 모듈은 persona의 명시적 선택이다.
- fingerprint는 Torvalds에만 남긴다. GX701GX의 GPU, 디스크, CPU와 같은 물리 사실은 Turing manifest에 남긴다.
- Torvalds와 Turing이 실제로 동일하게 선택하는 `gaming`, `memory`, `power`, `package-search` 정책은 `profiles/workstation/`의 중립적인 명시적 모듈이 소유한다. 두 host manifest가 이를 선택하고 Orion은 선택하지 않는다. Turing은 Torvalds host 파일을 import하지 않는다.
- 한 사용자와 한 persona를 위한 generic option, host DSL, user registry를 만들지 않는다.
- `profiles/baseline.nix`는 세 호스트가 실제로 공유하는 최소 운영 정책으로 유지한다. 현재 차이가 없는 base/tool profile로 미리 나누지 않는다.

## 결과와 검증

호스트의 선택 차이는 manifest에 남고, role 내부의 필수 조립은 호출자에게 누출되지 않는다. workstation 정책은 두 실제 consumer가 동일한 결과를 받아야 하므로 중립 profile 하나가 권위를 가진다. 대신 role은 지금의 persona 전체에 결합되며 부분 재사용을 약속하지 않는다. Orion·Torvalds·Turing 평가와 build, role 관계의 부정 assertion fixture로 조립 계약을 검증한다.

## 재검토 trigger

두 번째 personal workstation인 Turing이 추가되었으므로 우선 이 role을 그대로 재사용한다. 둘의 필수 결과나 변경 원인이 다르다는 증거가 생기면 그때 안정된 차이만 더 좁은 role·capability·option으로 추출한다.
