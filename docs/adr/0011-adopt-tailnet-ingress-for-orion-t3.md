# ADR 0011: Orion T3에 owner 전용 tailnet ingress를 채택한다

- 상태: Superseded by [ADR 0021](0021-use-connect-and-ssh-for-orion-t3.md)
- 날짜: 2026-08-25
- 선행 결정: [ADR 0009](0009-separate-t3-conversation-runtime-from-repository-work.md), [ADR 0010](0010-activate-the-orion-t3-loopback-rollout.md)
- 대체 범위: ADR 0010의 SSH-forward-only 원격 접근 결정

## 맥락

ADR 0010은 T3를 즉시 사용할 수 있게 하면서도 네트워크 변경은 별도 결정으로
남겼다. 그 결과 T3는 안전하게 loopback에 머물렀지만, 매번 SSH tunnel과 pairing
URL을 준비해야 해서 휴대폰에서 언제든 여는 entrypoint로는 불편했다.

결정 당시 T3 v0.0.33의 15분 pairing credential은 로그인 세션 자체가 아니라 한 번 교환하는
bootstrap secret이다. 성공 뒤 browser cookie는 30일 동안 유효하지만 absolute
expiry라 자동 갱신되지 않는다. 따라서 단순히 고정 tailnet URL만 추가하면 첫 달은
편하지만 30일 뒤에는 다시 Orion shell이 필요하다. 반대로 pairing URL이나 bearer를
장기 보관하면 분실·유출 시 피해 기간만 늘어난다.

사용자는 Neumann, Orion, Torvalds, Turing과 휴대폰을 같은 private network에 넣고, 휴대폰의
고정 주소 하나로 반복해서 T3를 여는 편의성을 우선하기로 했다.

## 결정

### Fleet client

네 host manifest는 `profiles/tailscale-client.nix`를 각각 명시적으로 선택한다.
공통 profile은 다음만 소유한다.

- `tailscaled`의 boot lifecycle
- direct WireGuard 연결을 위한 UDP 41641 firewall opening
- routing feature 비활성화

이 profile은 auth key, tag, Tailscale SSH, exit node, subnet route를 선언하지 않는다.
`tailscale0`도 trusted interface로 만들지 않는다. UDP 41641은 T3 application port가
아니며 TCP 443이나 39773을 public firewall에 열지 않는다.

각 장비의 최초 enrollment는 그 장비에서 `tailscale up --qr`로 수행한다. 개인
고정 장비의 daemon state는 `/var/lib/tailscale`에 유지하므로 boot마다 auth key를
주입하지 않는다. 네 장비와 휴대폰은 같은 개인 Tailscale identity를 사용한다.

### Orion ingress ownership

`hosts/orion/t3/t3-tailscale-ingress.nix`가 T3 process와 분리된 system/network result를
소유한다. 이는 ADR 0009의 private ingress seam을 채우되 T3 provider에 네트워크
정책 변경 권한을 주지 않는다.

```text
https://orion.<tailnet>.ts.net/       -> 127.0.0.1:39773 (T3)
https://orion.<tailnet>.ts.net/launch -> /run/t3code-tailnet-launch/launch.sock
```

Tailscale Serve가 443의 HTTPS를 terminate하고 access control과 verified identity
headers를 적용한다. 두 backend는 계속 loopback에서만 listen한다. Funnel은 사용하지
않으며 Serve 전체 상태를 reset하지 않는다. Nix-owned unit은 자기 두 handler만
추가하고 제거한다.

HTTPS certificate를 처음 발급할 때 Orion의 machine name과 tailnet DNS suffix가
Certificate Transparency ledger에 공개된다. 접근 권한은 계속 tailnet에 제한되지만,
이 공개 사실은 최초 Serve consent에서 운영자가 확인한다.

### 고정 launch URL과 자동 재-pairing

휴대폰의 canonical entrypoint는 `/launch` 한 개다. Launch broker는 mutable 장기
secret을 휴대폰 bookmark나 Nix store에 넣지 않고 다음 순서로 동작한다.

1. `tailscale status --json`에서 Orion node owner의 exact login과 현재 MagicDNS
   FQDN을 구한다. Tagged·logged-out node는 fail closed다.
2. Serve가 spoofed 값을 제거한 뒤 넣는 `Tailscale-User-Login`, HTTPS forwarding
   marker, Host와 non-Funnel 조건을 모두 검사한다. Node owner와 다른 shared user는
   거부한다.
3. Browser의 T3 cookie만 loopback `/api/auth/session`에 전달한다. 유효한
   browser-session이면 T3 root로 이동한다.
4. 세션이 없거나 만료됐을 때만 T3 CLI로 standard scope의 60초·1회용 pairing
   credential을 만들고 검증된 `/pair#token=...`으로 이동한다.

브로커는 `jungblee` 권한의 hardened system service이며 mode 0600의 Unix
socket에만 bind한다. 따라서 root와 같은 UID 외의 로컬 process는 Tailscale
identity header를 위조해 broker에 접근할 수 없다. Token, cookie, login과 redirect
URL을 로그에 남기지 않고, pairing mint를 rate-limit한다. 사용자 관점에서는
첫 접속과 30일 뒤 접속 모두 같은 홈 화면 아이콘 한 번이며, 60초는
내부 bootstrap credential의 짧은 노출 창일 뿐이다.

### Tailnet 관리 경계

Nix는 account-specific control-plane state나 secret을 대신 만들지 않는다. 최초
enrollment, MagicDNS/HTTPS consent, device approval과 Grants는 Tailscale admin
control-plane의 명시적 운영 단계다. Orion의 상시 server 역할에는 node key expiry를
끄고, 분실 가능한 휴대폰과 workstation에는 기본 expiry를 유지한다.

Tailnet policy는 owner identity에서 Orion TCP 443으로만 허용하는 grant가 목표다.
Grants는 additive이므로 기존 allow-all rule이 있으면 함께 줄여야 실제 제한이 된다.
Nix contract는 외부 control-plane policy가 적용됐다고 주장하지 않는다.

## 감수한 비용과 복구

- 같은 owner identity로 등록된 장비는 `/launch`에서 T3 session을 만들 수 있다.
  분실 장비는 Tailscale node와 T3 session을 모두 revoke해야 한다.
- Orion의 같은 UID로 실행되는 로컬 process는 loopback 신뢰 경계 안에 있다.
- Tailscale control-plane, DNS 또는 certificate consent가 준비되지 않으면 Serve는
  준비될 때까지 실패하고 재시도한다.
- 현재 pin의 fresh-thread permission default를 다시 검증하기 전까지 새 thread의
  첫 메시지 전에 계속 Supervised를 선택해야 한다.

Tailscale 장애나 enrollment 복구에는 기존 key-only SSH tunnel을 유지한다. T3
runtime/state와 canonical SecondBrain의 권위 분리는 ADR 0009와 0010을 그대로 따른다.

## 검증

Static contract는 네 host의 client enablement, UDP-only firewall, Orion의 두 Serve
handler, broker hardening, loopback backend와 Funnel/public-port 금지를 검사한다.
Broker unit test는 identity/header denial, existing session redirect, one-time pairing
redirect, malformed CLI output와 rate limiting을 검증한다.

Switch 뒤 runtime evidence는 별도다. 네 장비에서 `tailscale status`, Orion에서
`tailscale serve status`, T3 loopback listener와 private launch Unix socket, 빈 Funnel
status를 확인하고, 실제 휴대폰 cellular network에서 `/launch`의 최초
pairing과 재접속을 시험해야 한다.

## 재검토 trigger

- T3가 Tailscale/OIDC identity를 직접 신뢰하는 stable authentication seam을 제공한다.
- T3가 browser session의 안전한 sliding refresh 또는 configurable expiry를 제공한다.
- Tailscale Serve configuration schema나 identity-header contract가 바뀐다.
- T3의 server-level Supervised default가 제공돼 remote session의 피해 반경을 줄일
  수 있다.
