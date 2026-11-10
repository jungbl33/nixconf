# 평가된 구성을 찾아보기

파일 배치는 선언의 책임을 보여준다. 여러 모듈을 합친 결과는 별도 조회 view인
[`inspect.nix`](../inspect.nix)에서 본다. 모든 호스트에 이미 설치하는
`nix-inspect`를 그대로 사용한다.

```sh
nix-inspect --expr 'import /home/jungblee/nixconf/inspect.nix {}'
```

다른 checkout에서는 import 경로를 바꾼다. `--expr`의 상대 경로는 현재 shell
디렉터리를 기준으로 하지 않으므로 절대 경로를 사용한다. 실행 중 수정한 선언은
자동으로 다시 읽지 않는다. 변경 후에는 TUI를 종료하고 다시 연다.
기본 입력은 이 Git-backed checkout의 추적 파일이다. 새 파일은 jj snapshot 또는
Git 추적에 포함되어야 하며 `.direnv`, `.jj` 등의 무시된 상태는 복사하지 않는다.

## 어디서 무엇을 보는가

처음 화면의 `Root` 항목을 열고 `hosts`에서 호스트 하나를 고른다.

| 경로 | 내용 |
| --- | --- |
| `hosts.torvalds.system` | Torvalds의 합쳐진 NixOS 설정 |
| `hosts.torvalds.home` | Jungblee의 합쳐진 Home Manager 설정 |
| `hosts.torvalds.packages.system` | `environment.systemPackages`의 이름별 목록 |
| `hosts.torvalds.packages.home` | `home.packages`의 이름별 목록 |
| `hosts.torvalds.options.system` | 실제 NixOS 옵션의 선언·정의 metadata |
| `hosts.torvalds.options.home` | 실제 사용자 Home submodule의 옵션 metadata |

`nixosConfigurations`는 기존 TUI의 NixOS/Home Manager 북마크가 사용하는 원래
구조를 유지한다. 위 경로들은 같은 평가 결과의 좁은 입구이며 별도 설정 사본이 아니다.

화살표 또는 `h/j/k/l`로 이동한다. `/`는 현재 목록의 이름 검색, `.`은 경로 이동,
`s`는 현재 위치 북마크, `q`는 종료다. 경로 이동 중에는 표시되는 완성 후보를
사용한다. 패키지 이름에 점이 들어갈 수 있으므로 해당 목록에서는 이름 검색으로
고르는 편이 쉽다.

예를 들어 Ghostty의 최종 설정은 다음 위치다.

```text
hosts → torvalds → home → programs → ghostty → settings
```

설정이 어느 모듈에서 왔는지 볼 때는 같은 옵션의 metadata를 연다.

```text
hosts → torvalds → options → home → programs → ghostty → settings
  → definitionsWithLocations
```

`declarations`는 옵션 **스키마 선언**의 파일이다. `definitionsWithLocations`는
조건·우선순위 병합 후 남은 **설정 정의**의 파일과 값이며, override로 제거된 이력이나
항상 정확한 대입 행 번호를 제공하지 않는다. 값은 옵션의 `apply` 처리 전일 수 있다.
JSON/INI 등의 자유 형식 하위 키에는 개별 옵션 metadata가 없을 수 있으므로 가장
가까운 선언 옵션을 본다. 패키지 하나가 선택된 모든 인과관계를 추적하는 도구는 아니다.

## 패키지 목록과 평가 범위

패키지는 전체 `name`으로 묶으며, 같은 이름이나 같은 경로가 반복되어도 전부 남긴다.
각 항목의 `index`는 원래 선택 순서, `version`은 있으면 버전, `path`는 출력 경로다.
store path나 문자열로 지정한 항목은 경로의 마지막 이름을 검색 키로 사용한다.
이 목록은 선언된 설치 항목이며 의존성 closure나 현재 실행 중인 시스템의 목록은 아니다.

호스트와 하위 필드는 필요한 부분을 볼 때 평가하며, 오른쪽 미리보기 대상도 포함한다.
패키지 목록을 열면 해당 목록과
이름을 평가하고, 모든 호스트·모든 설정을 미리 JSON으로 펼치지는 않는다. 큰 옵션의
정의 값이나 원래 `nixosConfigurations` 전체를 열면 그만큼 평가 범위도 커진다.
Home metadata를 제공하지 않는 구성에서는 Home 조회가 오류로 드러나며 문서용
스키마로 대신하지 않는다.

조회가 입력 fetch, 캐시 다운로드 또는 import-from-derivation을 요구할 수 있다.
`nix-inspect` 자체에 빌드 금지 모드는 없다. 로컬·원격 컴파일을 막고 캐시된 평가만
허용하려면 프로세스에만 다음 Nix 설정을 적용한다.

```sh
env NIX_CONFIG='allow-import-from-derivation = true
max-jobs = 0
builders =
' nix-inspect --expr 'import /home/jungblee/nixconf/inspect.nix {}'
```

필요한 출력이 캐시에 없으면 조회가 실패할 수 있다. 조회 view는 Nix 평가의 보안
격리 경계가 아니며 `system.build.toplevel` 등의 derivation도 원래 구성에서 접근할
수 있다. 서비스·앱 실행이나 배포 상태는 별도 런타임 확인이 필요하다. 설정 값에는
민감한 데이터가 포함될 수 있으므로 전체 트리·TUI 로그를 그대로 공유하지 않는다.
