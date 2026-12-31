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

워크스테이션에서 1Password에 보관한 자격 증명만 사용해 아래 절차를 수행한다(`restic`과 `sqlite3`이 없으면 `nix shell nixpkgs#restic nixpkgs#sqlite`로 일시 실행).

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

## 5. 운영 체크포인트

- **Vega Tailscale 키 만료 해제**: Tailscale Admin Console → **Machines → `vega`**에서 **Disable key expiry**를 켜 두어야 키 만료로 03:30 백업과 05:00 캐시 접근이 동시에 끊기지 않는다.
- **일일 점검**: 매일 08:20 T3 브리핑이 `journalctl -u restic-backups-orion-to-vega.service` 최근 28시간 기록과 Orion 루트 디스크 8 GiB 미만 여부를 자동 점검한다.
- **1Password 보관 확인**: Vega와 Orion이 동시에 유실되어도 복원하려면 1Password에 ① restic 저장소 암호화 암호, ② R2 버킷 URL·Access Key ID·Secret Access Key가 남아 있어야 한다.
