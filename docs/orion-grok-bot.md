# Grok Bot: Orion의 연결 사용 준비

Orion에서 Grok Bot과 외부 브라우저 로그인 콜백을 구성하고 검증하는 운영 절차다. 앱 실행·로그인·라우팅의 실제 성공은 런타임에서 별도로 확인한다.

## 선언된 구성

- 워크스테이션(`neumann`, `torvalds`, `turing`)과 같은 `llm-agents`의 Grok Bot 패키지를 Orion 사용자 패키지에도 포함한다.
- 기존 LightDM 자동 로그인과 Xfce를 재사용하며, Home Manager의 표준 `xdg.autostart`가 공식 desktop entry 하나를 연결한다.
- Orion에는 일반 웹브라우저가 없으므로 Google Chrome을 함께 두어 외부 브라우저 로그인과 콜백을 같은 Orion desktop에서 마칠 수 있게 한다. `grokbot://`, `sand://`는 Grok Bot에, 일반 웹 URL은 Chrome에 연결한다.
- 공급자 cloud computer, 앱 계정과 라우팅 선택은 Grok Bot이 소유한다. Nix는 라우팅, 로컬 명령 허용, 계정 연결, 로그인 정보 또는 cloud computer를 설정하지 않는다.

기존 패키지의 Linux launcher는 `--no-sandbox`를 사용한다. 이 제약은 그대로이며 Orion의 T3 sandbox, T3 profile, DB, Connect, 제공자 정책은 변경하지 않는다. 새 Bot 서버, proxy, tunnel, 가상 GUI, 키링, 원격 desktop 포트 또는 T3 패치를 만들지 않는다.

## 적용 후 설정 절차

최초 적용에서 `~/.config/mimeapps.list` 충돌이 나면 기존 파일을 확인하고 한 번 보관한다. 기존 `t3code://` 연결은 Nix 선언에도 포함되어 있으며, 다른 수동 연결이 있다면 먼저 Nix 선언에 옮긴다. 기존 파일은 자동 병합하지 않으며 전역 백업이나 `force` 덮어쓰기를 켜지 않는다.

```nu
open ~/.config/mimeapps.list
mv -n ~/.config/mimeapps.list ~/.config/mimeapps.list.pre-nixconf
```

이미 같은 백업이 있으면 덮어쓰지 말고 다른 보관 이름을 선택한다. 이 일회성 이행 뒤 적용을 다시 수행하면 이후 URL 연결은 Home Manager가 관리한다.

1. 승인된 관리자 경로에서 `nh os switch`로 적용한다. 이미 열린 세션에서의 최초 실행은 기존 비공개 provider console/Xfce에서 `grok-bot`으로 실행하고, 다음 Xfce 로그인부터는 XDG 항목이 실행한다.
2. 암호화 키링을 잠금 해제한 뒤 Grok Bot에 직접 로그인하고, Chrome 인증 완료가 Orion 앱으로 돌아오는지 확인한다. 워크스테이션과 같은 계정을 사용하며 비밀번호·2FA는 인증 화면에서만 입력한다.
3. Orion 앱에서 Settings → Computer → Your computer의 **Route traffic through this computer**를 켠다. 설치만으로 이 스위치가 켜지지는 않는다.
4. 워크스테이션(`neumann`, `torvalds`, `turing`) 앱의 라우팅은 끈 상태로 둔다. 한 번에 한 desktop만 라우팅하며, 여러 desktop이 선택돼 있으면 메시지를 보낸 desktop으로 바뀔 수 있다.
5. **Execution on this computer**는 별도의 로컬 명령 권한이다. 라우팅을 위해 Always allow로 완화하지 않는다.

공식 설명상 이 옵션은 cloud Bot의 새 웹 연결이 선택한 desktop의 연결/IP를 쓰도록 하며, 해당 앱이 열려 있어야 한다. Bot 실행과 브라우저 자체는 공급자 cloud에 남고, T3 Default·Chrome·Grok Bot cloud의 웹사이트 로그인은 서로 다른 세션이다. 자세한 조건은 [설정 문서](https://docs.x.ai/grok-bot/settings-and-notifications)와 [연결 문제 안내](https://docs.x.ai/grok-bot/troubleshooting)를 따른다.

## 상시 사용의 조건과 한계

- SSH나 워크스테이션 앱을 닫아도 Orion의 Xfce는 남는다. 반면 Orion GUI 로그아웃, 앱 종료·crash 또는 네트워크 단절 뒤에는 라우팅이 유지된다고 가정하지 않는다. XDG autostart는 로그인 시 실행하며 앱 crash를 자동 재시작하는 supervisor가 아니다.
- 재부팅 시 자동 로그인과 XDG가 GUI/client를 시작하도록 선언했지만, 암호화 키링 잠금 해제와 로그인·라우팅 복원은 실제 런타임 확인이 필요하다. 자동 시작을 무인 인증 복구의 증거로 삼지 않는다.
- 라우팅 UI는 `sand_box_egress_tunnel` 기능 flag와 cloud capability로 제한된다. 항목이 없거나 연결이 실패하면 현상을 기록하고 버전·계정·공급자 지원을 확인하며 flag를 강제로 켜지 않는다.
- 이 설정은 모든 트래픽을 강제하는 정책이나 단절 시 차단 장치가 아니다. 앱 종료 뒤 cloud 경로로의 fallback 여부나 Connector/API/MCP 요청 경로는 별도 확인이 필요하다.
- 사설/VPN 목적지는 공급자 정책에 따라 차단될 수 있으며, [private network 문서](https://docs.x.ai/grok-bot/private-networks)의 Enterprise Team Setup은 포함하지 않는다.

## 적용 후 검증 항목

| 확인 | 성공 조건 |
| --- | --- |
| Orion desktop | 기존 비공개 화면에서 앱이 열리고 의도한 계정의 Bots/대화가 보인다. |
| 로그인 복귀 | Orion Chrome에서 인증 후 Orion Grok Bot으로 복귀한다. |
| Linux 라우팅 | Orion 앱에 라우팅 항목이 있고 cloud 연결 상태가 정상이다. |
| Public IP | Grok **브라우저**의 새 연결에서 본 public IP와 같은 시점 Orion의 public IP가 일치한다. |
| 워크스테이션 병행 | 워크스테이션 앱 라우팅을 끈 채 메시지를 보내도 위 IP가 Orion으로 유지된다. |
| 종료·재연결 | Orion 앱 종료/재실행 때 실제 단절·fallback·복구 동작과 IP를 확인한다. |
| 재부팅·로그아웃 | 자동 시작, 키링 잠금 해제, 계정 복원과 라우팅 재선택 필요 여부를 확인한다. |
| 기존 T3 | 같은 Orion 스레드와 native Default 미리보기가 계속 동작하며 인증 세션을 옮기지 않는다. |
| 명령 권한 | 라우팅 시험 때문에 로컬 명령 승인이 완화되지 않았다. |

IP 시험은 인증이 필요 없는 동일한 HTTPS IP 확인 페이지로 비교하며 설정 파일·토큰·쿠키·인증 헤더를 외부에 보내지 않는다. 여러 client는 같은 계정의 Bots를 보며 cloud 작업은 앱을 닫아도 계속될 수 있지만, Orion 라우팅의 지속 여부와는 별개다([공식 FAQ](https://docs.x.ai/grok-bot/faq)).
