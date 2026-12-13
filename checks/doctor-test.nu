# Pure unit tests for doctor helpers, executed with `-I scripts`.

source doctor/common.nu
source doctor/t3.nu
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

  # Exercise the shared binary/NUL read boundary directly.
  let binary_path = ($tmp | path join "binary")
  for bytes in [0x[ff fe 81] 0x[61 00 62]] {
    $bytes | save --raw --force $binary_path
    assert-eq (read-runtime-text $binary_path).state "invalid" "read-runtime-text rejects invalid UTF-8 and NUL bytes"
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

def test-theme-health-observations [tmp: string] {
  assert-eq $noctalia_community_template_ids ($env.NIXCONF_COMMUNITY_INVENTORY | from json) "community inventory parity"

  let inactive = (workstation-theme-health-observations { config_home: $tmp } "inactive")
  assert-eq (named-observation $inactive "Noctalia theme mode").status "UNPROVEN" "inactive session theme mode unproven"
  assert-eq (named-observation $inactive "GTK Noctalia palettes").status "UNPROVEN" "inactive session gtk palettes unproven"

  let cfg = ($tmp | path join "theme-health-cfg")
  mkdir ($cfg | path join "gtk-3.0") ($cfg | path join "gtk-4.0")
  "@define-color window_bg_color #112233;
" | save --force ($cfg | path join "gtk-3.0" "noctalia.css")
  "@define-color window_bg_color #112233;
" | save --force ($cfg | path join "gtk-4.0" "noctalia.css")
  let ok_obs = (with-env { PATH: $env.NIXCONF_DOCTOR_NO_T3_BIN } {
    workstation-theme-health-observations { config_home: $cfg } "active"
  })
  assert-eq (named-observation $ok_obs "Noctalia theme mode").status "UNPROVEN" "missing noctalia binary mode unproven"
  assert-eq (named-observation $ok_obs "GTK Noctalia palettes").status "PASS" "present gtk noctalia palettes pass"

  rm ($cfg | path join "gtk-4.0" "noctalia.css")
  ^ln -s $env.NIXCONF_NON_EXEC_STORE_FILE ($cfg | path join "gtk-4.0" "noctalia.css")
  let sym_obs = (with-env { PATH: $env.NIXCONF_DOCTOR_NO_T3_BIN } {
    workstation-theme-health-observations { config_home: $cfg } "active"
  })
  assert-eq (named-observation $sym_obs "GTK Noctalia palettes").status "FAIL" "symlinked gtk noctalia palette fails"
}

def test-t3-providers-and-workstation-desktop [tmp: string] {
  let settings_path = ($tmp | path join "doctor-t3-settings.json")
  let exec_bin = $env.NIXCONF_JQ_EXE
  let non_exec_store = $env.NIXCONF_NON_EXEC_STORE_FILE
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
    test-theme-health-observations $tmp
    test-t3-providers-and-workstation-desktop $tmp
    rm -rf $tmp
  } catch { |err|
    rm -rf $tmp
    error make { msg: $err.msg }
  }
}
