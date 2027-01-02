# Orion 백업 운영·오프사이트 복제·복원 모의 훈련

Orion의 비대체 상태를 Vega와 Cloudflare R2로 이중 보관하고, 실제 장애가 나기 전에 워크스테이션에서 1Password 암호만으로 복원 가능성을 검증하는 운영 절차다.

## 1. 백업 구조와 일정

| 시각 (Asia/Seoul) | 호스트 | systemd 유닛 | 역할 |
| --- | --- | --- | --- |
| 매일 03:30 | `orion` | `restic-backups-orion-to-vega` | SQLite WAL 안전 스냅샷 생성 후 Vega append-only REST 서버(`http://vega:8000/orion`)로 암호화 업로드 |
| 매주 일 05:30 | `vega` | `restic-backups-orion-maintenance` | `/srv/restic/orion` 로컬 보관 주기 정리(`14d / 8w / 6m`) 및 5% 데이터 무결성 검사 |
| 매주 일 06:30 | `vega` | `restic-copy-orion-to-r2` | `/srv/restic/orion`의 최신 스냅샷 1개를 Cloudflare R2로 비파괴 `restic copy latest` 복제 |

- Orion의 HTTP 업로드 계정은 `--append-only`로 제한되어 있어 Orion이 손상되어도 Vega의 과거 스냅샷을 지울 수 없다.
- Vega→R2 복제는 `rclone sync`나 자동 `forget`/`prune` 없이 `restic copy latest`만 실행하므로, 정상 운영 중 Vega의 로컬 정리나 실수 삭제가 R2 스냅샷으로 전파되지 않으며 주 1개 최신 스냅샷만 복사해 R2 무료 10 GB 한도 안에서 장기간 유지한다.
- **위협 경계 주의**: Orion→Vega와 달리 Vega→R2는 서버 강제 append-only가 아니다. Cloudflare R2 API 토큰은 **Object Read & Write**(삭제·덮어쓰기 포함) 단위로만 발급되며 `restic copy` 자체도 `locks/` 아래 잠금 파일을 생성·삭제하므로, `r2-env`에 접근 가능한 수준으로 Vega 루트가 침해되면 해당 토큰으로 R2 사본도 삭제될 수 있다. Vega 루트 침해까지 차단하려면 Cloudflare 대시보드에서 `locks/`를 제외한 prefix(`orion/config`, `orion/data/`, `orion/index/`, `orion/keys/`, `orion/snapshots/`, 메일 저장소도 동일 5개)에 R2 Bucket Lock 규칙을 별도 설정해야 한다(대시보드 소유자 권한으로만 해제 가능하며 Vega의 R2 S3 토큰으로는 해제할 수 없다).

## 2. 백업 범위와 제외 정책

- **SQLite 스냅샷 (`/var/tmp/orion-backup-sqlite`)**: `t3-statev2.sqlite`(필수), `aven-db.sqlite`, `aven-sync-server.sqlite`, `bot-bus-bot.sqlite`, `bot-bus-bus.sqlite`를 각 소유 UID로 `.backup`해 WAL/SHM 손상 없이 복사한다.
- **파일 트리**: T3 attachments/settings/projects 및 `~/.local/share/t3code/workspaces/conversation`, `~/Documents`, `~/Projects`, `~/.codex/history.jsonl`(같은 폴더의 `auth.json` 제외), `bot-bus` 문서·Claude 메모리(`bot-bus`, `noctalia-jmap-mail-notifier`), `~/.config/systemd/user`(수동 `bot-bus-*` 유닛 및 `.d` 드롭인 포함), 공유 `skills`.
- **제외**: 인증 토큰·개인키·`.env*`·`*.age`·`node_modules`·`.venv`·`__pycache__`·`.ruff_cache`·`.mypy_cache`·`.pytest_cache`·`target`·`.direnv`·`.cache`·`~/Projects/cplings/build`.

## 3. Cloudflare R2 오프사이트 복제 최초 설정 (`vega`)

R2 설정 전에도 `restic-copy-orion-to-r2.service`는 `ConditionPathExists`로 조용히 건너뛰므로 기존 Vega 운영에 영향을 주지 않는다.

1. Cloudflare 대시보드 → **R2 Object Storage**에서 전용 버킷(예: `jungblee-orion-backup`)을 만든다.
2. **Manage R2 API Tokens → Create API token**에서 위 버킷 하나에만 **Object Read & Write** 권한을 부여한 토큰을 발급한다(이 권한은 객체 삭제를 포함하므로, Vega 루트 침해 시의 R2 삭제까지 막고 싶다면 §1의 선택 항목대로 `locks/`를 제외한 prefix에 R2 Bucket Lock 규칙을 별도 추가한다).
3. 발급된 버킷 URL(`s3:https://<account-id>.r2.cloudflarestorage.com/<bucket>/orion`), Access Key ID, Secret Access Key를 **1Password**에 저장한다.
4. `vega`를 최신 구성으로 전환한 뒤 아래 명령으로 R2 자격 증명을 저장하고 chunker 파라미터를 맞춘 저장소를 초기화한다:

```sh
sudo host-setup-restic-server --setup-r2
```

   - 암호 프롬프트는 비워 두어 기존 Orion 저장소 암호화 암호를 재사용하는 것을 권장한다(1Password 암호 1개로 Vega와 R2 모두 복원 가능).
5. 첫 오프사이트 복제를 실행하고 로그를 확인한다:

```sh
sudo systemctl start restic-copy-orion-to-r2.service
journalctl -u restic-copy-orion-to-r2.service -n 30 --no-pager
sudo host-setup-restic-server --status
```

## 4. 복원 모의 훈련 (`torvalds` 등 워크스테이션)

> **경고:** Orion의 루트 디스크(59 GiB)에는 3.6 GiB 이상의 스냅샷을 복원하지 않는다. 복원 훈련과 파일 추출은 반드시 여유 디스크가 충분한 워크스테이션(`torvalds`, `neumann`, `turing`)의 임시 디렉터리에서 수행한다.

워크스테이션에서는 Nushell·Bash 구분 없이 패키징된 단일 명령으로 Orion R2 복원(SQLite `PRAGMA integrity_check` + 핵심 6개 경로 검증 + 임시 디렉터리 자동 정리)과 Vega 메일 R2 암호 교차 확인을 한 번에 실행할 수 있다:

```sh
# Orion R2 복원 + SQLite 무결성 + Vega 메일 R2 복호화를 1Password 자격 증명만으로 한 번에 검증
backup-restore-drill

# 개별 실행이 필요할 때:
backup-restore-drill --orion        # Orion R2 복원·무결성만
backup-restore-drill --vega-mail    # Vega 메일 R2 복호화 확인만
```

`nixconf`가 없는 별도 복구 리눅스 머신(POSIX/Bash)에서 수동으로 수행할 때는 아래 원시 명령을 참고한다(`restic`과 `sqlite3`이 없으면 `nix shell nixpkgs#restic nixpkgs#sqlite`로 일시 실행).

### A. Vega Tailscale 저장소에서 복원 검증

```sh
# 1Password의 "Orion Restic Backup (vega)" 항목만 사용
export RESTIC_REPOSITORY="rest:http://orion:<HTTP_PASSWORD>@vega:8000/orion"
read -rs -p "Restic repo encryption password: " RESTIC_PASSWORD; echo
export RESTIC_PASSWORD

restic snapshots --latest 5
RESTORE_DIR="$(mktemp -d /tmp/orion-restore-drill.XXXXXX)"
restic restore latest --target "$RESTORE_DIR"
```

### B. Cloudflare R2 저장소에서 복원 검증 (Vega 동시 유실 시나리오)

```sh
# 1Password의 R2 항목 + Restic 저장소 암호화 암호 사용
export RESTIC_REPOSITORY="s3:https://<account-id>.r2.cloudflarestorage.com/<bucket>/orion"
export AWS_DEFAULT_REGION="auto"
read -r  -p "R2 Access Key ID: " AWS_ACCESS_KEY_ID
read -rs -p "R2 Secret Access Key: " AWS_SECRET_ACCESS_KEY; echo
read -rs -p "Restic repo encryption password: " RESTIC_PASSWORD; echo
export AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY RESTIC_PASSWORD

restic snapshots --latest 5
RESTORE_DIR="$(mktemp -d /tmp/orion-restore-drill.XXXXXX)"
restic restore latest --target "$RESTORE_DIR"
```

### C. 복원 결과 무결성 확인 및 정리

```sh
# 1) SQLite DB 무결성 확인 (모두 ok 출력 확인)
for db in "$RESTORE_DIR"/var/tmp/orion-backup-sqlite/*.sqlite; do
  printf '%s: ' "$(basename "$db")"
  sqlite3 "$db" 'PRAGMA integrity_check;'
done

# 2) 핵심 비대체 파일 존재 확인
ls -la \
  "$RESTORE_DIR/home/jungblee/Documents" \
  "$RESTORE_DIR/home/jungblee/Projects" \
  "$RESTORE_DIR/home/jungblee/.local/share/t3code/workspaces/conversation" \
  "$RESTORE_DIR/home/jungblee/.local/state/bot-bus/cases.md" \
  "$RESTORE_DIR/home/jungblee/.claude/projects/-home-jungblee--local-state-t3code-orion-projects-bot-bus/memory" \
  "$RESTORE_DIR/home/jungblee/.config/systemd/user"

# 3) 훈련 완료 후 임시 디렉터리와 환경 변수 즉시 정리
rm -rf -- "$RESTORE_DIR"
unset RESTIC_REPOSITORY RESTIC_PASSWORD AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_DEFAULT_REGION RESTORE_DIR
```

## 5. Vega 메일(`vega-mail`) Cloudflare R2 복원 절차 및 자동 드릴

Vega 메일(`mx.jungbl33.com`, Stalwart 1.x + Bulwark)은 매일 `03:45 KST`에 Stalwart를 잠시 멈추고 NVMe RocksDB(`/var/lib/stalwart/db`)·HDD FileSystem BlobStore(`/srv/stalwart/blobs`)·Bulwark 상태(`/var/lib/bulwark`)를 한 시점으로 묶어 `/srv/restic/vega-mail`에 백업한 뒤, 매일 `04:00 KST`에 Cloudflare R2(`<bucket>/vega-mail`)로 비파괴 `restic copy latest` 복제한다.

매일 `04:15 KST`에 `restic-backups-vega-mail-maintenance.service`가 Stalwart를 중지하지 않고 로컬 저장소의 오래된 스냅샷을 정리하고 데이터의 5%를 검증한다. 일별 14개·주별 8개·월별 6개를 보관하며, 마지막 성공 시각은 `http://vega:9108/health.json`의 `markers.mail_maintenance_last_success`에서 확인할 수 있다.

### A. 필요한 키와 Vega 밖 보관 위치

Vega가 완전히 유실되었을 때 R2 사본에서 메일을 되살려 읽는 데 **실제로 필요한 키는 딱 2종**이다:

| 키 | Vega 위치 | Vega 밖 보관 위치 | 재발급 가능 여부 |
| --- | --- | --- | --- |
| Cloudflare R2 API Credential + 버킷 URL (`s3:https://<account-id>.r2.cloudflarestorage.com/<bucket>/vega-mail`) | `/var/lib/vega-restic-secrets/r2-env`, `r2-mail-repository` | 1Password `Cloudflare R2 Backup (jungbl33-backups)` | 가능 (Cloudflare 대시보드, 외부 이메일 계정) |
| 메일 restic 저장소 암호 (`r2-mail-password`, `mail-restic-password`와 동일) | `/var/lib/vega-restic-secrets/r2-mail-password` | 1Password 비밀번호 항목 | **불가** (분실 시 R2 백업 복호화 불가) |

- **복구에 불필요한 Vega 전용 키**: `stalwart-admin-password`(기동 시 임의의 `STALWART_RECOVERY_ADMIN` 환경변수로 대체 가능), `bulwark-session-secret`(웹메일 쿠키 서명키, 새 호스트에서 재발급), `/var/lib/acme/mx.jungbl33.com/*`(Let's Encrypt 재발급).
- **계정 인증**: 복원된 RocksDB 안에 기존 계정·앱 비밀번호·Orion `mail.token`이 그대로 들어 있으며, 설령 계정 비밀번호를 모두 잃어도 새 `STALWART_RECOVERY_ADMIN`으로 복구 모드에서 새 API 키를 발급하거나 비밀번호를 재설정할 수 있다.

### B. 한계와 주의 사항

1. **Vega 위의 자동 드릴은 1Password 복사본을 검증하지 않는다**: 아래 주간 자동 드릴(`vega-mail-r2-restore-drill.timer`)은 Vega 자신의 키로 실행되므로 R2 스냅샷의 복원 가능성과 메일 본문 무결성은 입증하지만, **재발급이 불가능한 `mail-restic-password`가 1Password에 정확히 들어 있어 Vega 없이도 열리는지**는 입증하지 않는다. 노트북(`torvalds`)에서는 Nushell에서 `backup-restore-drill --vega-mail`(또는 Orion 복원까지 함께 `backup-restore-drill`) 한 줄로 바로 확인할 수 있다. 별도 복구 머신(POSIX/Bash)에서는 아래 원시 명령을 사용한다:

```sh
# 1Password의 R2 항목 + 메일 restic 비밀번호만 사용
export RESTIC_REPOSITORY="s3:https://<account-id>.r2.cloudflarestorage.com/<bucket>/vega-mail"
export AWS_DEFAULT_REGION="auto"
read -r  -p "R2 Access Key ID: " AWS_ACCESS_KEY_ID
read -rs -p "R2 Secret Access Key: " AWS_SECRET_ACCESS_KEY; echo
read -rs -p "Mail restic password (1Password): " RESTIC_PASSWORD; echo
export AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY RESTIC_PASSWORD

restic --no-cache snapshots --latest 3 --no-lock
unset RESTIC_REPOSITORY RESTIC_PASSWORD AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_DEFAULT_REGION
```

2. **목표 복구 시점(RPO)은 24시간이다**: 메일 백업과 R2 복제는 매일 새벽 `03:45`·`04:00 KST`에 1회 실행되므로, 마지막 성공한 R2 복제 이후 수신되거나 분류된 메일은 Vega 유실 시 R2 사본에 포함되지 않는다(복제 지연이나 실패가 겹치면 실제 손실 구간은 24시간을 넘을 수 있다).

### C. Vega 없이 새 Linux 머신(또는 격리 공간)에서 R2 메일 사본 복원·열람

복원된 RocksDB는 자신이 실제 `mx.jungbl33.com` 서버라고 믿고 SMTP2GO 릴레이(`MtaRoute`), ACME/인증서, 수신 리스너(`25/465/993/4190`), `/srv/stalwart/blobs` 경로를 그대로 들고 있다. 따라서 **반드시 외부 네트워크와 호스트 DNS IPC가 차단된 격리 공간에서 먼저 릴레이·인증서·비-HTTP 리스너를 제거**한 뒤 로컬 JMAP으로 열람해야 한다.

```sh
# 1) 1Password의 R2 항목 + 메일 restic 비밀번호를 다시 설정한 뒤 최신 스냅샷 ID를 고정해 복원
export RESTIC_REPOSITORY="s3:https://<account-id>.r2.cloudflarestorage.com/<bucket>/vega-mail"
export AWS_DEFAULT_REGION="auto"
read -r  -p "R2 Access Key ID: " AWS_ACCESS_KEY_ID
read -rs -p "R2 Secret Access Key: " AWS_SECRET_ACCESS_KEY; echo
read -rs -p "Mail restic password (1Password): " RESTIC_PASSWORD; echo
export AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY RESTIC_PASSWORD

RESTORE_DIR="$(mktemp -d /tmp/vega-mail-restore.XXXXXX)"
SNAP_ID="$(restic --no-cache --no-lock snapshots --latest 1 --json | jq -r '.[-1].id')"
restic --no-cache --no-lock restore "$SNAP_ID" --target "$RESTORE_DIR"
unset AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY RESTIC_PASSWORD RESTIC_REPOSITORY AWS_DEFAULT_REGION

# 2) 복원된 RocksDB를 가리키는 최소 stalwart.json 생성
cat >"$RESTORE_DIR/stalwart.json" <<EOF
{"@type":"RocksDb","path":"$RESTORE_DIR/var/lib/stalwart/db"}
EOF

# 3) 에어갭(PrivateNetwork=yes, /etc/resolv.conf=/dev/null, 복원 blobs 읽기 전용 바인드) 안에서
#    vega-mail-restore-drill verify(또는 동일 JMAP 관리 API)로 릴레이·인증서·비-HTTP 리스너 삭제,
#    임의의 STALWART_RECOVERY_ADMIN="admin:<새 암호>"로 1회용 읽기 전용 ApiKey 발급,
#    STALWART_PUBLIC_URL="http://127.0.0.1:8081" 기동 후 JMAP으로 메일·blob 열람.
#    (STALWART_PUBLIC_URL을 바꾸지 않으면 /jmap/session이 실제 mx.jungbl33.com을 반환한다.)

# 4) 열람이 끝나면 임시 복원본 즉시 삭제
rm -rf -- "$RESTORE_DIR"
```

- **새 호스트에 메일 서버 전체를 정식 재구축하는 경우**: 새 호스트의 `/var/lib/stalwart/db`와 `/srv/stalwart/blobs`(및 선택적으로 `/var/lib/bulwark`)에 위 스냅샷을 복원하고 `stalwart:stalwart` 소유권을 맞춘 뒤, `hosts/vega/mail.nix`로 시스템을 전환하고 `sudo host-setup-mail --init`으로 새 로컬 시크릿(`stalwart-admin-password`, `bulwark-session-secret`, 로컬 restic 암호)과 ACME TLS 인증서(`mx.jungbl33.com`)를 재발급한다.

### D. 주간 자동 R2 복원 드릴 (`vega`, 매주 일 04:30 KST)

`vega`는 매주 일요일 `04:30 KST`에 `vega-mail-r2-restore-drill.timer`를 자동 실행한다(임시 작업 공간은 60 GB NVMe 루트가 아니라 2 TB HDD `/srv/vega-mail-r2-drill`을 사용하며, 복원 크기 상한 10 GiB·여유 공간 20 GiB 하한을 먼저 확인한다):

1. `vega-mail-r2-restore-drill-fetch.service`: 라이브 `/srv/restic`·`/srv/stalwart`·`/var/lib/stalwart`·`/var/lib/bulwark`·`/var/lib/acme`·`/var/lib/vega-mail-secrets`를 `InaccessiblePaths`로 마스킹한 채 Cloudflare R2 메일 버킷(`s3:https://<account-id>.r2.cloudflarestorage.com/<bucket>/vega-mail`)에서만 최신 스냅샷의 전체 ID를 고정해 `/srv/vega-mail-r2-drill/restore`로 복원하고 전용 비권한 계정 `stalwart-drill`에 소유권을 넘긴다.
2. `vega-mail-r2-restore-drill-verify.service`: **`PrivateNetwork=true`(`lo` 전용)** + `PrivateIPC=true` + `ProtectProc=invisible` + `/dev/null:/etc/resolv.conf` + 호스트 IPC 소켓(`/run/systemd/resolve`, `/run/nscd`, `/run/dbus`, `/run/tailscale`) 마스킹 + `TemporaryFileSystem=/srv/stalwart:ro` + 복원 R2 blob 읽기 전용 바인드 마운트 안에서 전용 계정 `stalwart-drill`로 기동한다. 임의의 `STALWART_RECOVERY_ADMIN`으로 복구 모드 진입 → `MtaRoute`·`Certificate`·`AcmeProvider`·비-HTTP `NetworkListener` 삭제 및 1회용 읽기 전용 `ApiKey` 발급 → 일반 HTTP/JMAP 모드로 기동해 실제 `Mailbox/get`·`Email/query`·`Email/get`·RFC822 `downloadUrl` 본문 크기와 헤더까지 검증한 뒤, **임시 복원본 삭제 성공을 먼저 확인하고 나서야** 성공 상태를 기록한다(중단·실패 시 `vega-mail-r2-restore-drill-cleanup.service`가 `OnFailure`로 정리하며 부팅 시 `systemd-tmpfiles` `R!`/`r!` 규칙이 잔여물을 비운다).
3. 성공 시각(`markers.mail_r2_restore_drill_last_success`), 비민감 요약(`r2_restore_drill`), 재부팅 후에도 남는 최근 시도 결과(`r2_restore_drill_last_attempt`: 시도 시각·단계·성공/실패·정리 완료 여부·오류 코드, 메일 제목/본문/키 제외), 유닛·타이머 상태는 `http://vega:9108/health.json`에 노출되며, Orion의 매일 `08:20` 정기 점검이 실패·정리 실패·8일 초과 미갱신을 자동 경고한다.

## 6. 운영 체크포인트

- **Vega Tailscale 키 만료 해제**: Tailscale Admin Console → **Machines → `vega`**에서 **Disable key expiry**를 켜 두어야 키 만료로 03:30 백업과 05:00 캐시 접근이 동시에 끊기지 않는다.
- **일일 점검**: 매일 08:20 T3 브리핑이 `journalctl -u restic-backups-orion-to-vega.service` 최근 28시간 기록, `http://vega:9108/health.json`(매일 03:45 메일 백업·04:00 R2 복제·04:15 저장소 유지보수(`restic-backups-vega-mail-maintenance.service`, `markers.mail_maintenance_last_success`)·매주 일 04:30 R2 복원 드릴·ACME 타이머), Orion 루트 디스크 8 GiB 미만 여부를 자동 점검한다.
- **1Password 보관 확인**: Vega와 Orion이 동시에 유실되어도 복원하려면 1Password에 ① Orion restic 저장소 암호, ② 메일 restic 저장소 암호(`mail-restic-password`), ③ R2 버킷 URL·Access Key ID·Secret Access Key가 남아 있어야 한다.
