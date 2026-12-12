# Noctalia theme file inspection, cache, receipt/bootstrap, GTK appearance, and consumer pipeline observations.

const noctalia_community_template_ids = [
  "bat"
  "discord"
  "fastfetch"
  "lazygit"
  "obsidian"
  "yazi"
  "zed"
  "zen-browser"
]

def active-store-projection [path: string] {
  if not ($path | path exists) or (($path | path type) != "symlink") {
    false
  } else {
    let resolved = try { $path | path expand --strict } catch { "" }
    $resolved | str starts-with "/nix/store/"
  }
}

def inspect-rendered-file [path: string, validator: closure] {
  let guard = (guarded-runtime-file-state $path)
  if $guard.state == "absent" {
    { state: "absent", text: "" }
  } else if $guard.state != "file" {
    { state: "unsafe", text: "" }
  } else {
    let text = try { { ok: true, value: (open --raw $path) } } catch { { ok: false, value: "" } }
    if not $text.ok {
      { state: "unreadable", text: "" }
    } else if (do $validator $text.value) {
      { state: "ok", text: $text.value }
    } else {
      { state: "invalid", text: $text.value }
    }
  }
}

def inspect-store-projection [path: string, validator: closure] {
  let exists = ($path | path exists)
  let store_backed = (active-store-projection $path)
  let text = if $store_backed {
    try { { ok: true, value: (open --raw $path) } } catch { { ok: false, value: "" } }
  } else {
    { ok: false, value: "" }
  }
  {
    path: $path
    exists: $exists
    store_backed: $store_backed
    ok: ($store_backed and $text.ok and (do $validator $text.value))
  }
}

def strict-json-object-inspection [path: string] {
  let guard = (guarded-runtime-file-state $path)
  if $guard.state != "file" {
    return { state: $guard.state, exists: ($guard.state != "absent"), ok: false, value: {} }
  }
  let raw_read = try { { ok: true, text: (open --raw $path) } } catch { { ok: false, text: "" } }
  if not $raw_read.ok {
    return { state: "unreadable", exists: true, ok: false, value: {} }
  }
  if not (command-exists "jq") {
    return { state: "jq-absent", exists: true, ok: false, value: {} }
  }
  let strict = (probe-command "jq" ["-e" 'type == "object"' $path])
  if $strict.exit_code != 0 {
    return { state: "invalid", exists: true, ok: false, value: {} }
  }
  let parsed = (parse-json-record $raw_read.text)
  if not $parsed.ok {
    return { state: "invalid", exists: true, ok: false, value: {} }
  }
  { state: "ok", exists: true, ok: true, value: $parsed.value }
}

def store-backed-selector-observation [name: string, inspections: list<record>] {
  let invalid = ($inspections | where ok == false)
  if ($inspections | is-not-empty) and ($invalid | is-empty) {
    observation $name "PASS" $"all ($inspections | length) selector roots are active store-backed projections"
  } else {
    let paths = ($invalid | get path | str join ", ")
    observation $name "FAIL" $"missing, overridden, unreadable, or invalid selector roots: ($paths)"
  }
}

def rendered-projection-observation [
  name: string
  cache_observed: bool
  inspections: list<record>
] {
  let ok_count = ($inspections | where state == "ok" | length)
  let unsafe_or_invalid_count = ($inspections | where { |item| $item.state in ["unsafe" "invalid"] } | length)
  let unreadable_count = ($inspections | where state == "unreadable" | length)

  if ($inspections | is-not-empty) and ($ok_count == ($inspections | length)) {
    observation $name "PASS" $"all ($inspections | length) rendered outputs pass their format-specific representative structure checks"
  } else if $unsafe_or_invalid_count > 0 {
    observation $name "FAIL" "one or more rendered outputs are not regular files, unresolved, or structurally invalid"
  } else if $unreadable_count > 0 {
    observation $name "UNPROVEN" "one or more rendered outputs are unreadable"
  } else if $ok_count > 0 {
    observation $name "FAIL" "one or more expected rendered outputs are absent"
  } else if not $cache_observed {
    observation $name "UNPROVEN" "the selected community template cache has not been observed"
  } else {
    observation $name "FAIL" $"all ($inspections | length) expected rendered outputs are absent"
  }
}

def parse-community-cache-state [state: any] {
  try {
    let flags = [
      $state.observed
      $state.rerender_ready
      $state.catalog_current
      $state.metadata_current
      $state.bytes_current
      $state.current
    ]
    {
      id: ($state.id | into string)
      observed: ($state.observed == true)
      rerender_ready: ($state.rerender_ready == true)
      catalog_current: ($state.catalog_current == true)
      metadata_current: ($state.metadata_current == true)
      bytes_current: ($state.bytes_current == true)
      content_fingerprint: ($state.content_fingerprint | into string)
      reason: ($state.reason | into string)
      current: (
        ($state.rerender_ready == true)
        and ($state.catalog_current == true)
        and ($state.metadata_current == true)
        and ($state.bytes_current == true)
        and ($state.current == true)
      )
      valid: (
        ($flags | all { |flag| ($flag | describe) == "bool" })
        and (
          ($state.current != true)
          or (($state.content_fingerprint | into string) =~ '^[0-9a-f]{64}$')
        )
      )
    }
  } catch {
    {
      id: ""
      observed: false
      rerender_ready: false
      catalog_current: false
      metadata_current: false
      bytes_current: false
      content_fingerprint: ""
      current: false
      reason: "invalid_inspector_state"
      valid: false
    }
  }
}

def invalid-cache-inspection [reason: string] {
  { ok: false, reason: $reason, catalog_observed: false, catalog_valid: false, states: [] }
}

def community-cache-inspection [
  helper: string
  root: string
  ids: list<string>
] {
  if not (command-exists "python3") {
    return (invalid-cache-inspection "python3 is absent")
  }
  if not ($helper | path exists) {
    return (invalid-cache-inspection "the installed community cache inspector is absent")
  }
  let result = (probe-command "python3" ([$helper "--json" $root] ++ $ids))
  if $result.exit_code != 0 {
    return (invalid-cache-inspection "the installed community cache inspector failed")
  }
  let parsed = (parse-json-record $result.stdout)
  let reported_raw = try { $parsed.value.ids } catch { null }
  let reported_is_list = (($reported_raw | describe) =~ '^(list|table)')
  if not $parsed.ok or not $reported_is_list {
    return (invalid-cache-inspection "the cache inspector returned an invalid contract")
  }
  let selected_ids = try { $parsed.value.selected_ids } catch { [] }
  let catalog_observed = try { $parsed.value.catalog_observed } catch { false }
  let catalog_valid = try { $parsed.value.catalog_valid } catch { false }
  let states = ($reported_raw | each { |state| parse-community-cache-state $state })
  let state_ids = ($states | get id)
  let shape_ok = (
    (($parsed.value.version? | default 0) == 1)
    and ($selected_ids == $ids)
    and ($state_ids == $ids)
    and (($states | where id == "") | is-empty)
    and ($states | all { |state| $state.valid })
    and (($catalog_observed | describe) == "bool")
    and (($catalog_valid | describe) == "bool")
    and ($catalog_observed or not $catalog_valid)
  )
  if not $shape_ok {
    return (invalid-cache-inspection "the cache inspector returned an invalid contract")
  }
  {
    ok: true
    reason: ""
    catalog_observed: $catalog_observed
    catalog_valid: $catalog_valid
    states: ($states | reject valid)
  }
}

def community-cache-observed [states: list<record>, id: string] {
  let matching = ($states | where { |state| $state.id == $id })
  if ($matching | is-empty) {
    false
  } else {
    try { ($matching | first).observed == true } catch { false }
  }
}

def community-current-frontier [states: list<record>] {
  $states
  | where current == true
  | each { |state| $"($state.id):($state.content_fingerprint)" }
  | sort
}

def community-cache-observation [inspection: record] {
  if not $inspection.ok {
    return (observation "Noctalia community template cache" "FAIL" $inspection.reason)
  }
  if $inspection.catalog_observed and not $inspection.catalog_valid {
    return (observation "Noctalia community template cache" "FAIL" "the observed community catalog is invalid")
  }
  if not $inspection.catalog_observed {
    return (observation "Noctalia community template cache" "UNPROVEN" "the community catalog has not been observed")
  }
  let contract_failure_reasons = [
    "invalid_selected_id"
    "catalog_invalid"
    "catalog_entry_absent"
    "catalog_entry_ambiguous"
    "catalog_entry_invalid"
    "inline_catalog_topology_unsupported"
    "manifest_not_catalogued"
  ]
  let contract_failures = ($inspection.states | where { |state|
    ($state.reason? | default "") in $contract_failure_reasons
  })
  let observed = ($inspection.states | where observed == true)
  let unobserved = ($inspection.states | where observed == false)
  let drifted = ($observed | where current == false)
  if not ($contract_failures | is-empty) {
    let details = ($contract_failures | each { |state| $"($state.id):($state.reason)" } | str join ", ")
    observation "Noctalia community template cache" "FAIL" $details
  } else if not ($drifted | is-empty) {
    let details = ($drifted | each { |state|
      let reason = ($state.reason? | default "not_current")
      $"($state.id):($reason)"
    } | str join ", ")
    observation "Noctalia community template cache" "FAIL" $details
  } else if not ($unobserved | is-empty) {
    observation "Noctalia community template cache" "UNPROVEN" $"($unobserved | length) selected caches have no initialized artifacts"
  } else {
    observation "Noctalia community template cache" "PASS" $"all ($inspection.states | length) selected caches match catalog, metadata, and actual bytes"
  }
}

def gsettings-string-value [result: record] {
  $result.stdout | str trim | str trim --char "'"
}

def gtk-appearance-observation [
  graphical_session: string
  receipt_current: bool
  receipt_mode: string
  gtk_theme_result: record
  color_scheme_result: record
] {
  if $graphical_session != "active" {
    observation "GTK appearance selection" "UNPROVEN" (
      if $graphical_session == "inactive" {
        "graphical-session.target is not active"
      } else {
        "graphical-session.target is unobservable"
      }
    )
  } else if not $receipt_current or not ($receipt_mode in ["dark" "light"]) {
    observation "GTK appearance selection" "UNPROVEN" "no current terminal theme receipt supplies the expected mode"
  } else if ($gtk_theme_result.exit_code != 0) or ($color_scheme_result.exit_code != 0) {
    let detail = ([
      (command-detail $gtk_theme_result)
      (command-detail $color_scheme_result)
    ] | where { |part| $part | is-not-empty } | str join ", ")
    observation "GTK appearance selection" "UNPROVEN" (
      if ($detail | is-empty) { "GSettings values are unobservable" } else { $detail }
    )
  } else {
    let expected_theme = if $receipt_mode == "dark" { "adw-gtk3-dark" } else { "adw-gtk3" }
    let expected_scheme = $"prefer-($receipt_mode)"
    let observed_theme = (gsettings-string-value $gtk_theme_result)
    let observed_scheme = (gsettings-string-value $color_scheme_result)
    if ($observed_theme == $expected_theme) and ($observed_scheme == $expected_scheme) {
      observation "GTK appearance selection" "PASS" $"($observed_theme) with ($observed_scheme) matches the current receipt"
    } else {
      observation "GTK appearance selection" "FAIL" $"expected ($expected_theme) with ($expected_scheme), observed ($observed_theme) with ($observed_scheme)"
    }
  }
}

def workstation-pinned-theme-observations [env_ctx: record] {
  let config_home = $env_ctx.config_home
  let state_home = $env_ctx.state_home
  let selector_inspections = [
    (inspect-store-projection
      ($config_home | path join "gtk-3.0" "settings.ini")
      { |text| gtk-settings-valid $text })
    (inspect-store-projection
      ($config_home | path join "gtk-4.0" "settings.ini")
      { |text| gtk-settings-valid $text })
    (inspect-store-projection
      ($config_home | path join "gtk-3.0" "gtk.css")
      { |text| gtk-root-css-valid $text })
    (inspect-store-projection
      ($config_home | path join "gtk-4.0" "gtk.css")
      { |text| gtk-root-css-valid $text })
    (inspect-store-projection
      ($config_home | path join "qt5ct" "qt5ct.conf")
      { |text| qtct-settings-valid $text ($config_home | path join "qt5ct" "colors" "noctalia.conf") 5 })
    (inspect-store-projection
      ($config_home | path join "qt6ct" "qt6ct.conf")
      { |text| qtct-settings-valid $text ($config_home | path join "qt6ct" "colors" "noctalia.conf") 6 })
  ]
  let selector_check = (store-backed-selector-observation
    "GTK and Qt theme selectors"
    $selector_inspections)
  let output_inspections = [
    (inspect-rendered-file ($config_home | path join "btop" "themes" "noctalia.theme") { |text| btop-theme-valid $text })
    (inspect-rendered-file ($config_home | path join "ghostty" "themes" "noctalia") { |text| ghostty-theme-valid $text })
    (inspect-rendered-file ($config_home | path join "gtk-3.0" "noctalia.css") { |text| gtk-theme-valid $text })
    (inspect-rendered-file ($config_home | path join "gtk-4.0" "noctalia.css") { |text| gtk-theme-valid $text })
    (inspect-rendered-file ($config_home | path join "helix" "themes" "noctalia.toml") { |text| helix-theme-valid $text })
    (inspect-rendered-file ($config_home | path join "luciole" "colors.toml") { |text| luciole-theme-valid $text })
    (inspect-rendered-file ($config_home | path join "niri" "noctalia.kdl") { |text| niri-theme-valid $text })
    (inspect-rendered-file ($config_home | path join "qt5ct" "colors" "noctalia.conf") { |text| qt-theme-valid $text })
    (inspect-rendered-file ($config_home | path join "qt6ct" "colors" "noctalia.conf") { |text| qt-theme-valid $text })
  ]
  let output_check = (rendered-projection-observation
    "Pinned theme projection structure"
    true
    $output_inspections
  )

  let expected_starship_config = ($state_home | path join "noctalia" "starship.toml")
  let starship_env_ok = ($env_ctx.starship_config in ["" $expected_starship_config])
  let starship_check = if not $starship_env_ok {
    observation "Starship projection structure" "FAIL" "STARSHIP_CONFIG competes with Noctalia's starship.toml"
  } else {
    let inspected = (inspect-guarded-toml-record $expected_starship_config)
    let guard_failure = (guarded-record-failure-observation
      "Starship projection structure"
      $inspected
      "Starship projection"
      "TOML"
      --absent-status "FAIL")
    if $guard_failure != null {
      $guard_failure
    } else if (resolved-template-text $inspected.raw) and (starship-theme-valid $inspected.value) {
      observation "Starship projection structure" "PASS" "Noctalia selects a representative complete hex palette"
    } else {
      observation "Starship projection structure" "FAIL" "Starship projection is unresolved, invalid, or incomplete"
    }
  }

  {
    selector_check: $selector_check
    tail_checks: [$output_check $starship_check]
  }
}

def workstation-receipt-and-bootstrap-observations [
  state_home: string
  helper_sha256: string
  cache_ok: bool
  current_cache_frontier: list<string>
] {
  let receipt = (inspect-guarded-json-record ($state_home | path join "noctalia" "theme-apply-receipt.json"))
  let receipt_sha256 = if $receipt.state == "ok" { $receipt.raw | hash sha256 } else { "" }
  let receipt_valid = (($receipt.state == "ok") and (theme-apply-receipt-valid $receipt.value))
  let receipt_matches_cache = (
    $cache_ok
    and $receipt_valid
    and ($receipt.value.inspector_sha256 == $helper_sha256)
    and ($receipt.value.frontier == $current_cache_frontier)
  )
  let receipt_guard = (guarded-record-failure-observation
    "Noctalia theme apply receipt"
    $receipt
    "the render worker receipt"
    "JSON"
    --absent-detail "the render worker has not published a terminal receipt")
  let receipt_check = if $receipt_guard != null {
    $receipt_guard
  } else if not $receipt_valid {
    observation "Noctalia theme apply receipt" "FAIL" "the render worker receipt has an invalid schema, mode, palette, inspector, or frontier"
  } else if not $cache_ok {
    observation "Noctalia theme apply receipt" "UNPROVEN" "community cache inspection failed; receipt frontier currency is unobservable"
  } else if ($receipt.value.inspector_sha256 != $helper_sha256) {
    observation "Noctalia theme apply receipt" "UNPROVEN" "the structurally valid receipt belongs to a different cache-inspector generation"
  } else if ($receipt.value.frontier != $current_cache_frontier) {
    observation "Noctalia theme apply receipt" "UNPROVEN" "the structurally valid receipt records a different cache frontier"
  } else {
    observation "Noctalia theme apply receipt" "PASS" "a terminal batch receipt sampled the active inspector and current cache frontier; request-start correlation, hook success, and live refresh remain unproven"
  }

  let bootstrap = (inspect-guarded-json-record ($state_home | path join "noctalia" "theme-bootstrap-status.json"))
  let bootstrap_valid = (($bootstrap.state == "ok") and (theme-bootstrap-status-valid $bootstrap.value))
  let bootstrap_status_matches = (
    $bootstrap_valid
    and $receipt_matches_cache
    and ($bootstrap.value.inspector_sha256 == $helper_sha256)
    and ($bootstrap.value.receipt_sha256 == $receipt_sha256)
    and ($bootstrap.value.frontier == $current_cache_frontier)
  )
  let bootstrap_guard = (guarded-record-failure-observation
    "Noctalia theme bootstrap status"
    $bootstrap
    "the bootstrap status"
    "JSON"
    --absent-detail "the bootstrap has not published a completed request frontier")
  let bootstrap_status_check = if $bootstrap_guard != null {
    $bootstrap_guard
  } else if not $bootstrap_valid {
    observation "Noctalia theme bootstrap status" "FAIL" "the bootstrap status has invalid JSON or schema"
  } else if $bootstrap_status_matches {
    observation "Noctalia theme bootstrap status" "PASS" "current frontier matches inspector and receipt (upstream exposes no per-request queue ID)"
  } else {
    observation "Noctalia theme bootstrap status" "UNPROVEN" "the scheduling status belongs to another inspector, receipt, or cache frontier"
  }

  {
    receipt_check: $receipt_check
    bootstrap_status_check: $bootstrap_status_check
    receipt_matches_cache: $receipt_matches_cache
    receipt_value: $receipt.value
    bootstrap_status_matches: $bootstrap_status_matches
  }
}

def workstation-gtk-appearance-observation [
  graphical_session: string
  receipt_matches_cache: bool
  receipt_value: record
] {
  let receipt_mode = try { $receipt_value.mode | into string } catch { "" }
  let should_query = ($graphical_session == "active") and $receipt_matches_cache and ($receipt_mode in ["dark" "light"])
  let skipped = { exit_code: 127, stdout: "", stderr: "gsettings query skipped" }
  let gtk_theme_result = if $should_query {
    probe-command "gsettings" ["get" "org.gnome.desktop.interface" "gtk-theme"]
  } else {
    $skipped
  }
  let color_scheme_result = if $should_query {
    probe-command "gsettings" ["get" "org.gnome.desktop.interface" "color-scheme"]
  } else {
    $skipped
  }
  gtk-appearance-observation $graphical_session $receipt_matches_cache $receipt_mode $gtk_theme_result $color_scheme_result
}

def workstation-bat-observations [cache_states: list<record>, env_ctx: record] {
  let bat_cache_observed = (community-cache-observed $cache_states "bat")
  let bat_root = ($env_ctx.config_home | path join "bat")
  let bat_config = ($bat_root | path join "config")
  let bat_environment_ok = (
    ($env_ctx.bat_theme in ["" "noctalia"])
    and ($env_ctx.bat_config_path in ["" $bat_config])
  )
  let bat_config_guard = (guarded-runtime-file-state $bat_config)
  let bat_selector_check = if not $bat_environment_ok {
    observation "Bat theme selector" "FAIL" "BAT_THEME or BAT_CONFIG_PATH competes with the contracted selector"
  } else if $bat_config_guard.state == "absent" {
    if $bat_cache_observed {
      observation "Bat theme selector" "FAIL" "cache artifacts exist but Bat's theme selector is absent"
    } else {
      observation "Bat theme selector" "UNPROVEN" "the community cache has not initialized Bat's selector"
    }
  } else if $bat_config_guard.state != "file" {
    observation "Bat theme selector" "FAIL" "Bat's configuration is not a regular non-symlink file"
  } else {
    let config_text = try { { ok: true, value: (open --raw $bat_config) } } catch { { ok: false, value: "" } }
    if not $config_text.ok {
      observation "Bat theme selector" "UNPROVEN" "Bat's configuration is unreadable"
    } else if (bat-theme-selector-valid $config_text.value) {
      observation "Bat theme selector" "PASS" "the sole Bat theme selector is noctalia"
    } else {
      observation "Bat theme selector" "FAIL" "Bat must have one noctalia selector and no competing environment override"
    }
  }
  let bat_theme = ($bat_root | path join "themes" "noctalia.tmTheme")
  let bat_projection_check = (rendered-projection-observation
    "Bat theme projection"
    $bat_cache_observed
    [(inspect-rendered-file $bat_theme { |text| tmtheme-valid $text })]
  )
  [$bat_selector_check $bat_projection_check]
}

def workstation-fastfetch-observations [cache_states: list<record>, config_home: string] {
  let fastfetch_cache_observed = (community-cache-observed $cache_states "fastfetch")
  let fastfetch_root = ($config_home | path join "fastfetch")
  let fastfetch_config = ($fastfetch_root | path join "config.jsonc")
  let fastfetch_theme = ($fastfetch_root | path join "themes" "noctalia.jsonc")
  let parsed_fastfetch_config = (strict-json-object-inspection $fastfetch_config)
  let parsed_fastfetch_theme = (strict-json-object-inspection $fastfetch_theme)
  let fastfetch_theme_structure_ok = (
    $parsed_fastfetch_theme.ok
    and (fastfetch-theme-record-valid $parsed_fastfetch_theme.value)
  )
  let fastfetch_theme_applied_ok = (
    $parsed_fastfetch_config.ok
    and $fastfetch_theme_structure_ok
    and (fastfetch-theme-applied $parsed_fastfetch_config.value $parsed_fastfetch_theme.value)
  )
  let fastfetch_selector_check = match $parsed_fastfetch_config.state {
    "absent" => (
      if $fastfetch_cache_observed {
        observation "Fastfetch theme root" "FAIL" "cache artifacts exist but Fastfetch's strict JSON root is absent"
      } else {
        observation "Fastfetch theme root" "UNPROVEN" "Fastfetch's strict JSON root has not been initialized"
      }
    )
    "unsafe" => (observation "Fastfetch theme root" "FAIL" "Fastfetch's root is not a regular non-symlink file")
    "unreadable" => (observation "Fastfetch theme root" "UNPROVEN" "Fastfetch's root is unreadable")
    "jq-absent" => (observation "Fastfetch theme root" "FAIL" "jq is absent; the strict-JSON hook prerequisite cannot be verified")
    "invalid" => (observation "Fastfetch theme root" "FAIL" "Fastfetch's root is not a strict JSON object")
    _ => (
      match $parsed_fastfetch_theme.state {
        "absent" => (
          if $fastfetch_cache_observed {
            observation "Fastfetch theme root" "FAIL" "the rendered theme needed to verify Fastfetch's root is absent"
          } else {
            observation "Fastfetch theme root" "UNPROVEN" "the community cache has not initialized Fastfetch's theme"
          }
        )
        "unsafe" => (observation "Fastfetch theme root" "FAIL" "the rendered Fastfetch theme is not a regular non-symlink file")
        "unreadable" => (observation "Fastfetch theme root" "UNPROVEN" "the rendered Fastfetch theme is unreadable")
        "jq-absent" => (observation "Fastfetch theme root" "FAIL" "jq is absent; the strict-JSON hook prerequisite cannot be verified")
        _ => (
          if not $fastfetch_theme_structure_ok {
            observation "Fastfetch theme root" "FAIL" "the rendered Fastfetch theme is not a complete strict JSON theme object"
          } else if $fastfetch_theme_applied_ok {
            observation "Fastfetch theme root" "PASS" "root logo and display exactly match the rendered theme after the upstream logo nudge"
          } else {
            observation "Fastfetch theme root" "FAIL" "the strict JSON root does not contain the rendered theme structure"
          }
        )
      }
    )
  }
  let fastfetch_projection_check = match $parsed_fastfetch_theme.state {
    "jq-absent" => (observation "Fastfetch theme projection" "FAIL" "jq is absent; the strict-JSON hook prerequisite cannot be verified")
    _ => (
      rendered-projection-observation
        "Fastfetch theme projection"
        $fastfetch_cache_observed
        [{
          state: (
            if $fastfetch_theme_structure_ok {
              "ok"
            } else if ($parsed_fastfetch_theme.state in ["absent" "unsafe" "unreadable"]) {
              $parsed_fastfetch_theme.state
            } else {
              "invalid"
            }
          )
        }]
    )
  }
  [$fastfetch_selector_check $fastfetch_projection_check]
}

def workstation-lazygit-observations [cache_states: list<record>, config_home: string] {
  let lazygit_cache_observed = (community-cache-observed $cache_states "lazygit")
  let lazygit_root = ($config_home | path join "lazygit")
  let lazygit_config = ($lazygit_root | path join "config.yml")
  let lazygit_theme = ($lazygit_root | path join "themes" "noctalia.yml")
  let inspected_theme = (inspect-guarded-yaml-record $lazygit_theme)
  let theme_valid = (
    ($inspected_theme.state == "ok")
    and (resolved-template-text $inspected_theme.raw)
    and (lazygit-theme-record-valid $inspected_theme.value)
  )
  let lazygit_theme_leaf = {
    state: (
      if $theme_valid {
        "ok"
      } else if ($inspected_theme.state in ["absent" "unsafe" "unreadable"]) {
        $inspected_theme.state
      } else {
        "invalid"
      }
    )
    text: $inspected_theme.raw
  }

  let inspected_config = (inspect-guarded-yaml-record $lazygit_config)
  let config_failure = (guarded-record-failure-observation
    "Lazygit theme root"
    $inspected_config
    "Lazygit's configuration"
    "YAML"
    --absent-status (if $lazygit_cache_observed { "FAIL" } else { "UNPROVEN" })
    --absent-detail (
      if $lazygit_cache_observed {
        "cache artifacts exist but Lazygit's configuration is absent"
      } else {
        "the community cache has not initialized Lazygit's theme block"
      }
    ))
  let lazygit_selector_check = if $config_failure != null {
    $config_failure
  } else {
    let theme_failure = (guarded-record-failure-observation
      "Lazygit theme root"
      $inspected_theme
      "the rendered Lazygit theme"
      "YAML"
      --absent-status (if $lazygit_cache_observed { "FAIL" } else { "UNPROVEN" })
      --absent-detail (
        if $lazygit_cache_observed {
          "the rendered theme needed to verify Lazygit's root is absent"
        } else {
          "the community cache has not initialized Lazygit's rendered theme"
        }
      ))
    if $theme_failure != null {
      $theme_failure
    } else if not $theme_valid {
      observation "Lazygit theme root" "FAIL" "the rendered Lazygit theme is unresolved or structurally invalid"
    } else {
      let config_theme = try { $inspected_config.value.gui.theme } catch { {} }
      let rendered_theme = try { $inspected_theme.value.gui.theme } catch { {} }
      if $config_theme == $rendered_theme {
        observation "Lazygit theme root" "PASS" "the effective gui.theme exactly matches the rendered theme block"
      } else if $lazygit_cache_observed {
        observation "Lazygit theme root" "FAIL" "the effective gui.theme differs from the rendered theme block"
      } else {
        observation "Lazygit theme root" "UNPROVEN" "the community cache has not initialized Lazygit's theme block"
      }
    }
  }
  let lazygit_projection_check = (rendered-projection-observation
    "Lazygit theme projection"
    $lazygit_cache_observed
    [$lazygit_theme_leaf]
  )
  [$lazygit_selector_check $lazygit_projection_check]
}

def workstation-vesktop-observations [cache_states: list<record>, config_home: string] {
  let vesktop_root = ($config_home | path join "vesktop")
  let vesktop_settings = ($vesktop_root | path join "settings" "settings.json")
  let vesktop_selector_check = if not ($vesktop_root | path exists) {
    observation "Vesktop theme selector" "UNPROVEN" "Vesktop has not initialized its configuration"
  } else if not ($vesktop_settings | path exists) {
    observation "Vesktop theme selector" "FAIL" "the Vencord settings document is absent"
  } else {
    let raw_settings = try { { ok: true, text: (open --raw $vesktop_settings) } } catch { { ok: false, text: "" } }
    if not $raw_settings.ok {
      observation "Vesktop theme selector" "UNPROVEN" "the Vencord settings document is unreadable"
    } else {
      let parsed = (parse-json-record $raw_settings.text)
      let enabled_themes = try {
        $parsed.value.enabledThemes | each { |theme| $theme | into string }
      } catch {
        []
      }
      if not $parsed.ok {
        observation "Vesktop theme selector" "FAIL" "the Vencord settings document is invalid"
      } else if $enabled_themes == ["noctalia.theme.css"] {
        observation "Vesktop theme selector" "PASS" "only the Noctalia color theme is enabled"
      } else {
        observation "Vesktop theme selector" "FAIL" "enabledThemes differs from the single-theme contract"
      }
    }
  }
  let vesktop_theme_leaf = (
    inspect-rendered-file ($vesktop_root | path join "themes" "noctalia.theme.css") { |text| vesktop-css-valid $text }
  )
  let vesktop_projection_check = (rendered-projection-observation
    "Vesktop theme projection"
    (community-cache-observed $cache_states "discord")
    [$vesktop_theme_leaf]
  )
  {
    checks: [$vesktop_selector_check $vesktop_projection_check]
    leaf: $vesktop_theme_leaf
  }
}

def workstation-zed-observations [cache_states: list<record>, config_home: string] {
  let zed_root = ($config_home | path join "zed")
  let zed_settings = ($zed_root | path join "settings.json")
  let zed_selector_check = if not ($zed_root | path exists) {
    observation "Zed theme selector" "UNPROVEN" "Zed has not initialized its configuration"
  } else {
    let inspected = (inspect-guarded-json-record $zed_settings)
    let guard_failure = (guarded-record-failure-observation
      "Zed theme selector"
      $inspected
      "the Zed settings document"
      "JSON"
      --absent-status "FAIL")
    if $guard_failure != null {
      $guard_failure
    } else {
      let selector_ok = try {
        ($inspected.value.theme.mode == "system")
        and ($inspected.value.theme.dark == "Noctalia Dark")
        and ($inspected.value.theme.light == "Noctalia Light")
      } catch {
        false
      }
      if $selector_ok {
        observation "Zed theme selector" "PASS" "system mode selects standard Noctalia Dark and Light"
      } else {
        observation "Zed theme selector" "FAIL" "mode, dark, or light theme selection differs from policy"
      }
    }
  }
  let zed_theme_leaf = (
    inspect-rendered-file ($zed_root | path join "themes" "noctalia.json") { |text| zed-theme-json-valid $text }
  )
  let zed_projection_check = (rendered-projection-observation
    "Zed theme projection"
    (community-cache-observed $cache_states "zed")
    [$zed_theme_leaf]
  )
  {
    checks: [$zed_selector_check $zed_projection_check]
    leaf: $zed_theme_leaf
  }
}

def workstation-yazi-observations [cache_states: list<record>, config_home: string] {
  let yazi_root = ($config_home | path join "yazi")
  let yazi_settings = ($yazi_root | path join "theme.toml")
  let yazi_selector_check = if not ($yazi_root | path exists) {
    observation "Yazi flavor selector" "UNPROVEN" "Yazi has not initialized its configuration"
  } else {
    let inspected = (inspect-guarded-toml-record $yazi_settings)
    let guard_failure = (guarded-record-failure-observation
      "Yazi flavor selector"
      $inspected
      "the Yazi theme document"
      "TOML"
      --absent-status "FAIL")
    if $guard_failure != null {
      $guard_failure
    } else {
      let selector_ok = try {
        ($inspected.value.flavor.dark == "noctalia")
        and ($inspected.value.flavor.light == "noctalia")
      } catch {
        false
      }
      if $selector_ok {
        observation "Yazi flavor selector" "PASS" "the noctalia flavor is selected for both modes"
      } else {
        observation "Yazi flavor selector" "FAIL" "dark or light flavor selection differs from policy"
      }
    }
  }
  let yazi_flavor_root = ($yazi_root | path join "flavors" "noctalia.yazi")
  let yazi_projection_check = (rendered-projection-observation
    "Yazi flavor projection"
    (community-cache-observed $cache_states "yazi")
    [
      (inspect-rendered-file ($yazi_flavor_root | path join "flavor.toml") { |text| yazi-flavor-toml-valid $text })
      (inspect-rendered-file ($yazi_flavor_root | path join "tmtheme.xml") { |text| tmtheme-valid $text })
    ]
  )
  [$yazi_selector_check $yazi_projection_check]
}

def workstation-zen-observations [cache_states: list<record>, env_ctx: record] {
  let zen_cache_observed = (community-cache-observed $cache_states "zen-browser")
  let zen_projection_root = ($env_ctx.cache_home | path join "noctalia" "zen-browser")
  let zen_chrome_leaf = ($zen_projection_root | path join "zen-userChrome.css")
  let zen_content_leaf = ($zen_projection_root | path join "zen-userContent.css")
  let zen_projection_check = (rendered-projection-observation
    "Zen Browser theme projection"
    $zen_cache_observed
    [
      (inspect-rendered-file $zen_chrome_leaf { |text| zen-chrome-css-valid $text })
      (inspect-rendered-file $zen_content_leaf { |text| zen-content-css-valid $text })
    ]
  )
  let zen_profile_roots = (
    [
      ($env_ctx.config_home | path join "zen")
      ($env_ctx.home | path join ".zen")
    ]
    | where { |path| ($path | path exists) and (($path | path type) == "dir") }
  )
  let zen_profile_scan = if ($zen_profile_roots | is-empty) {
    { exit_code: 0, stdout: "", stderr: "" }
  } else {
    probe-command "find" ($zen_profile_roots ++ ["-mindepth" "2" "-maxdepth" "2" "-type" "f" "-name" "prefs.js" "-print"])
  }
  let zen_profile_prefs = (
    $zen_profile_scan.stdout
    | lines
    | where { |path| $path | is-not-empty }
    | uniq
  )
  let zen_consumer_check = if ($zen_profile_prefs | is-empty) {
    observation "Zen Browser theme consumer" "UNPROVEN" (
      if $zen_profile_scan.exit_code == 0 {
        "no Zen Browser profile has initialized prefs.js"
      } else {
        "Zen Browser profiles are unobservable"
      }
    )
  } else {
    let expected_chrome_import = $"@import \"($zen_chrome_leaf)\";"
    let expected_content_import = $"@import \"($zen_content_leaf)\";"
    let expected_prefs = [
      "devtools.chrome.enabled"
      "toolkit.legacyUserProfileCustomizations.stylesheets"
    ]
    let profile_states = ($zen_profile_prefs | each { |prefs|
      let profile_root = ($prefs | path dirname)
      let chrome_state = (inspect-rendered-file
        ($profile_root | path join "chrome" "userChrome.css")
        { |text| (exact-trimmed-line-count $text $expected_chrome_import) == 1 })
      let content_state = (inspect-rendered-file
        ($profile_root | path join "chrome" "userContent.css")
        { |text| (exact-trimmed-line-count $text $expected_content_import) == 1 })
      let user_state = (inspect-rendered-file
        ($profile_root | path join "user.js")
        { |text| $expected_prefs | all { |key| zen-user-pref-valid $text $key } })
      let states = [$chrome_state.state $content_state.state $user_state.state]
      if ($states | all { |state| $state == "ok" }) {
        { status: "ok" }
      } else if ($states | any { |state| $state in ["unsafe" "invalid"] }) {
        { status: "invalid" }
      } else if ($states | any { |state| $state == "unreadable" }) {
        { status: "unreadable" }
      } else {
        { status: "absent" }
      }
    })
    let invalid_profiles = ($profile_states | where status == "invalid" | length)
    let unreadable_profiles = ($profile_states | where status == "unreadable" | length)
    let absent_profiles = ($profile_states | where status == "absent" | length)
    if ($invalid_profiles == 0) and ($unreadable_profiles == 0) and ($absent_profiles == 0) and ($zen_profile_scan.exit_code == 0) {
      observation "Zen Browser theme consumer" "PASS" $"all ($profile_states | length) discovered profiles import both leaves and enable both stylesheet preferences"
    } else if $invalid_profiles > 0 {
      observation "Zen Browser theme consumer" "FAIL" $"($invalid_profiles) discovered profiles have unsafe, invalid, or incomplete imports or stylesheet preferences"
    } else if $unreadable_profiles > 0 {
      observation "Zen Browser theme consumer" "UNPROVEN" $"($unreadable_profiles) discovered profiles have unreadable theme consumer files"
    } else if ($absent_profiles == 0) {
      observation "Zen Browser theme consumer" "UNPROVEN" "discovered profiles passed, but profile discovery exited with errors"
    } else if $zen_cache_observed {
      observation "Zen Browser theme consumer" "FAIL" $"($absent_profiles) discovered profiles are missing imports or stylesheet preferences"
    } else {
      observation "Zen Browser theme consumer" "UNPROVEN" "the community cache has not initialized discovered Zen Browser profiles"
    }
  }
  [$zen_projection_check $zen_consumer_check]
}

def workstation-obsidian-observations [cache_states: list<record>, env_ctx: record] {
  # The community Obsidian resolver creates snippet directories while
  # discovering outputs. Mirror only its read side here so doctor never
  # initializes a vault merely by observing it.
  let obsidian_vault_scan = (
    probe-command "find" [$env_ctx.home "-maxdepth" "4" "-name" ".obsidian" "-type" "d" "-print"]
  )
  let obsidian_vaults = (
    $obsidian_vault_scan.stdout
    | lines
    | where { |path| $path | is-not-empty }
    | uniq
  )
  if ($obsidian_vaults | is-empty) {
    let detail = if $obsidian_vault_scan.exit_code == 0 {
      "no Obsidian vault has initialized a configuration"
    } else {
      "Obsidian vault configuration is unobservable"
    }
    return [
      (observation "Obsidian theme projection" "UNPROVEN" $detail)
      (observation "Obsidian theme selector" "UNPROVEN" $detail)
    ]
  }
  let obsidian_cache_observed = (community-cache-observed $cache_states "obsidian")
  let snippets = ($obsidian_vaults | each { |vault|
    $vault | path join "snippets" "noctalia.css"
  })
  let obsidian_projection_base = (rendered-projection-observation
    "Obsidian theme projection"
    $obsidian_cache_observed
    ($snippets | each { |snippet|
      inspect-rendered-file $snippet { |text| obsidian-css-valid $text }
    })
  )
  let obsidian_projection_check = if ($obsidian_projection_base.status == "PASS") and ($obsidian_vault_scan.exit_code != 0) {
    observation "Obsidian theme projection" "UNPROVEN" "discovered vaults passed, but vault discovery exited with errors"
  } else {
    $obsidian_projection_base
  }
  let appearance_states = ($obsidian_vaults | each { |vault|
    let inspected = (inspect-guarded-json-record ($vault | path join "appearance.json"))
    if $inspected.state == "ok" {
      let enabled = try { $inspected.value.enabledCssSnippets } catch { [] }
      let enabled_ok = try { $enabled | any { |snippet| $snippet == "noctalia" } } catch { false }
      { status: (if $enabled_ok { "ok" } else { "invalid" }) }
    } else if ($inspected.state in ["unsafe" "invalid"]) {
      { status: "invalid" }
    } else if $inspected.state == "unreadable" {
      { status: "unreadable" }
    } else {
      { status: "absent" }
    }
  })
  let invalid_vaults = ($appearance_states | where status == "invalid" | length)
  let unreadable_vaults = ($appearance_states | where status == "unreadable" | length)
  let absent_vaults = ($appearance_states | where status == "absent" | length)
  let obsidian_selector_check = if ($invalid_vaults == 0) and ($unreadable_vaults == 0) and ($absent_vaults == 0) and ($obsidian_vault_scan.exit_code == 0) {
    observation "Obsidian theme selector" "PASS" $"all ($appearance_states | length) discovered vaults enable the noctalia CSS snippet"
  } else if $invalid_vaults > 0 {
    observation "Obsidian theme selector" "FAIL" $"($invalid_vaults) discovered vaults have an unsafe, invalid, or disabled CSS snippet selector"
  } else if $unreadable_vaults > 0 {
    observation "Obsidian theme selector" "UNPROVEN" $"($unreadable_vaults) discovered vaults have an unreadable appearance.json"
  } else if $absent_vaults == 0 {
    observation "Obsidian theme selector" "UNPROVEN" "discovered vaults passed, but vault discovery exited with errors"
  } else if $obsidian_cache_observed {
    observation "Obsidian theme selector" "FAIL" $"($absent_vaults) discovered vaults are missing appearance.json"
  } else {
    observation "Obsidian theme selector" "UNPROVEN" "the community cache has not initialized discovered vault selectors"
  }
  [$obsidian_projection_check $obsidian_selector_check]
}

def workstation-theme-pipeline-observations [
  env_ctx: record
  graphical_session: string
] {
  let config_home = $env_ctx.config_home
  let state_home = $env_ctx.state_home
  let pinned = (workstation-pinned-theme-observations $env_ctx)
  let community_cache_root = ($state_home | path join "noctalia" "community-templates")
  let community_cache_helper = ($config_home | path join "nixconf" "community-cache-ready.py")
  let helper_is_active = (active-store-projection $community_cache_helper)
  let helper_sha256 = if $helper_is_active {
    try { open --raw $community_cache_helper | hash sha256 } catch { "" }
  } else {
    ""
  }
  let community_cache = if $helper_is_active {
    (community-cache-inspection
      $community_cache_helper
      $community_cache_root
      $noctalia_community_template_ids)
  } else {
    invalid-cache-inspection "the active Home Manager generation does not expose a store-backed cache inspector"
  }
  let community_cache_states = $community_cache.states
  let community_cache_check = (community-cache-observation $community_cache)
  let current_cache_frontier = (community-current-frontier $community_cache_states)

  let receipt_state = (workstation-receipt-and-bootstrap-observations
    $state_home
    $helper_sha256
    $community_cache.ok
    $current_cache_frontier)
  let gtk_appearance_check = (workstation-gtk-appearance-observation
    $graphical_session
    $receipt_state.receipt_matches_cache
    $receipt_state.receipt_value)

  let vesktop = (workstation-vesktop-observations $community_cache_states $config_home)
  let zed = (workstation-zed-observations $community_cache_states $config_home)
  let receipt_projection_check = if not $receipt_state.bootstrap_status_matches {
    observation "Receipt-to-live-leaf palette" "UNPROVEN" "no completed bootstrap status matches the active inspector, receipt, and cache frontier"
  } else if ($vesktop.leaf.state == "absent") or ($zed.leaf.state == "absent") {
    observation "Receipt-to-live-leaf palette" "UNPROVEN" "Vesktop or Zed has not initialized its rendered leaf"
  } else if ($vesktop.leaf.state == "unsafe") or ($zed.leaf.state == "unsafe") {
    observation "Receipt-to-live-leaf palette" "FAIL" "a rendered live leaf is not a regular non-symlink file"
  } else if ($vesktop.leaf.state == "unreadable") or ($zed.leaf.state == "unreadable") {
    observation "Receipt-to-live-leaf palette" "UNPROVEN" "a rendered live leaf is unreadable"
  } else if (live-theme-projections-match-receipt $receipt_state.receipt_value $vesktop.leaf.text $zed.leaf.text) {
    observation "Receipt-to-live-leaf palette" "PASS" "Vesktop and the receipt-selected Zed variant agree with the terminal receipt palette"
  } else {
    observation "Receipt-to-live-leaf palette" "FAIL" "Vesktop or the receipt-selected Zed variant differs from the terminal receipt palette"
  }

  (
    [
      $community_cache_check
      $receipt_state.receipt_check
      $receipt_state.bootstrap_status_check
      $pinned.selector_check
      $gtk_appearance_check
    ]
    ++ $pinned.tail_checks
    ++ (workstation-bat-observations $community_cache_states $env_ctx)
    ++ (workstation-fastfetch-observations $community_cache_states $config_home)
    ++ (workstation-lazygit-observations $community_cache_states $config_home)
    ++ $vesktop.checks
    ++ $zed.checks
    ++ [$receipt_projection_check]
    ++ (workstation-yazi-observations $community_cache_states $config_home)
    ++ (workstation-zen-observations $community_cache_states $env_ctx)
    ++ (workstation-obsidian-observations $community_cache_states $env_ctx)
  )
}
