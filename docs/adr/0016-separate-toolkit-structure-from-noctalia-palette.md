# ADR 0016: toolkit 구조와 Noctalia 동적 palette 권위를 분리한다

- 상태: Accepted
- 날짜: 2026-09-01
- 관련 결정:
  [ADR 0005](0005-use-reviewed-noctalia-community-theme-inventory.md),
  [ADR 0017](0017-separate-noctalia-liveness-from-theme-maintenance.md)

## 맥락

Jungblee workstation role은 Stylix의 GTK·Qt color target을 끄고 Noctalia가 만든
palette leaf를 사용했지만, toolkit의 구조와 runtime mode를 끝까지 연결하지 못했다.
GTK 3과 GTK 4의 `noctalia.css`는 생성됐어도 GTK theme은 비어 있었고
`adw-gtk3`도 설치되지 않았다. 마지막 GTK hook은 `--appearance-only`로
light/dark preference만 바꾸므로 GTK 3의 실제 theme을 선택하지 않았다.

Qt에서는 반대 방향의 충돌이 있었다. Stylix Qt target은 color projection이
꺼져 있어도 qtct의 권장 style로 Kvantum을 선택하고 그 package를 설치한다. 그러나
Kvantum theme은 color fragment와 함께 비활성이라 style engine에 적용할 theme이
없었다. 동시에 Noctalia의 qtct palette 경로를 설정하면서
`custom_palette=false`를 강제해, 생성된 palette도 실제 Qt palette로 사용하지
않았다.

GTK portal이나 GNOME portal backend의 설치는 file chooser, screenshot,
screencast와 secret 같은 desktop interface를 제공할 뿐이다. 그것을 GNOME Shell이나
GNOME desktop 전체의 appearance authority로 간주하면 portal routing과 widget
theming이라는 서로 다른 경계를 섞게 된다.

## 결정

Nix는 toolkit package, stable root, selector와 portal route를 소유한다. Noctalia는
palette leaf와 현재 resolved light/dark mode를 소유한다. 하나의 global theme이 GTK
3, GTK 4와 Qt를 모두 강제로 흉내 내게 하지 않고 각 toolkit의 유지되는 native
구조에 같은 동적 색을 공급한다.

### GTK 4와 libadwaita

- `gtk.theme`과 `gtk.gtk4.theme`은 모두 `null`로 둔다. GTK 4에 GTK 3 theme을
  import하는 Home Manager workaround를 사용하지 않는다.
- global `GTK_THEME` environment override를 만들지 않는다. 이 override는
  libadwaita의 mode·application behavior보다 우선해 앱별 호환성을 깨뜨릴 수 있다.
- Home Manager가 소유하는 `gtk-4.0/gtk.css`는 Noctalia가 runtime에 생성하는
  `noctalia.css`만 import한다. 이 leaf는 Adwaita/libadwaita가 소비하는 color token을
  바꾸되 widget structure 자체를 대체하지 않는다.
- 두 GTK palette leaf가 모두 render된 뒤 pinned Noctalia의 full GTK apply hook을
  한 번 실행한다. Hook은 두 root import와 leaf 존재를 확인한 뒤 현재 mode에 맞는
  `org.gnome.desktop.interface color-scheme`을 기록한다.

따라서 GTK 4와 libadwaita는 native Adwaita structure를 유지하고, 동적 palette와
mode만 Noctalia를 따른다.

### GTK 3

- `adw-gtk3`를 graphical user profile에 설치해 light와 dark variant가
  `XDG_DATA_DIRS`에서 발견되게 한다.
- GTK 3에도 store-backed root에서 `noctalia.css`를 import하지만 정적인
  `gtk.theme`은 선언하지 않는다.
- 같은 full GTK apply hook이 Noctalia의 현재 resolved mode에 따라 GSettings의
  `gtk-theme`을 `adw-gtk3` 또는 `adw-gtk3-dark`로 선택한다.

정적 Home Manager theme과 runtime mode writer를 동시에 두지 않는다. GTK 3의
구조는 adw-gtk3가, 색과 현재 variant 선택은 Noctalia의 terminal hook이 담당한다.

### Qt

Stylix Qt target은 비활성화한다. Locked Stylix는 qtct의 recommended style을
Kvantum으로 고정하므로 Fusion으로 덮어쓰면 올바른 결과를 얻더라도 매 평가마다
unsupported-style warning을 만든다. Home Manager가 대신 완전한 Qt endpoint를
직접 선언한다.

- platform theme은 `qtct`, widget style은 Qt 내장 `Fusion`이다.
- Qt 5와 Qt 6의 qtct 설정은 각각 Noctalia의 palette leaf를 가리키고
  `custom_palette=true`로 소비한다.
- 두 설정은 같은 WhiteSur icon과 Sarasa application font를 사용한다.
- `standard_dialogs=xdgdesktopportal`로 두고, Niri portal policy는 FileChooser를
  Luciole 우선·GTK 폴백(`luciole;gtk`)으로 route한다(초기 도입 시점에는 GTK 단독).
- Home Manager의 Qt module이 `qt5ct`, `qt6ct`, `QT_QPA_PLATFORMTHEME=qt5ct`와
  `QT_STYLE_OVERRIDE=Fusion`을 일반 session과 systemd user session에 투영한다.

Kvantum package, Kvantum theme과 설정은 두지 않는다. Qt application이 portal을
통해 GTK file chooser를 사용할 수 있다는 사실은 Qt widget 전체를 GTK로 바꾸거나
GNOME desktop 전체에 의존한다는 뜻이 아니다.

## 검증과 관찰 경계

Evaluation-time contract는 Neumann, Torvalds, Turing의 다음 결과를 함께 확인한다.

- GTK 2 비활성, GTK 3·4 활성, static GTK theme·mode 부재와 `adw-gtk3` 설치
- GTK 3·4 stable root의 단일 Noctalia import와 `/gtk/apply.sh` 런타임 sync hook 연결
- Qt의 `qtct` / `Fusion` / `style.package = null` 설정, Qt 5·6 leaf 경로, font, icon과 portal dialog
- Qt session environment와 Niri FileChooser의 portal route(`luciole;gtk`)

Doctor는 활성 Home Manager generation이 제공한 GTK 3·4 `settings.ini`와 root
import, Qt 5·6 qtct config를 읽기 전용으로 비교한다. 또한 현재 Noctalia terminal
receipt의 mode와 live GSettings `gtk-theme`·`color-scheme`이 일치하는지 확인한다.
Package 포함, session environment와 portal route는 runtime 파일에서 추측하지 않고
evaluation-time contract가 맡는다.

이 증거는 palette leaf와 selector가 연결됐음을 보여 주지만 모든 application의
시각적 정확성이나 실행 중 hot reload를 증명하지 않는다. Activation 뒤 새 Niri
session에서 light/dark를 각각 바꾸고 GTK 3, libadwaita, Qt 5와 Qt 6 대표 앱을 직접
확인해야 종단 결과가 증명된다.

## 감수한 비용

- GTK mode는 GSettings의 의도적인 mutable runtime state다. Terminal hook 이전에는
  이전 mode가 남을 수 있지만, receipt는 두 leaf가 모두 render된 뒤에만 publish된다.
- GTK 4 color token은 native structure를 보존하지만 app-specific CSS나 libadwaita
  version에 따라 일부 색이 적용되지 않을 수 있다.
- Fusion은 안정적인 built-in cross-version style이지만 GNOME widget 모양을 복제하지
  않는다. Native integration이 필요한 file dialog는 portal에 위임한다.
- Qt application은 실행 중 palette leaf 변경을 항상 다시 읽지 않는다. 다음 실행이나
  application 자체 reload가 필요할 수 있다.
- Portal backend와 GSettings schema를 위해 일부 GNOME 계열 library를 사용하는 것은
  허용하지만 GNOME Shell, GNOME session 또는 full GNOME desktop을 theme dependency로
  추가하지 않는다.

## 재검토 trigger

- Noctalia가 GTK 3 theme variant와 GTK 4 mode를 더 강한 managed interface로 제공한다.
- GTK/libadwaita가 user color token 또는 mode contract를 바꿔 현재 leaf가 더 이상
  native structure와 안전하게 결합되지 않는다.
- qtct나 Fusion이 Noctalia palette, Wayland 또는 portal dialog를 안정적으로 소비하지
  못한다.
- Stylix가 color ownership과 style selection을 독립적으로 설정해 warning 없이 같은
  endpoint를 표현할 수 있다.
- 실제 GNOME desktop을 채택하거나 KDE integration이 workstation의 primary toolkit
  authority가 된다.

이 ADR은 repository의 선언과 검증 경계만 정한다. NixOS switch, Home Manager
activation, logout 또는 application restart는 별도의 명시적 배포·runtime 검증이다.
