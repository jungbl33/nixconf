usage() {
  cat <<'EOF'
Usage: grimoire-build [options] [--] [nix-build-args...]

Evaluate locally, copy only derivations to grimoire over SSH (ForwardAgent off),
build via grimoire's local UDS nix-daemon so --cores and --max-jobs are enforced
even for an untrusted user, and copy outputs back into the local Nix store.

Options:
  --host <ssh-host>      SSH host alias or user@host (default: GRIMOIRE_SSH_HOST or grimoire)
  --cores <1..28>        Build cores per job on grimoire (default: GRIMOIRE_CORES or 12)
  -j, --max-jobs <1..28> Concurrent build jobs on grimoire (default: GRIMOIRE_MAX_JOBS or 4)
  -o, --out-link <path>  Local GC-root symlink path (default: ./result)
  --no-link              Do not create a local result symlink
  --print-out-paths      Print local store output paths to stdout
  --dry-run              Show what grimoire would build without building or copying
  -L, --print-build-logs Stream build logs from grimoire
  -k, --keep-going       Keep building independent derivations after a failure
  -h, --help             Show this help message
EOF
}

validate_limit() {
  local flag="$1" value="$2"
  if [[ ! "$value" =~ ^[1-9][0-9]*$ ]] || [ "$value" -gt 28 ]; then
    printf 'grimoire-build: %s must be an integer between 1 and 28 (got: %s)\n' "$flag" "$value" >&2
    exit 2
  fi
}

validate_host() {
  local value="$1"
  if [ -z "$value" ] || [[ "$value" == -* ]] || [[ ! "$value" =~ ^[A-Za-z0-9._@:-]+$ ]]; then
    printf 'grimoire-build: invalid SSH host: %s\n' "$value" >&2
    exit 2
  fi
}

require_value() {
  local flag="$1" argc="$2"
  if [ "$argc" -lt 2 ]; then
    printf 'grimoire-build: %s requires a value\n' "$flag" >&2
    exit 2
  fi
}

sq() {
  local s="$1" q="'\"'\"'"
  printf "'%s'" "${s//\'/$q}"
}

ssh_host="${GRIMOIRE_SSH_HOST:-grimoire}"
cores="${GRIMOIRE_CORES:-12}"
max_jobs="${GRIMOIRE_MAX_JOBS:-4}"
out_link="result"
no_link=0
print_out_paths=0
dry_run=0
keep_going=0
remote_flags=()
eval_args=()

while [ "$#" -gt 0 ]; do
  case "$1" in
    -h | --help)
      usage
      exit 0
      ;;
    --host)
      require_value "$1" "$#"
      ssh_host="$2"
      shift 2
      ;;
    --host=*)
      ssh_host="${1#*=}"
      shift
      ;;
    --cores)
      require_value "$1" "$#"
      cores="$2"
      shift 2
      ;;
    --cores=*)
      cores="${1#*=}"
      shift
      ;;
    -j | --max-jobs)
      require_value "$1" "$#"
      max_jobs="$2"
      shift 2
      ;;
    --max-jobs=*)
      max_jobs="${1#*=}"
      shift
      ;;
    -j?*)
      max_jobs="${1#-j}"
      shift
      ;;
    -o | --out-link)
      require_value "$1" "$#"
      out_link="$2"
      no_link=0
      shift 2
      ;;
    --out-link=*)
      out_link="${1#*=}"
      no_link=0
      shift
      ;;
    -o?*)
      out_link="${1#-o}"
      no_link=0
      shift
      ;;
    --no-link)
      no_link=1
      shift
      ;;
    --print-out-paths)
      print_out_paths=1
      shift
      ;;
    --dry-run)
      dry_run=1
      shift
      ;;
    -L | --print-build-logs)
      remote_flags+=("--print-build-logs")
      shift
      ;;
    -k | --keep-going)
      keep_going=1
      remote_flags+=("--keep-going")
      shift
      ;;
    --store | --store=* | --eval-store | --eval-store=*)
      printf 'grimoire-build: %s is managed by grimoire-build\n' "${1%%=*}" >&2
      exit 2
      ;;
    --json)
      printf 'grimoire-build: --json is not supported; use --print-out-paths instead\n' >&2
      exit 2
      ;;
    --)
      shift
      eval_args+=("$@")
      break
      ;;
    *)
      eval_args+=("$1")
      shift
      ;;
  esac
done

validate_host "$ssh_host"
validate_limit "--cores" "$cores"
validate_limit "--max-jobs" "$max_jobs"
if [ "$no_link" -eq 0 ] && [ -z "$out_link" ]; then
  printf 'grimoire-build: --out-link must not be empty\n' >&2
  exit 2
fi

sock_parent="${TMPDIR:-/tmp}"
case "$sock_parent" in
  *[[:space:]]*) sock_parent="/tmp" ;;
esac
tmpdir="$(mktemp -d "$sock_parent/gb.XXXXXX")"
ctl="$tmpdir/s"
master_started=0

cleanup() {
  if [ "$master_started" -eq 1 ]; then
    ssh -S "$ctl" -O exit -- "$ssh_host" >/dev/null 2>&1 || true
  fi
  rm -rf -- "$tmpdir"
}
trap cleanup EXIT

# Open one multiplexed SSH session up front so 1Password prompts at most once
# across drv upload, remote UDS build, and copy-back, and fail fast if grimoire
# is powered off.
ssh \
  -fN -M -S "$ctl" \
  -o ControlPersist=no \
  -o ForwardAgent=no \
  -o ConnectTimeout=10 \
  -o ServerAliveInterval=15 \
  -o ServerAliveCountMax=3 \
  -- "$ssh_host" </dev/null >/dev/null
master_started=1

eval_json="$tmpdir/eval.json"
eval_err="$tmpdir/eval.err"
if ! nix build --no-link --dry-run --json "${eval_args[@]}" >"$eval_json" 2>"$eval_err"; then
  cat "$eval_err" >&2
  exit 1
fi

drv_file="$tmpdir/drvs"
jq -er '
  if (type != "array") or (length == 0) then
    error("no derivations evaluated")
  else
    [ .[] | if (type == "object") and (.drvPath | type == "string") and (.outputs | type == "object") and ((.outputs | length) > 0) then .drvPath else error("requires derivation installables") end ]
    | unique | .[]
  end
' "$eval_json" >"$drv_file"

drv_paths=()
while IFS= read -r line; do
  if [ -n "$line" ]; then
    drv_paths+=("$line")
  fi
done <"$drv_file"

target_file="$tmpdir/targets"
jq -er '.[] | "\(.drvPath)^\(.outputs | keys | join(","))"' "$eval_json" >"$target_file"

remote_targets=()
while IFS= read -r line; do
  if [ -n "$line" ]; then
    remote_targets+=("$line")
  fi
done <"$target_file"

expected_file="$tmpdir/expected-outputs"
jq -er '[ .[] | .outputs[] ] | unique | .[]' "$eval_json" >"$expected_file"

expected_outputs=()
while IFS= read -r line; do
  if [ -n "$line" ]; then
    expected_outputs+=("$line")
  fi
done <"$expected_file"

export NIX_SSHOPTS="-o ForwardAgent=no -o ControlMaster=no -o ControlPath=$ctl${NIX_SSHOPTS:+ $NIX_SSHOPTS}"
store_uri="ssh-ng://$ssh_host"

# Upload only content-addressed .drv and source closures (allowed for Trusted: 0).
nix copy --derivation --to "$store_uri" "${drv_paths[@]}"

# Invoke nix build over SSH so it talks to grimoire's local UDS nix-daemon.
# Unlike SSHStore (whose setOptions is a no-op), UDSRemoteStore sends
# Op::SetOptions, so grimoire enforces --cores and --max-jobs even for Trusted: 0.
remote_args=(
  nix
  --extra-experimental-features
  nix-command
  build
  --no-link
  --cores
  "$cores"
  --max-jobs
  "$max_jobs"
)
if [ "$dry_run" -eq 1 ]; then
  remote_args+=(--dry-run)
else
  remote_args+=(--print-out-paths)
fi
if [ "${#remote_flags[@]}" -gt 0 ]; then
  remote_args+=("${remote_flags[@]}")
fi
remote_args+=("${remote_targets[@]}")

remote_cmd=""
for arg in "${remote_args[@]}"; do
  remote_cmd+="${remote_cmd:+ }$(sq "$arg")"
done

if [ "$dry_run" -eq 1 ]; then
  ssh -S "$ctl" -o ForwardAgent=no -- "$ssh_host" "$remote_cmd"
  exit 0
fi

out_file="$tmpdir/out-paths"
build_rc=0
ssh -S "$ctl" -o ForwardAgent=no -- "$ssh_host" "$remote_cmd" >"$out_file" || build_rc=$?

out_paths=()
while IFS= read -r line; do
  if [ -n "$line" ]; then
    out_paths+=("$line")
  fi
done <"$out_file"

# `nix build --print-out-paths --keep-going` prints nothing on stdout when any
# target fails. Probe expected outputs so realized builds are still recovered
# (under -k) and cleaned up on grimoire.
if [ "$build_rc" -ne 0 ] && [ "$build_rc" -ne 255 ] && [ "${#out_paths[@]}" -eq 0 ] && [ "${#expected_outputs[@]}" -gt 0 ]; then
  probe_quoted=""
  for path in "${expected_outputs[@]}"; do
    probe_quoted+="${probe_quoted:+ }$(sq "$path")"
  done
  probe_cmd="for p in ${probe_quoted}; do [ -e \"\$p\" ] && printf '%s\\n' \"\$p\"; done"
  probe_rc=0
  ssh -S "$ctl" -o ForwardAgent=no -- "$ssh_host" "$probe_cmd" >"$out_file" </dev/null 2>/dev/null || probe_rc=$?
  if [ "$probe_rc" -eq 255 ]; then
    build_rc=255
  else
    while IFS= read -r line; do
      if [ -n "$line" ]; then
        out_paths+=("$line")
      fi
    done <"$out_file"
  fi
fi

copy_rc=0
if [ "${#out_paths[@]}" -gt 0 ] && [ "$build_rc" -ne 255 ] && { [ "$build_rc" -eq 0 ] || [ "$keep_going" -eq 1 ]; }; then
  nix copy \
    --no-check-sigs \
    --substitute-on-destination \
    --from "$store_uri" \
    "${out_paths[@]}" || copy_rc=$?
fi

# Remove only the outputs and .drv files we created on grimoire (preserving
# liveness checks and shared build toolchains for the rest of the club).
# Delete built outputs before .drv files with a fixed-point fallback so an
# alive .drv or cross-output reference never blocks freeing multi-GiB outputs.
# Run cleanup even when a remote build fails so uploaded .drv files and partial
# --keep-going outputs are not left behind on the shared host.
if [ "$build_rc" -ne 255 ]; then
  out_quoted=""
  for path in "${out_paths[@]}"; do
    out_quoted+="${out_quoted:+ }$(sq "$path")"
  done
  drv_quoted=""
  for path in "${drv_paths[@]}"; do
    drv_quoted+="${drv_quoted:+ }$(sq "$path")"
  done
  read -r -d '' delete_fn <<'EOF' || true
del_group() {
  [ "$#" -eq 0 ] && return 0
  nix-store --delete "$@" >/dev/null 2>&1 && return 0
  changed=1
  while [ "$changed" -eq 1 ]; do
    changed=0
    for p in "$@"; do
      if [ -e "$p" ] && nix-store --delete "$p" >/dev/null 2>&1; then
        changed=1
      fi
    done
  done
}
EOF
  delete_cmd="${delete_fn}
del_group ${out_quoted}
del_group ${drv_quoted}"
  ssh -S "$ctl" -o ForwardAgent=no -- "$ssh_host" "$delete_cmd" \
    </dev/null >/dev/null 2>&1 || true
fi

if [ "$copy_rc" -ne 0 ]; then
  exit "$copy_rc"
fi

if [ "$build_rc" -ne 0 ]; then
  if [ "$print_out_paths" -eq 1 ] && [ "$keep_going" -eq 1 ] && [ "${#out_paths[@]}" -gt 0 ]; then
    printf '%s\n' "${out_paths[@]}"
  fi
  exit "$build_rc"
fi

if [ "${#out_paths[@]}" -eq 0 ]; then
  printf 'grimoire-build: remote build produced no output paths\n' >&2
  exit 1
fi

if [ "$no_link" -eq 0 ]; then
  nix build --offline --out-link "$out_link" "${out_paths[@]}"
fi

if [ "$print_out_paths" -eq 1 ]; then
  printf '%s\n' "${out_paths[@]}"
fi
