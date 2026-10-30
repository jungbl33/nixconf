# Grok Bot: Orion의 연결 사용 준비

상태: 2026-10-29 저장소 구성. 앱 실행·로그인·라우팅의 실제 성공은 아직 검증하지 않았다.
기존 Torvalds 변경 `orpzrzps` / `6290cbb8` 위에 추가하며, 배포 승인을 포함하지 않는다.

## 준비한 구성

- Torvalds와 같은 cached Grok Bot 0.77.0을 Orion 사용자 패키지에도 포함한다.
- 기존 LightDM 자동 로그인과 Xfce를 재사용한다. Home Manager의 표준
  `xdg.autostart`가 공식 desktop entry 하나를 연결한다. 다른 자동 시작 항목은 유지한다.
- Orion에는 일반 웹브라우저가 없었으므로 Google Chrome을 추가해 외부 브라우저 로그인과
  callback을 같은 Orion desktop에서 마칠 수 있게 한다. `grokbot://`, `sand://`는
  Grok Bot에, 일반 웹 URL은 Chrome에 연결한다.
- 공급자 cloud computer, 앱 계정과 라우팅 선택은 Grok Bot이 소유한다. Nix는
  라우팅, 로컬 명령 허용, 계정 연결, 로그인 정보 또는 cloud computer를 설정하지 않는다.

기존 패키지의 Linux launcher는 `--no-sandbox`를 사용한다. 이 제약은 그대로이며
Orion의 T3 sandbox, T3 profile, DB, Connect, 제공자 정책은 변경하지 않는다.
새 Bot 서버, proxy, tunnel, 가상 GUI, 키링, 원격 desktop 포트 또는 T3 패치를 만들지 않는다.

## 사용자가 적용 후 설정할 항목

최초 적용에서 `~/.config/mimeapps.list` 충돌이 나면 기존 파일을 확인하고 한 번 보관한다.
2026-10-30 Orion의 기존 파일에는 `t3code://` 연결만 있었으며, 같은 연결을 Nix 선언에도
포함했다. 다른 연결을 추가해 두었다면 필요한 값을 먼저 Nix 선언에 옮긴다. 기존 파일은
자동 병합하지 않으며 전역 백업이나 `force` 덮어쓰기를 켜지 않는다.

```nu
open ~/.config/mimeapps.list
mv -n ~/.config/mimeapps.list ~/.config/mimeapps.list.pre-nixconf
```

이미 같은 백업이 있으면 덮어쓰지 말고 다른 보관 이름을 선택한다. 이 일회성 이행 뒤 아래
적용을 다시 수행한다. 이후 이 파일의 URL 연결은 Home Manager가 관리한다.

1. 변경을 Orion에 반영하고 승인된 관리자 경로에서 기존 `nh os switch`로 적용한다.
   현재 작업에서는 activation이나 세션 재시작을 수행하지 않았다. 이미 열린 세션에서의
   최초 실행은 사용자가 기존 비공개 provider console/Xfce에서 `grok-bot`으로 한다.
   다음 Xfce 로그인부터는 XDG 항목이 실행한다.
2. 기존 암호화 키링을 사용자 절차로 잠금 해제한 뒤 Grok Bot에 직접 로그인한다.
   Chrome의 인증 완료가 Orion 앱으로 돌아오는지 확인한다. Torvalds와 같은 Cursor
   계정을 사용한다. 비밀번호·2FA는 해당 인증 화면에서만 입력한다.
3. Orion 앱에서 Settings → Computer → Your computer의
   **Route traffic through this computer**를 켠다. 앱이 cloud computer 업데이트를
   요구하면 별도로 검토한다. 설치만으로 이 스위치가 켜지지는 않는다.
4. Torvalds 앱의 라우팅은 끈 상태로 둔다. 한 번에 한 desktop만 라우팅하며,
   여러 desktop이 선택돼 있으면 메시지를 보낸 desktop으로 바뀔 수 있다.
5. **Execution on this computer**는 별도의 로컬 명령 권한이다. 이 요청에서는
   승인 수준을 바꾸지 않으며 라우팅을 위해 Always allow를 선택하지 않는다.

공식 설명상 이 옵션은 cloud Bot의 새 웹 연결이 선택한 desktop의 연결/IP를 쓰도록
하며, 해당 앱이 열려 있어야 한다. Bot 실행과 브라우저 자체는 공급자 cloud에 남는다.
T3 Default와 Chrome, Grok Bot cloud의 website 로그인은 서로 다른 세션이다.
자세한 기능 조건은 [설정 문서](https://docs.x.ai/grok-bot/settings-and-notifications)와
[연결 문제 안내](https://docs.x.ai/grok-bot/troubleshooting)를 따른다.

## 상시 사용의 조건과 한계

- SSH나 Torvalds 앱을 닫아도 Orion의 Xfce는 남는다. 반면 Orion GUI 로그아웃,
  앱 종료·crash 또는 네트워크 단절 뒤에는 라우팅을 사용할 수 있다고 가정하지 않는다.
  XDG autostart는 로그인 시 실행하며, 앱 crash를 자동 재시작하는 supervisor는 아니다.
- 재부팅 시 기존 자동 로그인과 XDG가 GUI/client를 시작하도록 선언했다. 암호화 키링은 여전히
  사람이 잠금 해제해야 한다. Grok 로그인 복원과 라우팅 선택 유지·재연결은 실제 확인이
  필요하며, 자동 시작을 무인 인증 복구의 증거로 삼지 않는다.
- 고정 Linux 0.77.0 bundle에는 라우팅 UI와 gateway 코드가 있다. UI는
  `sand_box_egress_tunnel` 기능 flag와 cloud capability로 제한된다. 정적 코드의 존재는
  이 계정·Linux·버전에서의 실제 지원을 증명하지 않는다. 항목이 없거나 연결이 실패하면
  현상을 기록하고 버전·계정·공급자 지원을 확인한다. flag를 강제로 켜지 않는다.
- 이 설정은 모든 트래픽을 강제하는 정책이나 연결 단절 시 차단 장치가 아니다.
  앱 종료 뒤 cloud 경로로 fallback하는지, 어떤 요청이 중단되는지는 미검증이다.
  Connector/API/MCP 요청도 같은 경로라고 가정하지 않는다.
- 사설/VPN 목적지는 공급자 정책에 따라 차단될 수 있다. 웹사이트의 로그인 요구나
  자동화 제한도 그대로 적용된다. [private network 문서](https://docs.x.ai/grok-bot/private-networks)의
  Enterprise Team Setup은 별도 경로이며 이번 구성에 포함하지 않는다.

## 적용 후 검증 계획 — 모두 pending

| 확인 | 성공 조건 |
| --- | --- |
| Orion desktop | 기존 비공개 화면에서 앱이 열리고 의도한 계정의 Bots/대화가 보인다. |
| 로그인 복귀 | Orion Chrome에서 인증 후 Orion Grok Bot으로 복귀한다. |
| Linux 라우팅 | Orion 앱에 라우팅 항목이 있고 cloud 연결 상태가 정상이다. |
| Public IP | Grok **브라우저**의 새 연결에서 본 public IP와 같은 시점 Orion의 public IP가 일치한다. |
| Torvalds 병행 | Torvalds 라우팅을 끈 채 앱을 열고 메시지를 보내도 위 IP가 Orion으로 유지된다. |
| 종료·재연결 | 승인 후 Orion 앱 종료/재실행 때 실제 단절·fallback·복구 동작과 IP를 확인한다. |
| 재부팅·로그아웃 | 별도 승인 뒤 자동 시작, 키링 잠금 해제, 계정 복원과 라우팅 재선택 필요 여부를 확인한다. |
| 기존 T3 | 같은 Orion 스레드와 native Default 미리보기가 계속 동작하며 인증 세션을 옮기지 않는다. |
| 명령 권한 | 라우팅 시험 때문에 로컬 명령 승인이 완화되지 않았다. |

IP 시험은 인증이 필요 없는 동일한 HTTPS IP 확인 페이지에 브라우저로 접속하고,
Orion에서도 공개 IP만 반환하는 요청으로 비교한다. 설정 파일·토큰·쿠키·인증 헤더를
외부에 보내지 않는다. 현재 작업에서는 IP 요청, 앱 제어 또는 계정 설정을 실행하지 않았다.

두 client는 같은 계정의 Bots를 보며 cloud 작업은 앱을 닫아도 계속될 수 있다.
이 사실과 Orion 라우팅의 지속 여부는 별개다. [공식 FAQ](https://docs.x.ai/grok-bot/faq)를 참고한다.
