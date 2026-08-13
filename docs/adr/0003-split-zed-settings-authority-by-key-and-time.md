# ADR 0003: 키 범위와 시간으로 Zed 설정 권위를 분리한다

- 상태: Accepted
- 날짜: 2026-08-13

## 맥락

Zed의 안정된 cross-host language baseline은 Nix에서 재현되어야 하지만, UI와 실험 설정까지 모두 rebuild에 묶으면 변경 점도가 높아진다. Home Manager의 mutable settings mode는 하나의 물리 파일을 activation과 Zed가 다른 시점에 다루게 한다.

## 결정

- `programs.zed-editor.mutableUserSettings = true`를 유지한다.
- Nix는 선언한 키의 의미 권위이며 Home Manager activation 시 그 키를 재주장한다. Zed에서 선언 키를 수정한 결과는 다음 activation에서 덮어쓰여도 된다.
- Zed는 Nix가 선언하지 않은 키와 activation 사이의 즉시적 실험을 소유한다.
- Nix 선언에서 키를 제거해도 mutable 파일의 기존 키는 자동 삭제되지 않는다. Zed UI에서 한 번 명시적으로 retire한다.
- `.zed/settings.json`과 `.helix/languages.toml`은 서로 다른 editor projection이지만 nixd project expression은 같아야 하며 flake check가 그 attrset 동등성을 검사한다.

## 결과와 검증

“한 live file에 한 writer”는 물리 파일 수가 아니라 같은 의미 키에 동시에 경쟁하는 권위가 없어야 한다는 규칙으로 적용한다. activation 차이와 nixd projection check를 검토하고, Zed의 새 process와 remote workspace에서 실제 설정을 확인한다.

## 재검토 trigger

선언 키와 mutable 키의 충돌이 반복되거나, 제거한 키가 의미 drift를 만들거나, Zed가 안정된 설정과 mutable 설정을 별도 파일로 나눌 공식 경계를 제공하면 전면 선언 또는 분리된 projection으로 전환한다.
