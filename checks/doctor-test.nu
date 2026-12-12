# Pure unit tests for doctor helpers, executed with `-I scripts`.

source doctor/common.nu
source doctor/t3.nu
source doctor/theme-formats.nu
source doctor/theme-pipeline.nu
source doctor/workstation.nu
source doctor/orion.nu

def assert-true [cond: bool, label: string] {
  if not $cond {
    error make { msg: $"doctor-test assertion failed: [($label)]" }
  }
}

def assert-eq [actual: any, expected: any, label: string] {
  if $actual != $expected {
    error make {
      msg: $"doctor-test assertion failed: [($label)] expected ($expected | to nuon), got ($actual | to nuon)"
    }
  }
}

def named-observation [checks: list<record>, name: string] {
  let matches = ($checks | where name == $name)
  assert-eq ($matches | length) 1 $"expected one observation named ($name)"
  $matches | first
}

def replace-required [text: string, old: string, new: string] {
  assert-true ($text | str contains $old) $"replace-required missing substring ($old | to nuon)"
  $text | str replace $old $new
}

def test-process-and-t3-contracts [] {
  let electron = "/nix/store/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa-electron-unwrapped-44.9.3/libexec/electron/electron"
  let desktop = "/nix/store/bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb-t3code-0.1.7-desktop/libexec/t3code/apps/desktop"
  let native_argv = [$electron "--password-store=gnome-libsecret" $desktop]
  assert-true (t3-native-process-valid $electron $native_argv) "native t3 process valid"
  assert-true (t3-native-process-valid $electron ($native_argv ++ ["--enable-features=UseOzonePlatform"])) "native t3 process valid with ozone"
  assert-true (t3-native-process-valid $electron [($native_argv | str join " ")]) "native t3 process valid joined argv"
  let invalid_native_processes = [
    { executable: "/tmp/electron", argv: ["/tmp/electron" "--password-store=gnome-libsecret" $desktop] }
    { executable: $electron, argv: [$electron "--password-store=basic" $desktop] }
    { executable: $electron, argv: [$electron "--enable-features=UseOzonePlatform" $desktop] }
    { executable: $electron, argv: ($native_argv ++ ["--password-store=basic"]) }
    { executable: $electron, argv: [$electron $desktop] }
    { executable: $electron, argv: [$electron "--password-store=gnome-libsecret" "/tmp/apps/desktop"] }
    { executable: $electron, argv: ($native_argv ++ ["--no-sandbox"]) }
    { executable: $electron, argv: [] }
  ]
  assert-true (not ($invalid_native_processes | any { |row| t3-native-process-valid $row.executable $row.argv })) "invalid native t3 processes rejected"

  let bash = "/nix/store/cccccccccccccccccccccccccccccccc-bash-5.3p9/bin/bash"
  let runner = "/nix/store/dddddddddddddddddddddddddddddddd-t3-orion/bin/t3-orion"
  assert-true (t3-runner-process-valid $bash [$bash $runner]) "t3 runner process valid"
  assert-true (not (t3-runner-process-valid $bash [$bash "/tmp/t3-orion"])) "t3 runner outside store rejected"
  assert-true (not (t3-runner-process-valid $electron $native_argv)) "native process not accepted as runner"
}

def test-jj-signing-and-agent [] {
  assert-eq $jj_expected_sign_on_push $env.NIXCONF_EXPECTED_JJ_SIGN_ON_PUSH "jj sign-on-push matches evaluated Nix config"
  assert-eq $orion_ssh_host $env.NIXCONF_EXPECTED_ORION_SSH_HOST "orion ssh host matches evaluated Nix config"
  assert-eq (jj-publication-signing-observation ["--config" $"revsets.git-sign-on-push='($jj_expected_sign_on_push)'"]).status "PASS" "jj signing pass"
  assert-eq (jj-publication-signing-observation ["--config" "revsets.git-sign-on-push=\"none()\""]).status "FAIL" "jj signing disabled fail"
  assert-eq (jj-publication-signing-observation ["--config" "revsets.git-sign-on-push=\"~signed() & mine()\""]).status "FAIL" "jj signing unmerged history fail"
  assert-eq (jj-publication-signing-observation ["--config-file" "/nonexistent/nixconf-jj-config"]).status "UNPROVEN" "jj signing unreadable unproven"

  assert-true (agent-exposes-signing-key "ssh-ed25519 AAAAC3NzaTestBlob user@host\n" "ssh-ed25519 AAAAC3NzaTestBlob") "agent exact key with comment passes"
  assert-true (not (agent-exposes-signing-key "ssh-ed25519 AAAAC3NzaTestBlobExtra user@host\n" "ssh-ed25519 AAAAC3NzaTestBlob")) "agent prefix substring rejected"
  assert-true (not (agent-exposes-signing-key "ssh-ed25519 AAAAC3NzaOther ssh-ed25519 AAAAC3NzaTestBlob\n" "ssh-ed25519 AAAAC3NzaTestBlob")) "agent comment-spoofed key rejected"

  let valid_inhibitor = ([{ who: "noctalia", comm: "noctalia", what: "sleep", why: "Lock before sleep", mode: "delay" }] | to json)
  let multi_what_inhibitor = ([{ who: "Noctalia", comm: "noctalia", what: "sleep:handle-lid-switch", why: "Lock before sleep", mode: "delay" }] | to json)
  let idle_only_inhibitor = ([{ who: "noctalia", comm: "noctalia", what: "idle", why: "Lock before sleep", mode: "delay" }] | to json)
  let block_mode_inhibitor = ([{ who: "noctalia", comm: "noctalia", what: "sleep", why: "Lock before sleep", mode: "block" }] | to json)
  let split_inhibitor = ([
    { who: "noctalia", comm: "noctalia", what: "idle", why: "Keep awake", mode: "delay" }
    { who: "other", comm: "app", what: "sleep", why: "Lock before sleep", mode: "delay" }
  ] | to json)
  let valid_parsed = (parse-systemd-inhibitors $valid_inhibitor)
  assert-true ($valid_parsed.ok and (has-noctalia-sleep-inhibitor-entries $valid_parsed.entries)) "noctalia sleep delay inhibitor matches"
  let multi_parsed = (parse-systemd-inhibitors $multi_what_inhibitor)
  assert-true ($multi_parsed.ok and (has-noctalia-sleep-inhibitor-entries $multi_parsed.entries)) "noctalia compound what inhibitor matches"
  let idle_parsed = (parse-systemd-inhibitors $idle_only_inhibitor)
  assert-true ($idle_parsed.ok and not (has-noctalia-sleep-inhibitor-entries $idle_parsed.entries)) "idle-only inhibitor with sleep reason rejected"
  let block_parsed = (parse-systemd-inhibitors $block_mode_inhibitor)
  assert-true ($block_parsed.ok and not (has-noctalia-sleep-inhibitor-entries $block_parsed.entries)) "non-delay inhibitor rejected"
  let split_parsed = (parse-systemd-inhibitors $split_inhibitor)
  assert-true ($split_parsed.ok and not (has-noctalia-sleep-inhibitor-entries $split_parsed.entries)) "split-entry inhibitor rejected"
  let empty_parsed = (parse-systemd-inhibitors "[]")
  assert-true ($empty_parsed.ok and not (has-noctalia-sleep-inhibitor-entries $empty_parsed.entries)) "empty inhibitor list is valid JSON without entry"
  assert-true (not (parse-systemd-inhibitors "not-json").ok) "malformed inhibitor JSON rejected"
  assert-true (not (parse-systemd-inhibitors "{}").ok) "non-list inhibitor JSON rejected"
}

def test-file-guards-and-exit-codes [tmp: string] {
  let pass = (observation "pass" "PASS" "fixture")
  let skip = (observation "skip" "SKIP" "fixture")
  let fail = (observation "fail" "FAIL" "fixture")
  let unproven = (observation "unproven" "UNPROVEN" "fixture")

  assert-eq (read-runtime-text $env.NIXCONF_MISSING_RUNTIME_PATH).state "absent" "runtime text absent"
  assert-eq (read-runtime-text $env.NIXCONF_BROKEN_RUNTIME_LINK).state "unsafe" "runtime text symlink unsafe"

  # Exercise the shared binary/NUL read boundary directly and with an accepting validator.
  let binary_path = ($tmp | path join "binary")
  for bytes in [0x[ff fe 81] 0x[61 00 62]] {
    $bytes | save --raw --force $binary_path
    assert-eq (read-runtime-text $binary_path).state "invalid" "read-runtime-text rejects invalid UTF-8 and NUL bytes"
    assert-eq (inspect-rendered-file $binary_path { |_| error make { msg: "validator must not be invoked on invalid read" } }).state "invalid" "inspect-rendered-file rejects NUL before invoking validator"
  }

  # Permissive JSON (unquoted keys / trailing commas) must be rejected at strict boundaries.
  let json5_path = ($tmp | path join "doctor-json5.json")
  "{a: 1,}\n" | save --force $json5_path
  assert-eq (inspect-guarded-json-record $json5_path).state "invalid" "strict guarded json rejects unquoted keys and trailing commas"
  assert-eq (inspect-guarded-json-record --permissive $json5_path).state "ok" "permissive guarded json accepts JSONC"
  assert-true (not (parse-tailscale-serve-config "{Web: {}, AllowFunnel: {},}").ok) "serve config rejects non-strict JSON"

  let bad_toml_path = ($tmp | path join "doctor-invalid.toml")
  "not = [valid toml\n" | save --force $bad_toml_path
  assert-eq (inspect-guarded-toml-record $bad_toml_path).state "invalid" "guarded toml invalid syntax"

  let bad_yaml_path = ($tmp | path join "doctor-invalid.yml")
  "a: [unclosed\n" | save --force $bad_yaml_path
  assert-eq (inspect-guarded-yaml-record $bad_yaml_path).state "invalid" "guarded yaml invalid syntax"
  let scalar_yaml_path = ($tmp | path join "doctor-scalar.yml")
  "7\n" | save --force $scalar_yaml_path
  assert-eq (inspect-guarded-yaml-record $scalar_yaml_path).state "invalid" "guarded yaml scalar rejected"
  let valid_yaml_path = ($tmp | path join "doctor-valid.yml")
  "gui:\n  theme: {}\n" | save --force $valid_yaml_path
  assert-eq (inspect-guarded-yaml-record $valid_yaml_path).state "ok" "guarded yaml mapping accepted"
  assert-true (not (parse-yaml-record "- item\n").ok) "parse-yaml-record rejects sequence"
  assert-true (not (parse-yaml-record "").ok) "parse-yaml-record rejects empty document"
  assert-true (not (parse-tailscale-serve-config 0x[ff fe]).ok) "parse-tailscale-serve-config rejects binary input"
  let dir_link = ($tmp | path join "symlink-to-dir")
  ^ln -s $tmp $dir_link
  assert-eq (read-runtime-text --allow-symlink $dir_link).state "unsafe" "read-runtime-text --allow-symlink rejects symlink to directory"
  assert-eq (read-runtime-text --allow-symlink $env.NIXCONF_BROKEN_RUNTIME_LINK).state "unsafe" "read-runtime-text --allow-symlink rejects dangling symlink"

  let gtk_rendered = (inspect-rendered-file $env.NIXCONF_GTK_SETTINGS_FIXTURE { |text| gtk-settings-valid $text })
  assert-eq $gtk_rendered.state "ok" "inspect-rendered-file accepts regular file"
  let gtk_symlink_rendered = (inspect-rendered-file $env.NIXCONF_GTK_SETTINGS_LINK { |text| gtk-settings-valid $text })
  assert-eq $gtk_symlink_rendered.state "unsafe" "inspect-rendered-file rejects symlink as unsafe"
  let broken_rendered = (inspect-rendered-file $env.NIXCONF_BROKEN_RUNTIME_LINK { |text| true })
  assert-eq $broken_rendered.state "unsafe" "inspect-rendered-file flags dangling symlink as unsafe"
  let missing_rendered = (inspect-rendered-file $env.NIXCONF_MISSING_RUNTIME_PATH { |text| true })
  assert-eq $missing_rendered.state "absent" "inspect-rendered-file absent file"
  let invalid_rendered = (inspect-rendered-file $env.NIXCONF_GTK_SETTINGS_FIXTURE { |text| false })
  assert-eq $invalid_rendered.state "invalid" "inspect-rendered-file flags failing validator as invalid"

  let missing_strict_json = (strict-json-object-inspection $env.NIXCONF_MISSING_RUNTIME_PATH)
  assert-eq $missing_strict_json.state "absent" "strict-json-object-inspection absent state"
  let broken_strict_json = (strict-json-object-inspection $env.NIXCONF_BROKEN_RUNTIME_LINK)
  assert-eq $broken_strict_json.state "unsafe" "strict-json-object-inspection symlink unsafe state"
  assert-true (not $broken_strict_json.ok) "strict-json-object-inspection marks dangling symlink not ok"
  let ok_json_path = ($tmp | path join "strict-ok.json")
  "{}\n" | save --force $ok_json_path
  let no_jq_strict = (with-env { PATH: $env.NIXCONF_DOCTOR_NO_T3_BIN } {
    strict-json-object-inspection $ok_json_path
  })
  assert-eq $no_jq_strict.state "jq-absent" "strict-json-object-inspection jq-absent state"

  let gtk_store_inspection = (inspect-store-projection
    $env.NIXCONF_GTK_SETTINGS_LINK
    { |text| gtk-settings-valid $text })
  assert-true $gtk_store_inspection.ok "store projection symlink accepted"
  assert-eq (store-backed-selector-observation "fixture" [$gtk_store_inspection]).status "PASS" "store selector pass"
  let unlinked_store_inspection = (inspect-store-projection
    $env.NIXCONF_GTK_SETTINGS_FIXTURE
    { |text| gtk-settings-valid $text })
  assert-true (not $unlinked_store_inspection.ok) "unlinked store file rejected as projection"
  let missing_store_inspection = (inspect-store-projection
    $env.NIXCONF_MISSING_RUNTIME_PATH
    { |text| gtk-settings-valid $text })
  assert-eq (store-backed-selector-observation "fixture" [$missing_store_inspection]).status "FAIL" "missing store selector fail"

  let bad_observation = try { observation "typo" "PAS" "fixture"; false } catch { true }
  let bad_result = try { result-exit-code [$pass $fail { status: "PAS" }]; false } catch { true }
  assert-true $bad_observation "observation rejects unknown status"
  assert-true $bad_result "exit calculation rejects unknown status even alongside FAIL"
  assert-eq (result-exit-code [$pass $skip]) 0 "exit code pass/skip"
  assert-eq (result-exit-code [$pass $unproven]) 2 "exit code unproven"
  assert-eq (result-exit-code [$pass $fail $unproven]) 1 "exit code fail"
}

def test-service-and-tailscale-contracts [] {
  assert-true (service-state-failed { active: "activating", service_result: "exit-code" }) "activating exit-code service_result is failed"
  assert-true (service-state-failed { active: "failed", service_result: "success" }) "active=failed is failed"
  assert-true (not (service-state-failed { active: "active", service_result: "success" })) "active/success is not failed"
  assert-true (not (service-state-failed { active: "inactive", service_result: "" })) "inactive empty result is not failed"

  assert-true (helix-health-confirms-tools "nixd: /bin/nixd\nnixfmt: /bin/nixfmt") "helix health confirms tools"
  assert-true (not (helix-health-confirms-tools "nixd: not found\nnixfmt: not found")) "helix health rejects missing tools"
  assert-true (not (has-enrolled-fingerprint "no fingers enrolled")) "no fingerprint"
  assert-true (not (has-enrolled-fingerprint " - unexpected")) "unknown bullet name rejected"
  assert-true (not (has-enrolled-fingerprint "Note: right-index-finger is not enrolled")) "prose mention outside bullet row rejected"
  assert-true (has-enrolled-fingerprint "Fingerprints for user jungblee:\n - #0: right-index-finger\n") "enrolled fingerprint"

  let orion_serve = {
    TCP: { "7297": { HTTPS: true } }
    Web: { "orion.example.ts.net:7297": { Handlers: {
      "/": { Proxy: "unix:/run/rex/serve.sock" }
    } } }
  }
  assert-true (t3-port-absent-from-serve {}) "empty serve has no t3 port"
  assert-true (t3-port-absent-from-serve $orion_serve) "orion serve has no t3 port"
  let old_root = { Web: { "orion.example.ts.net:443": { Handlers: {
    "/": { Proxy: "http://127.0.0.1:39773" }
  } } } }
  let insecure_root = { Web: { "orion.example.ts.net:443": { Handlers: {
    "/": { Proxy: "https+insecure://127.0.0.1:39773" }
  } } } }
  let uppercase_root = { Web: { "orion.example.ts.net:443": { Handlers: {
    "/": { Proxy: "HTTP://LOCALHOST:39773/" }
  } } } }
  assert-true (not (t3-port-absent-from-serve $old_root)) "top-level serve with t3 port rejected"
  assert-true (not (t3-port-absent-from-serve $insecure_root)) "https+insecure serve with t3 port rejected"
  assert-true (not (t3-port-absent-from-serve $uppercase_root)) "case-insensitive serve with t3 port rejected"
  assert-true (not (t3-port-absent-from-serve { Foreground: { fixture: $old_root } })) "foreground serve with t3 port rejected"
  assert-true (not (t3-port-absent-from-serve "bad")) "malformed scalar serve config fails closed"
  assert-true (t3-port-absent-from-serve { Services: { rex: $orion_serve } }) "other service allowed"
  for target in ["39773" "localhost:39773" "127.0.0.1:39773" "[::1]:39773" "http://localhost:39773/" "https://[::1]:39773/api" "h2c://127.0.0.1:39773"] {
    let web = { Web: { host: { Handlers: { "/": { Proxy: $target } } } } }
    let tcp = { TCP: { "443": { TCPForward: $target } } }
    assert-true (not (t3-port-absent-from-serve { Services: { app: $web } })) $"service web ($target)"
    assert-true (not (t3-port-absent-from-serve { Foreground: { s: { Services: { app: $tcp } } } })) $"service tcp ($target)"
  }
  assert-true (t3-port-absent-from-serve { Services: { app: { Tun: true } } }) "Tun service has no web or TCP proxy"
  for malformed in [
    null [] "bad" { app: null } { app: { Proxy: "39773" } } { app: { Tun: 1 } }
    { app: { TCP: null } } { app: { Web: [] } } { app: { Web: { host: { Handlers: 0 } } } }
  ] {
    assert-true (not (t3-port-absent-from-serve { Services: $malformed })) "malformed Services rejected"
  }
  assert-true (tailscale-funnel-disabled $orion_serve) "tailscale funnel disabled"
  let top_level_funnel = ($orion_serve | upsert AllowFunnel { "orion.example.ts.net:443": true })
  assert-true (not (tailscale-funnel-disabled $top_level_funnel)) "top-level funnel rejected"
  let foreground_funnel = ($orion_serve | upsert Foreground {
    "session-1": { AllowFunnel: { "orion.example.ts.net:443": true } }
  })
  assert-true (not (tailscale-funnel-disabled $foreground_funnel)) "foreground funnel rejected"
  assert-true (not (tailscale-funnel-disabled "bad")) "malformed scalar funnel config fails closed"
  assert-true (not (tailscale-funnel-disabled { AllowFunnel: "bad" })) "malformed AllowFunnel fails closed"
  assert-true (not (tailscale-funnel-disabled { Foreground: { s1: "bad" } })) "malformed Foreground session fails closed"
  assert-true (not (tailscale-funnel-disabled { AllowFunnel: { "orion.example.ts.net:443": "false" } })) "non-bool AllowFunnel value fails closed"
  let deep_serve = (0..8 | reduce --fold {} { |_, acc| { Foreground: { s: $acc } } })
  assert-true (not (t3-port-absent-from-serve $deep_serve)) "serve recursion past depth cap fails closed"
  assert-true (not (tailscale-funnel-disabled $deep_serve)) "funnel recursion past depth cap fails closed"
}

def test-command-observations [tmp: string] {
  let bin = ($tmp | path join "command-stubs")
  mkdir $bin
  let tailscale = ($bin | path join "tailscale")
  '#!/bin/sh
echo "$TAILSCALE_FIXTURE"
exit 1' | save $tailscale
  ^chmod +x $tailscale
  let checks = (with-env { PATH: $bin, TAILSCALE_FIXTURE: '{"BackendState":"Running","Self":{"HostName":"orion"}}' } { tailscale-observations "orion" })
  assert-eq (named-observation $checks "Tailscale backend").status "UNPROVEN" "tailscale nonzero overrides Running"
  assert-eq (named-observation $checks "Tailscale self hostname").status "UNPROVEN" "tailscale nonzero cannot establish Self"

  let noctalia = ($bin | path join "noctalia")
  '#!/bin/sh
printf "%b" "$NOCTALIA_FIXTURE"
exit 0' | save $noctalia
  ^chmod +x $noctalia
  let non_record_cfg = (with-env { PATH: $bin, NOCTALIA_FIXTURE: "lockscreen = \"bad\"\ntheme = \"bad\"\n" } {
    workstation-noctalia-config-observations false
  })
  let non_record_templates = (with-env { PATH: $bin, NOCTALIA_FIXTURE: "[theme]\ntemplates = []\n" } {
    workstation-noctalia-config-observations false
  })
  for checks in [$non_record_cfg $non_record_templates] {
    assert-eq (named-observation $checks "Noctalia lock posture").status "UNPROVEN" "non-record lock settings"
    assert-eq (named-observation $checks "Noctalia community template selection").status "SKIP" "non-record theme settings"
  }
  let binary_probe = (with-env { PATH: $bin, NOCTALIA_FIXTURE: "\\0377\\0376" } {
    probe-command "noctalia" []
  })
  assert-eq ($binary_probe.stdout | describe) "binary" "binary config fixture emits non-UTF-8 bytes"
  let binary_cfg = (with-env { PATH: $bin, NOCTALIA_FIXTURE: "\\0377\\0376" } {
    workstation-noctalia-config-observations false
  })
  for name in ["Noctalia lock posture" "Noctalia community template selection"] {
    assert-eq (named-observation $binary_cfg $name).status "FAIL" $"($name) with binary config"
  }
}

def test-t3-connect-status [tmp: string] {
  let empty_bin = $env.NIXCONF_DOCTOR_NO_T3_BIN
  let missing_t3_cli = (with-env { PATH: $empty_bin } {
    t3-connect-status-observation $tmp
  })
  assert-eq $missing_t3_cli.status "UNPROVEN" "missing t3 cli"

  let stub_bin = $env.NIXCONF_DOCTOR_T3_STUB_BIN
  let argv_log = ($tmp | path join "doctor-t3-argv.json")
  let t3_dir = ($tmp | path join "doctor t3 state")
  let run_connect = { |out, err, rc|
    with-env {
      PATH: $"($stub_bin):($env.PATH)"
      DOCTOR_T3_ARGV_LOG: $argv_log
      DOCTOR_T3_OUT: $out
      DOCTOR_T3_ERR: $err
      DOCTOR_T3_RC: ($rc | into string)
    } {
      t3-connect-status-observation $t3_dir
    }
  }
  let base_status = {
    desired: true
    authenticated: true
    linked: true
    revoked: false
    relayUrl: "https://relay.t3.codes"
    relayClient: { status: "available" }
    linkMode: "managed"
    reachability: { status: "reachable" }
  }

  assert-eq (do $run_connect ($base_status | to json) "" 0).status "UNPROVEN" "absent state"
  assert-true (not ($argv_log | path exists)) "absent state never invokes t3"
  assert-true (not ($t3_dir | path exists)) "absent T3 state stays absent"
  mkdir $t3_dir
  for malformed in [
    {}
    ($base_status | update desired "true")
    ($base_status | update authenticated 1)
    ($base_status | update linked "true")
    ($base_status | reject revoked)
    ($base_status | reject linkMode)
    ($base_status | update linkMode "other")
    ($base_status | update relayClient null)
    ($base_status | update relayClient.status "other")
    ($base_status | reject reachability)
    ($base_status | update reachability {})
    ($base_status | update reachability.status true)
    ($base_status | update reachability.status "other")
  ] {
    let invalid_obs = (do $run_connect ($malformed | to json) "" 0)
    assert-eq $invalid_obs.status "FAIL" $"invalid Connect status ($malformed | to nuon)"
    assert-true ($invalid_obs.detail | str contains "invalid Connect data") $"invalid Connect detail ($malformed | to nuon): ($invalid_obs.detail)"
  }
  let connect_reachable = (do $run_connect ($base_status | to json) "" 0)
  assert-eq $connect_reachable.status "PASS" "connect reachable pass"
  assert-eq (open $argv_log) ["connect" "status" "--base-dir" $t3_dir "--json"] "connect argv"
  assert-eq (do $run_connect ($base_status | upsert linkMode "publish_only" | upsert reachability null | to json) "" 0).status "PASS" "connect publish_only pass"
  assert-eq (do $run_connect ($base_status | upsert revoked true | upsert reachability null | to json) "" 0).status "FAIL" "connect revoked fail"
  assert-eq (do $run_connect ($base_status | upsert desired false | upsert reachability null | to json) "" 0).status "FAIL" "connect undesired linked fail"
  let relay_missing_obs = (do $run_connect ($base_status | upsert relayClient { status: "missing" } | to json) "" 0)
  assert-eq $relay_missing_obs.status "FAIL" "connect relay missing fail"
  assert-true ($relay_missing_obs.detail | str contains "relay client is unavailable") $"connect relay missing detail: ($relay_missing_obs.detail)"
  assert-eq (do $run_connect "not-json" "" 0).status "FAIL" "connect invalid json fail"
  assert-eq (do $run_connect ($base_status | upsert desired false | upsert authenticated false | upsert linked false | upsert relayUrl null | upsert reachability null | to json) "" 0).status "UNPROVEN" "connect unlinked unproven"
  assert-eq (do $run_connect ($base_status | upsert reachability { status: "unreachable" } | to json) "" 0).status "UNPROVEN" "connect unreachable unproven"
  assert-eq (do $run_connect "" "t3 error" 1).status "UNPROVEN" "connect exit nonzero unproven"
}

def fixture-vesktop-css [] {
  "/** @name Noctalia Midnight */\n@import url('https://refact0r.github.io/midnight-discord/build/midnight.css');\nbody { --font: \"\"; }\n:root {\n  --text-0: #112233;\n  --text-1: #445566;\n  --bg-4: #556677;\n  --accent-1: #334455;\n}\n"
}

def fixture-zed-json [] {
  {
    name: "Noctalia"
    themes: [
      { name: "Noctalia Dark", appearance: "dark", style: { background: "#112233" } }
      { name: "Noctalia Light", appearance: "light", style: { background: "#223344" } }
      { name: "Noctalia Dark Transparent", appearance: "dark", style: { background: "#112233B6" } }
      { name: "Noctalia Light Transparent", appearance: "light", style: { background: "#223344B6" } }
    ]
  } | to json
}

def test-community-theme-formats [tmp: string] {
  let absent = [{ state: "absent" }]
  assert-eq (rendered-projection-observation "theme" false $absent).status "UNPROVEN" "uninitialized rendered projection"
  assert-eq (rendered-projection-observation "theme" true $absent).status "FAIL" "initialized missing rendered projection"
  assert-eq (rendered-projection-observation "theme" true [{ state: "unreadable" }]).status "UNPROVEN" "unreadable rendered projection is unproven"
  assert-eq (rendered-projection-observation "theme" false [{ state: "unsafe" }]).status "FAIL" "unsafe rendered projection fails"

  let yazi = "[mgr]\ncwd = { fg = \"#112233\" }\n[status]\noverall = { fg = \"#223344\" }\n[mode]\nnormal_main = { bg = \"#334455\" }\n[input]\nborder = { fg = \"#445566\" }\n[tabs]\nactive = { bg = \"#556677\" }\n"
  let tmtheme = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">\n<plist version=\"1.0\"><dict>\n  <key>name</key><string>Noctalia</string>\n  <key>semanticClass</key><string>theme.noctalia</string>\n  <key>settings</key><array><dict><key>settings</key><dict>\n    <key>background</key><string>#112233</string>\n  </dict></dict></array>\n</dict></plist>\n"
  let vesktop = (fixture-vesktop-css)
  let marker_only = "/** @name Noctalia Midnight */\n"
  let commented_vesktop = "/*\n@name Noctalia Midnight\n@import url('https://refact0r.github.io/midnight-discord/build/midnight.css');\nbody { }\n:root {\n  --text-0: #112233;\n  --bg-4: #223344;\n  --accent-1: #334455;\n}\n*/\n"
  let zen_chrome = "@media (prefers-color-scheme: dark) {\n  * {\n    --base: #112233;\n    --primary: #223344;\n  }\n}\n@media (prefers-color-scheme: light) {\n  * {\n    --base: #334455;\n    --primary: #445566;\n  }\n}\n:root { --zen-primary-color: var(--primary) !important; }\n#navigator-toolbox,\n#zen-tabbox-wrapper { background: var(--base); }\n"
  let zen_content = "@media (prefers-color-scheme: dark) {\n  * {\n    --base: #112233;\n    --primary: #223344;\n  }\n}\n@media (prefers-color-scheme: light) {\n  * {\n    --base: #334455;\n    --primary: #445566;\n  }\n}\n@-moz-document url-prefix(\"about:\") {\n  :root { --in-content-page-background: var(--overlay) !important; }\n}\n"
  let obsidian = ".theme-dark{\n  --background-primary: #112233;\n  --text-normal: #223344;\n  --interactive-accent: #334455;\n}\n.theme-light {\n  --background-primary: #445566;\n  --text-normal: #556677;\n  --interactive-accent: #667788;\n}\n"
  let zed = (fixture-zed-json)
  let zed_incomplete = '{"themes":[{"name":"Noctalia Dark","appearance":"dark","style":{"background":"#112233"}}]}'
  let lazygit_valid = "gui:\n  theme:\n    activeBorderColor:\n      - \"#112233\"\n    inactiveBorderColor:\n      - \"#223344\"\n    searchingActiveBorderColor:\n      - \"#334455\"\n    defaultFgColor:\n      - \"#445566\"\n"
  let lazygit_non_string = ($lazygit_valid | str replace '"#112233"' '123')

  assert-true (yazi-flavor-toml-valid $yazi) "yazi valid"
  assert-true (tmtheme-valid $tmtheme) "tmtheme valid"
  assert-true (vesktop-css-valid $vesktop) "vesktop valid"
  assert-true (not (vesktop-css-valid $marker_only)) "vesktop marker only invalid"
  assert-true (not (vesktop-css-valid $commented_vesktop)) "vesktop commented invalid"
  assert-true (not (vesktop-css-valid ($vesktop | str replace "@import url" "/* unterminated\n@import url"))) "vesktop unterminated comment invalid"
  assert-true (not (vesktop-css-valid ($vesktop + "\n:root {\n  --accent-1: #000000;\n}"))) "vesktop duplicate root override invalid"
  assert-true (not (vesktop-css-valid ($vesktop + "\n:root { --accent-1: #000000; }"))) "vesktop inline override invalid"
  assert-true (zen-chrome-css-valid $zen_chrome) "zen chrome valid"
  assert-true (not (zen-chrome-css-valid $zen_content)) "zen content rejected as chrome"
  assert-true (not (zen-chrome-css-valid ($zen_chrome + "\n:root {\n  --primary: #000000;\n}"))) "zen chrome duplicate root invalid"
  assert-true (not (zen-chrome-css-valid ($zen_chrome + "\n:root { --primary: #000000; }"))) "zen chrome inline override invalid"
  assert-true (zen-content-css-valid $zen_content) "zen content valid"
  assert-true (not (zen-content-css-valid $zen_chrome)) "zen chrome rejected as content"
  assert-true (obsidian-css-valid $obsidian) "obsidian valid"
  assert-true (not (obsidian-css-valid "/* Obsidian theme snippet generated by noctalia */")) "obsidian stub invalid"
  assert-true (not (obsidian-css-valid ($obsidian + "\n.theme-dark {\n  --interactive-accent: #000000;\n}"))) "obsidian override invalid"
  assert-true (not (obsidian-css-valid ($obsidian + "\n.theme-dark { --interactive-accent: #000000; }"))) "obsidian inline override invalid"
  assert-true (zed-theme-json-valid $zed) "zed valid"
  assert-true (not (zed-theme-json-valid $zed_incomplete)) "zed incomplete invalid"
  assert-true (not (zed-theme-json-valid ($zed | str replace "#112233B6" "#112233XX"))) "zed invalid hex rejected"
  for bad_zed in ["7" "\"x\"" "[]" "null" '{"themes": 123}'] {
    assert-true (not (zed-theme-json-valid $bad_zed)) $"zed non-record/non-list rejected: ($bad_zed)"
  }
  assert-true (resolved-template-text "# : Icons {{{\n") "yazi brace comment resolved"
  assert-true (not (resolved-template-text "color = \"{{ colors.primary.default.hex }}\"\n")) "unresolved template rejected"

  assert-true (bat-theme-selector-valid "--theme=noctalia\n") "bat selector valid"
  assert-true (not (bat-theme-selector-valid "--theme=noctalia\n--theme=TwoDark\n")) "bat conflicting selector invalid"
  assert-true (not (bat-theme-selector-valid "--theme TwoDark\n--theme=noctalia\n")) "bat space selector invalid"
  assert-true (bat-theme-selector-valid "# --theme=ignored\n--theme=noctalia\n") "bat comment ignored"

  let true_pref = "user_pref(\"devtools.chrome.enabled\", true);"
  let competing_prefs = $true_pref + "\n" + "user_pref(\"devtools.chrome.enabled\", false);"
  let spaced_competitor = $true_pref + "\n" + "user_pref ( \"devtools.chrome.enabled\", false);"
  let commented_pref = "/*\n" + $true_pref + "\n*/"
  assert-true (zen-user-pref-valid $true_pref "devtools.chrome.enabled") "zen user pref valid"
  assert-true (not (zen-user-pref-valid $competing_prefs "devtools.chrome.enabled")) "zen competing pref invalid"
  assert-true (not (zen-user-pref-valid $spaced_competitor "devtools.chrome.enabled")) "zen spaced competing pref invalid"
  assert-true (not (zen-user-pref-valid $commented_pref "devtools.chrome.enabled")) "zen commented pref invalid"
  assert-true (not (zen-user-pref-valid ("/* unterminated\n" + $true_pref) "devtools.chrome.enabled")) "zen unterminated comment invalid"
  assert-eq (exact-trimmed-line-count "@import \"leaf.css\";\n@import \"leaf.css\";" "@import \"leaf.css\";") 2 "exact line count 2"
  assert-eq (exact-trimmed-line-count "/*\n@import \"leaf.css\";\n*/" "@import \"leaf.css\";") 0 "exact line count commented"

  let fastfetch_theme_path = ($tmp | path join "fastfetch-theme.jsonc")
  let fastfetch_root_path = ($tmp | path join "fastfetch-root.jsonc")
  let fastfetch_jsonc_path = ($tmp | path join "fastfetch-invalid.jsonc")
  ({
    logo: { color: { "1": "#fff59b", "2": "#c8a0dc" } }
    display: {
      color: { keys: "#112233", title: "#223344" }
      percent: { color: { green: "#334455", yellow: "#445566", red: "#556677" } }
    }
  } | to json) | save --force $fastfetch_theme_path
  ({
    logo: { color: { "1": "#fff563", "2": "#c863dc" } }
    display: {
      color: { keys: "#112233", title: "#223344" }
      percent: { color: { green: "#334455", yellow: "#445566", red: "#556677" } }
    }
    modules: ["title"]
  } | to json) | save --force $fastfetch_root_path
  "{ \"logo\": {}, // JSONC is deliberately outside the hook contract\n  \"display\": {} }\n" | save --force $fastfetch_jsonc_path

  let fastfetch_theme = (strict-json-object-inspection $fastfetch_theme_path)
  let fastfetch_root = (strict-json-object-inspection $fastfetch_root_path)
  let fastfetch_jsonc = (strict-json-object-inspection $fastfetch_jsonc_path)
  assert-eq $fastfetch_theme.state "ok" "fastfetch theme state ok"
  assert-true ($fastfetch_theme.ok and (fastfetch-theme-record-valid $fastfetch_theme.raw $fastfetch_theme.value)) "fastfetch theme json valid"
  assert-true (not (fastfetch-theme-record-valid ($fastfetch_theme.raw + " {{ colors.primary.default.hex }}") $fastfetch_theme.value)) "fastfetch unresolved template placeholder rejected"
  assert-true ($fastfetch_root.ok and (fastfetch-theme-applied $fastfetch_root.value $fastfetch_theme.value)) "fastfetch root matches theme"
  assert-true (not (fastfetch-theme-applied $fastfetch_theme.value $fastfetch_theme.value)) "fastfetch un-nudged root rejected"
  assert-eq $fastfetch_jsonc.state "invalid" "fastfetch jsonc state invalid"
  assert-true (not $fastfetch_jsonc.ok) "fastfetch jsonc rejected"

  let lg_cfg_home = ($tmp | path join "lazygit-case")
  mkdir ($lg_cfg_home | path join "lazygit" "themes")
  let lg_cache = [{ id: "lazygit", observed: true, current: true }]
  $lazygit_valid | save --force ($lg_cfg_home | path join "lazygit" "config.yml")
  $lazygit_valid | save --force ($lg_cfg_home | path join "lazygit" "themes" "noctalia.yml")
  let lg_ok = (workstation-lazygit-observations $lg_cache $lg_cfg_home)
  assert-eq (named-observation $lg_ok "Lazygit theme root").status "PASS" "lazygit valid root passes"
  assert-eq (named-observation $lg_ok "Lazygit theme projection").status "PASS" "lazygit valid projection passes"

  for invalid in [$lazygit_non_string "7"] {
    $invalid | save --force ($lg_cfg_home | path join "lazygit" "themes" "noctalia.yml")
    let rejected = (workstation-lazygit-observations $lg_cache $lg_cfg_home)
    for name in ["Lazygit theme root" "Lazygit theme projection"] {
      assert-eq (named-observation $rejected $name).status "FAIL" $"($name) rejects non-string colors and scalar themes"
    }
  }
  let lazygit_unresolved = ($lazygit_valid + "# {{ colors.primary.default.hex }}\n")
  $lazygit_unresolved | save --force ($lg_cfg_home | path join "lazygit" "config.yml")
  $lazygit_unresolved | save --force ($lg_cfg_home | path join "lazygit" "themes" "noctalia.yml")
  let lg_unresolved = (workstation-lazygit-observations $lg_cache $lg_cfg_home)
  assert-eq (named-observation $lg_unresolved "Lazygit theme root").status "FAIL" "lazygit root rejects unresolved rendered theme even when equal"
  assert-eq (named-observation $lg_unresolved "Lazygit theme projection").status "FAIL" "lazygit projection rejects unresolved theme"

  rm ($lg_cfg_home | path join "lazygit" "themes" "noctalia.yml")
  run-external "ln" "-s" ($lg_cfg_home | path join "lazygit" "config.yml") ($lg_cfg_home | path join "lazygit" "themes" "noctalia.yml")
  $lazygit_valid | save --force ($lg_cfg_home | path join "lazygit" "config.yml")
  let lg_symlink = (workstation-lazygit-observations $lg_cache $lg_cfg_home)
  let lg_root = (named-observation $lg_symlink "Lazygit theme root")
  assert-eq $lg_root.status "FAIL" "lazygit symlink theme fails root check"
  assert-true ($lg_root.detail | str contains "regular non-symlink") "lazygit symlink theme reports symlink instead of invalid YAML"

  let mutable_cfg_home = ($tmp | path join "mutable-root-symlinks")
  mkdir ($mutable_cfg_home | path join "bat") ($mutable_cfg_home | path join "yazi") ($mutable_cfg_home | path join "zed")
  let regular_target = ($tmp | path join "regular-target")
  "--theme=noctalia\n" | save --force $regular_target
  run-external "ln" "-s" $regular_target ($mutable_cfg_home | path join "bat" "config")
  let yazi_target = ($tmp | path join "yazi-target.toml")
  "[flavor]\ndark = \"noctalia\"\nlight = \"noctalia\"\n" | save --force $yazi_target
  run-external "ln" "-s" $yazi_target ($mutable_cfg_home | path join "yazi" "theme.toml")
  let zed_target = ($tmp | path join "zed-target.json")
  ({ theme: { mode: "system", dark: "Noctalia Dark", light: "Noctalia Light" } } | to json) | save --force $zed_target
  run-external "ln" "-s" $zed_target ($mutable_cfg_home | path join "zed" "settings.json")
  let bat_symlink = (workstation-bat-observations [{ id: "bat", observed: true, current: true }] {
    config_home: $mutable_cfg_home, bat_theme: "", bat_config_path: ""
  })
  let bat_root = (named-observation $bat_symlink "Bat theme selector")
  assert-eq $bat_root.status "FAIL" "bat symlink config fails"
  assert-true ($bat_root.detail | str contains "regular non-symlink") "bat symlink reports non-regular file"
  let yazi_symlink = (workstation-yazi-observations [{ id: "yazi", observed: true, current: true }] $mutable_cfg_home)
  let yazi_root = (named-observation $yazi_symlink "Yazi flavor selector")
  assert-eq $yazi_root.status "FAIL" "yazi symlink theme.toml fails"
  assert-true ($yazi_root.detail | str contains "regular non-symlink") "yazi symlink reports non-regular file"
  let zed_symlink = (workstation-zed-observations [{ id: "zed", observed: true, current: true }] $mutable_cfg_home)
  let zed_root = (named-observation $zed_symlink.checks "Zed theme selector")
  assert-eq $zed_root.status "FAIL" "zed symlink settings.json fails"
  assert-true ($zed_root.detail | str contains "regular non-symlink") "zed symlink reports non-regular file"
}

def test-community-cache-contract [tmp: string] {
  let cache_unobserved = (community-cache-observation {
    ok: true, reason: "", catalog_observed: false, catalog_valid: false,
    states: [{ id: "bat", observed: false, current: false }]
  })
  let cache_drift = (community-cache-observation {
    ok: true, reason: "", catalog_observed: true, catalog_valid: true,
    states: [{ id: "bat", observed: true, current: false }]
  })
  let cache_current = (community-cache-observation {
    ok: true, reason: "", catalog_observed: true, catalog_valid: true,
    states: [{ id: "bat", observed: true, current: true }]
  })
  let cache_invalid_catalog = (community-cache-observation {
    ok: true, reason: "", catalog_observed: true, catalog_valid: false,
    states: [{ id: "bat", observed: false, current: false }]
  })
  let cache_missing_catalog_entry = (community-cache-observation {
    ok: true, reason: "", catalog_observed: true, catalog_valid: true,
    states: [{ id: "bat", observed: false, current: false, reason: "catalog_entry_absent" }]
  })
  let cache_not_catalogued = (community-cache-observation {
    ok: true, reason: "", catalog_observed: true, catalog_valid: true,
    states: [{ id: "bat", observed: false, current: false, reason: "manifest_not_catalogued" }]
  })
  let cache_not_downloaded = (community-cache-observation {
    ok: true, reason: "", catalog_observed: true, catalog_valid: true,
    states: [{ id: "bat", observed: false, current: false, reason: "manifest_dependency_missing" }]
  })
  assert-eq $cache_unobserved.status "UNPROVEN" "cache unobserved"
  assert-eq $cache_drift.status "FAIL" "cache drift"
  assert-eq $cache_current.status "PASS" "cache current"
  assert-eq $cache_invalid_catalog.status "FAIL" "cache invalid catalog"
  assert-eq $cache_missing_catalog_entry.status "FAIL" "cache missing catalog entry"
  assert-eq $cache_not_catalogued.status "FAIL" "cache manifest_not_catalogued fails even when unobserved"
  assert-eq $cache_not_downloaded.status "UNPROVEN" "cache not downloaded"

  let declared_inventory = ($env.NIXCONF_COMMUNITY_INVENTORY | from json)
  assert-eq $noctalia_community_template_ids $declared_inventory "community inventory sync"

  let helper_report = (community-cache-inspection
    $env.NIXCONF_COMMUNITY_CACHE_INSPECTOR
    "/nonexistent/nixconf-doctor-community-cache"
    $noctalia_community_template_ids
  )
  assert-true $helper_report.ok "community cache helper ok"
  assert-true (not $helper_report.catalog_observed) "missing dir reports unobserved catalog"
  assert-eq ($helper_report.states | length) ($noctalia_community_template_ids | length) "community cache helper state count"

  # Drifted inspector output omitting required top-level keys or using float version must fail closed.
  let fake_inspector = ($tmp | path join "fake-cache-inspector.py")
  "import os; print(os.environ['FAKE_CACHE_JSON'])\n" | save --force $fake_inspector
  for bad_json in [
    '{"version": 1, "selected_ids": [], "catalog_valid": false, "ids": []}'
    '{"version": 1, "selected_ids": [], "catalog_observed": true, "ids": []}'
    '{"version": 1, "catalog_observed": false, "catalog_valid": false, "ids": []}'
    '{"version": 1.0, "selected_ids": [], "catalog_observed": false, "catalog_valid": false, "ids": []}'
  ] {
    let bad_report = (with-env { FAKE_CACHE_JSON: $bad_json } {
      community-cache-inspection $fake_inspector $tmp []
    })
    assert-true (not $bad_report.ok) $"drifted cache inspector contract rejected: ($bad_json)"
  }

  # Fingerprint observation must parse stdout only (stderr warnings must neither break nor spoof matches).
  let fp_bin = ($tmp | path join "fp-bin")
  mkdir $fp_bin
  "#!/bin/sh\nexit 0\n" | save --force ($fp_bin | path join "systemctl")
  "#!/bin/sh\nprintf '%s\\n' \"$FP_STDOUT\"\nprintf '%s\\n' \"$FP_STDERR\" >&2\nexit 0\n" | save --force ($fp_bin | path join "fprintd-list")
  ^chmod +x ($fp_bin | path join "systemctl") ($fp_bin | path join "fprintd-list")
  let fp_with_warn = (with-env {
    PATH: $"($fp_bin):($env.PATH)"
    FP_STDOUT: "Fingerprints for user jungblee:\n - #0: right-index-finger"
    FP_STDERR: "GLib-WARNING: harmless diagnostic"
  } { workstation-fingerprint-observation true })
  assert-eq $fp_with_warn.status "PASS" "fingerprint observation ignores stderr warnings on stdout match"
  let fp_stderr_only = (with-env {
    PATH: $"($fp_bin):($env.PATH)"
    FP_STDOUT: "No fingers enrolled"
    FP_STDERR: " - #0: right-index-finger"
  } { workstation-fingerprint-observation true })
  assert-eq $fp_stderr_only.status "UNPROVEN" "fingerprint observation does not parse stderr as enrolled slot"
}

def test-pinned-theme-and-toolkit-formats [] {
  let btop = "theme[main_bg]=\"#112233\"\ntheme[main_fg]=\"#223344\"\ntheme[title]=\"#334455\"\n"
  let ghostty = ((0..15 | each { |index| $"palette = ($index)=#112233" }) | append [
    "background = #112233" "foreground = #223344"
    "cursor-color = #334455" "cursor-text = #445566"
  ] | str join "\n")
  let gtk = "@define-color accent_color #112233;\n@define-color window_bg_color #223344;\n@define-color window_fg_color #334455;\n"
  let helix = "[palette]\nprimary = \"#112233\"\nbackground = \"#223344\"\nerror = \"#334455\"\nonSurface = \"#445566\"\n"
  let luciole = "[colors]\nprimary = \"#112233\"\nsurface = \"#223344\"\non_surface = \"#334455\"\nerror = \"#445566\"\n"
  let niri = "layout {\n focus-ring {\n active-color \"#112233\"\n inactive-color \"#223344\"\n urgent-color \"#334455\"\n }\n border {\n active-color \"#112233\"\n inactive-color \"#223344\"\n urgent-color \"#334455\"\n }\n}\n"
  let qt = "[ColorScheme]\nactive_colors=#112233, #223344\ndisabled_colors=#112233, #223344\ninactive_colors=#112233, #223344\n"
  let gtk_settings = (open --raw $env.NIXCONF_GTK_SETTINGS_FIXTURE)
  let gtk_root_css = (open --raw $env.NIXCONF_GTK_ROOT_CSS_FIXTURE)
  let qt5_color_path = "/home/jungblee/.config/qt5ct/colors/noctalia.conf"
  let qt6_color_path = "/home/jungblee/.config/qt6ct/colors/noctalia.conf"
  let qt5_settings = (open --raw $env.NIXCONF_QT5CT_FIXTURE)
  let qt6_settings = (open --raw $env.NIXCONF_QT6CT_FIXTURE)
  let starship = {
    palette: "noctalia"
    palettes: { noctalia: {
      blue: "#112233", red: "#112233", green: "#112233", yellow: "#112233",
      cyan: "#112233", magenta: "#112233", white: "#112233", black: "#112233",
      text: "#112233", base: "#112233"
    } }
  }

  assert-true (btop-theme-valid $btop) "btop valid"
  assert-true (ghostty-theme-valid $ghostty) "ghostty valid"
  assert-true (not (ghostty-theme-valid ($ghostty | str replace "15=" "0="))) "ghostty duplicate palette index"
  assert-true (not (ghostty-theme-valid ($ghostty | str replace "cursor-text" "foreground"))) "ghostty duplicate scalar"
  assert-true (not (ghostty-theme-valid ($ghostty + "\npalette = 16=#abcdef"))) "ghostty extra palette index"
  assert-true (not (ghostty-theme-valid ((0..19 | each { |_| "background = #112233" }) | str join "\n"))) "ghostty 20 scalars with zero palette lines fails cleanly"
  assert-true (gtk-theme-valid $gtk) "gtk valid"
  assert-true (gtk-settings-valid $gtk_settings) "gtk settings valid"
  assert-true (not (gtk-settings-valid ($gtk_settings + "gtk-theme-name=adw-gtk3\n"))) "gtk settings rejects theme override"
  assert-true (not (gtk-settings-valid ($gtk_settings + "gtk-application-prefer-dark-theme=true\n"))) "gtk settings rejects dark-theme override"
  assert-true (not (gtk-settings-valid ($gtk_settings + "gtk-interface-color-scheme=2\n"))) "gtk settings rejects color-scheme override"
  assert-true (not (gtk-settings-valid ($gtk_settings + "gtk-icon-theme-name=WhiteSur\n"))) "gtk settings rejects duplicate key"
  assert-true (not (gtk-settings-valid ($gtk_settings + "not-an-assignment\n"))) "gtk settings rejects non-assignment"
  assert-true (gtk-root-css-valid $gtk_root_css) "gtk root css valid"
  assert-true (gtk-root-css-valid "@import url( noctalia.css );\n") "gtk root css url spaces valid"
  assert-true (gtk-root-css-valid "@import \"noctalia.css\";\n") "gtk root css double quotes valid"
  assert-true (gtk-root-css-valid ("@import " + (char single_quote) + "noctalia.css" + (char single_quote) + ";")) "gtk root css single quotes valid"
  assert-true (not (gtk-root-css-valid "@import \"another.css\";")) "gtk root css wrong target rejected"
  assert-true (not (gtk-root-css-valid "")) "gtk root css empty rejected"
  assert-true (not (gtk-root-css-valid ($gtk_root_css + "@import url(\"noctalia.css\");\n"))) "gtk root css duplicate rejected"
  assert-true (not (gtk-root-css-valid ($gtk_root_css + "window { color: red; }\n"))) "gtk root css extra rules rejected"
  assert-true (helix-theme-valid $helix) "helix valid"
  assert-true (luciole-theme-valid $luciole) "luciole valid"
  assert-true (niri-theme-valid $niri) "niri valid"
  assert-true (qt-theme-valid $qt) "qt valid"
  assert-true (qtct-settings-valid $qt5_settings $qt5_color_path 5) "qt5ct live fixture valid"
  assert-true (qtct-settings-valid $qt6_settings $qt6_color_path 6) "qt6ct live fixture valid"
  assert-true (qtct-settings-valid (replace-required $qt6_settings "J,12," "J,12.0,") $qt6_color_path 6) "qt6ct decimal font size valid"
  assert-true (not (qtct-settings-valid (replace-required $qt6_settings "J,12," "J,10,") $qt6_color_path 6)) "qt6ct wrong font size invalid"
  assert-true (not (qtct-settings-valid (replace-required $qt6_settings "400,0,0,0,0,0,0,0,0,0,100,1" "50,0,0,0,0") $qt6_color_path 6)) "qt6ct 9-field truncated font tuple invalid"
  assert-true (not (qtct-settings-valid (replace-required $qt6_settings ",400," ",50,") $qt6_color_path 6)) "qt6ct extended tuple rejects legacy weight 50"
  assert-true (not (qtct-settings-valid (replace-required $qt6_settings ",12,-1," ",12,24,") $qt6_color_path 6)) "qt6ct bad pixel size invalid"
  assert-true (not (qtct-settings-valid (replace-required $qt6_settings "100,1\"" "100,1,Bold\"") $qt6_color_path 6)) "qt6ct extra style invalid"
  assert-true (not (qtct-settings-valid (replace-required $qt5_settings ",50," ",400,") $qt5_color_path 5)) "qt5ct rejects OpenType weight 400"
  assert-true (not (qtct-settings-valid (replace-required $qt5_settings "style=Fusion" "style=kvantum") $qt5_color_path 5)) "qt5ct wrong style invalid"
  assert-true (not (qtct-settings-valid (replace-required $qt5_settings "custom_palette=true" "custom_palette=false") $qt5_color_path 5)) "qt5ct custom_palette false invalid"
  assert-true (not (qtct-settings-valid (replace-required $qt5_settings "icon_theme=WhiteSur" "icon_theme=Adwaita") $qt5_color_path 5)) "qt5ct wrong icon_theme invalid"
  assert-true (not (qtct-settings-valid (replace-required $qt5_settings "standard_dialogs=xdgdesktopportal" "standard_dialogs=default") $qt5_color_path 5)) "qt5ct wrong dialogs invalid"
  assert-true (not (qtct-settings-valid (replace-required $qt5_settings "fixed=\"Sarasa Term J,12,-1,5,50,0,0,0,0,0\"" "fixed=\"monospace,12,-1,5,50,0,0,0,0,0\"") $qt5_color_path 5)) "qt5ct wrong fixed font invalid"
  assert-true (not (qtct-settings-valid (replace-required $qt5_settings "general=\"Sarasa Gothic J,12,-1,5,50,0,0,0,0,0\"\n" "") $qt5_color_path 5)) "qt5ct missing general font invalid"
  assert-true (not (qtct-settings-valid $qt5_settings $qt6_color_path 5)) "qt5ct cross-version color path invalid"
  assert-true (not (qtct-settings-valid (replace-required $qt5_settings "style=Fusion\n\n[Fonts]" "style=Fusion\nstyle=Fusion\n\n[Fonts]") $qt5_color_path 5)) "qt5ct duplicate key invalid"

  let starship_raw = ($starship | to toml)
  assert-true (starship-theme-valid $starship_raw $starship) "starship valid"
  assert-true (not (starship-theme-valid ($starship_raw + "# {{ colors.primary.default.hex }}\n") $starship)) "starship unresolved rejected"
  for bad_starship in [7 "x" [] null { palettes: { noctalia: 123 } }] {
    assert-true (not (starship-theme-valid $starship_raw $bad_starship)) $"starship malformed value rejected: ($bad_starship | to nuon)"
  }

  assert-true (not (resolved-template-text "")) "empty template rejected"
  assert-true (not (btop-theme-valid ($btop + "# {{ colors.primary.default.hex }}\n"))) "btop unresolved rejected"
  assert-true (not (ghostty-theme-valid ($ghostty + "\n# {{ colors.primary.default.hex }}\n"))) "ghostty unresolved rejected"
  assert-true (not (gtk-theme-valid ($gtk + "/* {{ colors.primary.default.hex }} */\n"))) "gtk unresolved rejected"
  assert-true (not (helix-theme-valid ($helix + "# {{ colors.primary.default.hex }}\n"))) "helix unresolved rejected"
  assert-true (not (luciole-theme-valid ($luciole + "# {{ colors.primary.default.hex }}\n"))) "luciole unresolved rejected"
  assert-true (not (niri-theme-valid ($niri + "// {{ colors.primary.default.hex }}\n"))) "niri unresolved rejected"
  assert-true (not (qt-theme-valid ($qt + "# {{ colors.primary.default.hex }}\n"))) "qt unresolved rejected"
}

def test-gtk-appearance-observation [] {
  let quote = (char single_quote)
  let dark_theme_result = { exit_code: 0, stdout: $"($quote)adw-gtk3-dark($quote)\n", stderr: "" }
  let dark_scheme_result = { exit_code: 0, stdout: $"($quote)prefer-dark($quote)\n", stderr: "" }
  let light_theme_result = { exit_code: 0, stdout: $"($quote)adw-gtk3($quote)\n", stderr: "" }
  let light_scheme_result = { exit_code: 0, stdout: $"($quote)prefer-light($quote)\n", stderr: "" }
  let failed_gsettings = { exit_code: 1, stdout: "", stderr: "D-Bus unavailable" }
  assert-eq (gtk-appearance-observation "active" true "dark" $dark_theme_result $dark_scheme_result).status "PASS" "gtk dark pass"
  assert-eq (gtk-appearance-observation "active" true "light" $light_theme_result $light_scheme_result).status "PASS" "gtk light pass"
  assert-eq (gtk-appearance-observation "active" true "dark" $light_theme_result $dark_scheme_result).status "FAIL" "gtk mismatch fail"
  assert-eq (gtk-appearance-observation "inactive" true "dark" $dark_theme_result $dark_scheme_result).status "UNPROVEN" "gtk inactive unproven"
  assert-eq (gtk-appearance-observation "unobservable" true "dark" $dark_theme_result $dark_scheme_result).status "UNPROVEN" "gtk unobservable unproven"
  assert-eq (gtk-appearance-observation "active" false "dark" $dark_theme_result $dark_scheme_result).status "UNPROVEN" "gtk non-current receipt unproven"
  assert-eq (gtk-appearance-observation "active" true "dark" $failed_gsettings $dark_scheme_result).status "UNPROVEN" "gtk failed cmd unproven"
}

def test-receipt-bootstrap-and-live-projections [tmp: string] {
  let valid_receipt = {
    schema: 1
    mode: "dark"
    inspector_sha256: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
    frontier: ["bat:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"]
    palette: {
      primary: "#112233", on_primary: "#223344",
      background: "#334455", on_background: "#445566",
      surface: "#556677", on_surface: "#667788", error: "#778899"
    }
  }
  assert-true (theme-apply-receipt-valid $valid_receipt) "receipt valid"
  assert-true (not (theme-apply-receipt-valid ($valid_receipt | upsert schema 1.0))) "receipt float schema 1.0 rejected"
  assert-true (not (theme-apply-receipt-valid ($valid_receipt | upsert palette.error "unresolved"))) "receipt unresolved color invalid"
  assert-true (not (theme-apply-receipt-valid ($valid_receipt | upsert palette "bad"))) "receipt non-record palette invalid"
  for bad_receipt in [7 "x" [] null] {
    assert-true (not (theme-apply-receipt-valid $bad_receipt)) $"receipt scalar/list rejected: ($bad_receipt | to nuon)"
  }

  let valid_bootstrap_status = {
    schema: 1
    inspector_sha256: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
    receipt_sha256: "cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"
    frontier: ["bat:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"]
  }
  assert-true (theme-bootstrap-status-valid $valid_bootstrap_status) "bootstrap status valid"
  assert-true (not (theme-bootstrap-status-valid ($valid_bootstrap_status | upsert schema 1.0))) "bootstrap float schema 1.0 rejected"
  assert-true (not (theme-bootstrap-status-valid ($valid_bootstrap_status | upsert receipt_sha256 "stale"))) "bootstrap stale hash invalid"
  assert-true (not (theme-bootstrap-status-valid ($valid_bootstrap_status | upsert receipt_sha256 7))) "bootstrap numeric hash invalid"
  for bad_bootstrap in [7 "x" [] null] {
    assert-true (not (theme-bootstrap-status-valid $bad_bootstrap)) $"bootstrap scalar/list rejected: ($bad_bootstrap | to nuon)"
  }

  let vesktop = (fixture-vesktop-css)
  let zed = (fixture-zed-json)
  let projection_receipt = (
    $valid_receipt
    | upsert palette.primary "#334455"
    | upsert palette.background "#112233"
  )
  assert-true (live-theme-projections-match-receipt $projection_receipt $vesktop $zed) "live projections match receipt"
  assert-true (not (live-theme-projections-match-receipt ($projection_receipt | upsert palette.background "#ffffff") $vesktop $zed)) "live projections reject mismatched background"
  assert-true (not (live-theme-projections-match-receipt $projection_receipt ($vesktop | str replace "--accent-1: #334455;" "--accent-1: #000000;") $zed)) "live projections reject vesktop --accent-1 mismatch"
  assert-true (not (live-theme-projections-match-receipt $projection_receipt ($vesktop | str replace "--bg-4: #556677;" "--bg-4: #000000;") $zed)) "live projections reject vesktop --bg-4 mismatch"
  assert-true (not (live-theme-projections-match-receipt $projection_receipt ($vesktop | str replace "--text-1: #445566;" "--text-1: #000000;") $zed)) "live projections reject vesktop --text-1 mismatch"
  assert-true (not (live-theme-projections-match-receipt $projection_receipt $vesktop ($zed | str replace "\"#112233\"" "\"#445566\""))) "live projections reject zed mismatch"
  assert-true (not (live-theme-projections-match-receipt $projection_receipt $vesktop ($zed | str replace "\"#112233\"" "\"#112233B6\""))) "live projections reject opaque transparency mismatch"
  assert-true (not (live-theme-projections-match-receipt $projection_receipt $vesktop ($zed | str replace "\"#112233\"" "[\"#112233\"]"))) "live projections reject list style.background without crashing"
  assert-true (not (theme-frontier-valid [1 "bat:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"])) "theme-frontier-valid rejects mixed non-string list without crashing"
  let ok_vesktop_leaf = { state: "ok", text: $vesktop }
  let ok_zed_leaf = { state: "ok", text: $zed }
  assert-eq (receipt-projection-observation true $projection_receipt { state: "absent", text: "" } { state: "unsafe", text: "" }).status "FAIL" "unsafe leaf overrides absent leaf"
  assert-eq (receipt-projection-observation true $projection_receipt { state: "invalid", text: $vesktop } { state: "absent", text: "" }).status "FAIL" "invalid leaf overrides absent leaf"
  assert-eq (receipt-projection-observation true $projection_receipt { state: "invalid", text: $vesktop } $ok_zed_leaf).status "FAIL" "invalid leaf never passes palette match"
  assert-eq (receipt-projection-observation true $projection_receipt { state: "absent", text: "" } $ok_zed_leaf).status "UNPROVEN" "absent leaf without unsafe/invalid stays unproven"
  assert-eq (receipt-projection-observation true $projection_receipt $ok_vesktop_leaf $ok_zed_leaf).status "PASS" "valid matching leaves pass"

  # Failed cache inspection (cache_ok=false, empty frontier) must not falsely PASS a receipt with frontier:[].
  let state_home = ($tmp | path join "failed-cache-state")
  mkdir ($state_home | path join "noctalia")
  let empty_frontier_receipt = ($valid_receipt | upsert frontier [])
  let receipt_raw = ($empty_frontier_receipt | to json)
  $receipt_raw | save --force ($state_home | path join "noctalia" "theme-apply-receipt.json")
  let empty_bootstrap = ($valid_bootstrap_status | upsert frontier [] | upsert receipt_sha256 ($receipt_raw | hash sha256))
  ($empty_bootstrap | to json) | save --force ($state_home | path join "noctalia" "theme-bootstrap-status.json")
  let failed_cache_obs = (workstation-receipt-and-bootstrap-observations
    $state_home
    $valid_receipt.inspector_sha256
    false
    [])
  assert-eq $failed_cache_obs.receipt_check.status "UNPROVEN" "failed cache inspection cannot pass empty-frontier receipt"
  assert-eq $failed_cache_obs.bootstrap_status_check.status "UNPROVEN" "failed cache inspection cannot pass empty-frontier bootstrap"
  assert-true (not $failed_cache_obs.receipt_matches_cache) "failed cache inspection keeps receipt_matches_cache false"

  # Unresolved placeholder in non-checked Starship key must fail Starship projection structure.
  let starship_cfg = ($tmp | path join "starship-unresolved-cfg")
  let starship_state = ($tmp | path join "starship-unresolved-state")
  mkdir ($starship_state | path join "noctalia")
  "palette = \"noctalia\"\n[palettes.noctalia]\nblue = \"#112233\"\nred = \"#112233\"\ngreen = \"#112233\"\nyellow = \"#112233\"\ncyan = \"#112233\"\nmagenta = \"#112233\"\nwhite = \"#112233\"\nblack = \"#112233\"\ntext = \"#112233\"\nbase = \"#112233\"\nsurface0 = \"{{colors.surface.default.hex}}\"\n" | save --force ($starship_state | path join "noctalia" "starship.toml")
  let pinned_obs = (workstation-pinned-theme-observations {
    config_home: $starship_cfg
    state_home: $starship_state
    starship_config: ""
  })
  assert-eq (named-observation $pinned_obs.tail_checks "Starship projection structure").status "FAIL" "unresolved placeholder in extra starship key fails"
}

def test-t3-providers-and-workstation-desktop [tmp: string] {
  let settings_path = ($tmp | path join "doctor-t3-settings.json")
  let exec_bin = $env.NIXCONF_JQ_EXE
  let non_exec_store = $env.NIXCONF_GTK_SETTINGS_FIXTURE
  let valid_providers = {
    providerInstances: {
      codex: { driver: "codex", enabled: true, config: { binaryPath: $exec_bin } }
      antigravity: { driver: "antigravity", enabled: true, config: { binaryPath: $exec_bin } }
      claudeAgent: { driver: "claudeAgent", enabled: true, config: { binaryPath: $exec_bin } }
    }
  }
  assert-eq (t3-providers-observation $env.NIXCONF_MISSING_RUNTIME_PATH).status "UNPROVEN" "missing t3 settings unproven"
  assert-eq (t3-providers-observation $env.NIXCONF_BROKEN_RUNTIME_LINK).status "FAIL" "symlink t3 settings fails"
  "not-json" | save --force $settings_path
  assert-eq (t3-providers-observation $settings_path).status "FAIL" "malformed t3 settings fails"
  (($valid_providers | to json) | str replace '"providerInstances"' 'providerInstances') | save --force $settings_path
  assert-eq (t3-providers-observation $settings_path).status "FAIL" "non-strict JSON t3 settings fails"
  $valid_providers | to json | save --force $settings_path
  assert-eq (t3-providers-observation $settings_path).status "PASS" "all t3 providers pass"
  $valid_providers | reject providerInstances.claudeAgent | to json | save --force $settings_path
  assert-eq (t3-providers-observation $settings_path).status "FAIL" "missing claudeAgent fails"
  $valid_providers | upsert providerInstances.antigravity.enabled false | to json | save --force $settings_path
  assert-eq (t3-providers-observation $settings_path).status "FAIL" "disabled antigravity fails"
  $valid_providers | upsert providerInstances.codex.driver "other" | to json | save --force $settings_path
  assert-eq (t3-providers-observation $settings_path).status "FAIL" "wrong codex driver fails"
  $valid_providers | upsert providerInstances.claudeAgent.config.binaryPath $non_exec_store | to json | save --force $settings_path
  assert-eq (t3-providers-observation $settings_path).status "FAIL" "non-executable store binary fails"

  $valid_providers | update providerInstances.codex.config 7 | to json | save --force $settings_path
  assert-eq (t3-providers-observation $settings_path).status "FAIL" "non-record provider config"
  let outside = ($tmp | path join "outside-store")
  ^cp $exec_bin $outside
  ^chmod +x $outside
  let outside_store_link = ($tmp | path join "outside-symlink-to-store")
  ^ln -s $exec_bin $outside_store_link
  for unsafe in [($exec_bin | path dirname) $"/nix/store/../..($outside)" $outside_store_link] {
    $valid_providers | upsert providerInstances.codex.config.binaryPath $unsafe | to json | save --force $settings_path
    assert-eq (t3-providers-observation $settings_path).status "FAIL" "directory, escaping, or outside-store symlink path"
  }

  let valid_ws_desktop = {
    localEnvironmentEnabled: false
    serverExposureMode: "local-only"
    tailscaleServeEnabled: false
  }
  assert-true (t3-workstation-desktop-settings-valid $valid_ws_desktop) "workstation desktop settings valid"
  assert-true (not (t3-workstation-desktop-settings-valid ($valid_ws_desktop | upsert localEnvironmentEnabled true))) "workstation localEnvironmentEnabled rejected"
  assert-true (not (t3-workstation-desktop-settings-valid ($valid_ws_desktop | upsert serverExposureMode "tailscale-serve"))) "workstation tailscale-serve exposure rejected"
  assert-true (not (t3-workstation-desktop-settings-valid ($valid_ws_desktop | upsert tailscaleServeEnabled true))) "workstation tailscaleServeEnabled rejected"
}

def main [] {
  let tmp = (mktemp -d)
  try {
    test-process-and-t3-contracts
    test-jj-signing-and-agent
    test-file-guards-and-exit-codes $tmp
    test-service-and-tailscale-contracts
    test-command-observations $tmp
    test-t3-connect-status $tmp
    test-community-theme-formats $tmp
    test-community-cache-contract $tmp
    test-pinned-theme-and-toolkit-formats
    test-gtk-appearance-observation
    test-receipt-bootstrap-and-live-projections $tmp
    test-t3-providers-and-workstation-desktop $tmp
    rm -rf $tmp
  } catch { |err|
    rm -rf $tmp
    error make { msg: $err.msg }
  }
}
