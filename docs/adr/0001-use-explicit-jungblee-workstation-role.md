# ADR 0001: 명시적 조합과 Jungblee workstation role을 사용한다

- 상태: Accepted
- 날짜: 2026-08-13

## 맥락

저장소는 네 NixOS 호스트와 한 사용자를 운영한다. Neumann, Torvalds, Turing의 Niri·Noctalia·Stylix 시스템 조각, Home Manager 세션·테마·앱·개발 환경, Zen–1Password 신뢰 관계, SSH signer와 Orion 접속 정책은 현재 Jungblee의 개인 workstation 결과로서 함께 채택되고 검증된다.

## 결정

- `hosts/<name>/default.nix`가 hardware, role, host-local capability와 예외를 명시적으로 선택한다. 파일 스캔과 암묵적 discovery는 사용하지 않는다.
- `roles/jungblee-workstation/`은 일반 workstation 추상화가 아니라 현재 persona의 정확한 그래픽 환경을 조립하는 public role이다. NixOS 그래픽 통합과 Home session의 쌍은 원자적이며, 내부 Home 모듈은 persona의 명시적 선택이다.
- fingerprint는 Torvalds에만 남긴다. GX701GX의 GPU, 디스크, CPU와 같은 물리 사실은 Turing manifest에 남긴다.
- Neumann, Torvalds, Turing이 동일하게 선택하는 `gaming`, `package-search` 정책은 `profiles/workstation/`의 중립적인 명시적 모듈이 소유한다. 세 host manifest가 이를 선택하고 Orion은 선택하지 않는다. 반대로 `memory`와 `power`는 RAM·물리 swap·스토리지·펌웨어·배터리·전원 버튼이라는 독립 변화축 때문에 각 host가 소유한다. Torvalds와 Turing의 현재 선언값이 같아도 P9의 intentional duplication이며, Neumann은 확인되지 않은 laptop tuning을 채택하지 않고 발견된 물리 swap만 보존한다.
- 한 사용자와 한 persona를 위한 generic option, host DSL, user registry를 만들지 않는다.
- `profiles/baseline.nix`는 네 호스트가 실제로 공유하는 최소 운영 정책으로 유지한다. 현재 차이가 없는 base/tool profile로 미리 나누지 않는다.

## 경계 판정표

| 경계 | 적용 대상 | 주된 변화 원인·권위 | 현재 위치와 이유 |
|---|---|---|---|
| 하드웨어 사실 | 각 host | 장치 교체·재설치·펌웨어, host manifest | `hosts/<name>/hardware*`; UUID·CPU·GPU·물리 swap은 정책으로 공통화하지 않는다. |
| 그래픽 persona 결과 | Neumann·Torvalds·Turing | Jungblee의 동일한 Niri/Noctalia 결과와 그 필수 조립 | `roles/jungblee-workstation`; 세 소비자가 같은 결과 계약을 채택한다. |
| operator baseline | Neumann·Orion·Torvalds·Turing | 공통 복구·Nix 운영·서명 정책 | `profiles/baseline.nix`; host가 생략하거나 lifecycle을 달리하면 재검토한다. |
| host ABI 예외 | Neumann·Orion·Torvalds·Turing | 신뢰한 editor extension의 ABI 호환성 | `profiles/nix-ld.nix`; 적용 범위와 신뢰 경계를 명시적으로 승인한다. |
| workstation 기능 정책 | Neumann·Torvalds·Turing | 동일한 Steam/package-search 선택과 사용자 권위 | `profiles/workstation/{gaming,package-search}.nix`; network 예외는 manifest에서 선택한다. |
| 자원·전원 정책 | 각 workstation | RAM·물리 swap·스토리지·펌웨어·배터리·전원장치 | hardware fact와 필요할 때의 `memory.nix`·`power.nix`; Neumann은 물리 swap만 보존하고 두 laptop의 정책을 추정해 복사하지 않는다. |
| 생체 인증 | Torvalds | 장치 capability와 biometric 신뢰 경계 | `hosts/torvalds/fingerprint.nix`; Neumann과 Turing은 capability를 선언하지 않는다. |
| 지속 runtime | Orion | VPS 수명주기·SSH disconnect·mutable credential | `hosts/orion/{home,memory}.nix`와 Orion 선택 모듈; workstation role이 소유하지 않는다. |

이 표의 “현재 값이 같다”는 공통 경계의 증거가 아니다. 공통화는 같은 의미 권위와 변화 원인이 확인된 정책에만 적용하고, hardware-sensitive 정책은 같은 초기 선언을 복제하더라도 각 host의 수명주기와 재검토 권위를 보존한다.

## 결과와 검증

호스트의 선택 차이는 manifest에 남고, role 내부의 필수 조립은 호출자에게 누출되지 않는다. 동일한 의미 권위와 변화 원인을 가진 workstation 정책만 중립 profile 하나로 수렴한다. hardware-sensitive 정책은 같은 초기값을 쓰더라도 각 host의 변화·수명주기 권위를 보존한다. 대신 role은 지금의 persona 전체에 결합되며 부분 재사용을 약속하지 않는다. Neumann·Orion·Torvalds·Turing 평가와 build, role 관계의 부정 assertion fixture로 조립 계약을 검증한다. Neumann의 선언 추가는 runtime activation 성공을 뜻하지 않으며 실제 host의 boot·storage·network·GPU 증거는 별도 배포 경계에 남는다.

## 재검토 trigger

두 번째 personal workstation인 Turing과 세 번째인 Neumann이 추가되었으므로 우선 이 role을 그대로 재사용한다. 각 host의 필수 결과나 변경 원인이 다르다는 증거가 생기면 그때 안정된 차이만 더 좁은 role·capability·option으로 추출한다.
