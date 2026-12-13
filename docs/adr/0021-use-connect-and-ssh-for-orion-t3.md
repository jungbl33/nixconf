# ADR 0021: Orion T3는 Connect와 SSH를 사용한다

- 상태: Accepted
- 날짜: 2026-11-24
- 대체: [ADR 0011](0011-adopt-tailnet-ingress-for-orion-t3.md)의 T3 전용 Serve와 pairing broker

T3 Connect는 여러 기기에서 Orion의 기존 환경을 열고 앱에서 인증을 관리한다.
관리와 장애 복구는 기존 외부 SSH와 loopback tunnel을 사용한다. T3 backend는 같은
Orion desktop이 소유하며 브라우저, DB, 데이터베이스 식별자와 exporter cursor는
계속 같은 상태 경로에 둔다. Tailscale은 장비 간 연결과 exit node를 담당한다.

### 보완 (2026-12-13): 호스트 간 T3 Link tailnet HTTPS 경로

ADR 0011의 자체 Serve/pairing broker는 여전히 폐기 상태를 유지하되, 4대 호스트 간
직접 위임(peer Link)을 위해 `profiles/t3-setup.nix`가 Tailscale 인터페이스(`tailscale0`)
전용 Caddy 가상 호스트 `https://t3.<host>.tailscale.jungbl33.com`에서 각 호스트의
loopback T3 리스너(`orion:39773`, 워크스테이션 `3773`)로 프록시한다. 따라서 현재
경로는 다음 세 가지로 역할을 분리한다:

- **T3 Connect(아웃바운드 터널):** 데스크톱/모바일 클라이언트 일반 접속
- **T3 Link(`tailscale0` TCP 443):** 양쪽 UI의 **Settings → Labs → Linked environments**가
  활성화된 관리 호스트 간 직접 peer 위임
- **SSH loopback 포워딩:** 터널·키링 장애 시 독립 복구 경로

T3의 쿠키와 pairing을 자체 코드에서 관리하는 비용이 줄어든다. Connect에 장애가
나면 SSH forwarding을 지원하는 클라이언트가 필요하다.

재부팅 때 비공개 등록을 선택한 Orion은 agenix로 전달한 암호를 사용해 기존 로그인
키링을 연다. 미등록 구성에서는 관리자가 직접 암호를 입력한다. 자동 해제는 기존
키링의 영속 login/default collection을 확인하는 GNOME D-Bus API에 의존하며,
암호 파일과 해제된 키링은 같은 사용자 권한 범위에 있다. 관리자는 독립 복구 키를
보관한다.

## 재검토 trigger

- T3 Connect relay 또는 터널 계약이 중단되거나 자체 tailnet ingress가 다시 필요해진다.
- GNOME Keyring D-Bus 자동 해제 경로가 upstream 변경으로 깨지거나 더 좁은 secret
  격리 경계가 가능해진다.
- Orion에서 SSH 외의 무인 복구 경로가 요구된다.

[운영 절차](../t3-operations.md)
