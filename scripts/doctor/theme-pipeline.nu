# Noctalia theme cache, receipt/bootstrap, GTK appearance, and workstation consumer pipeline observations.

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
  let result = (^python3 $helper --json $root ...$ids | complete)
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

def workstation-pinned-theme-observations [config_home: string, state_home: string] {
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

  let starship_config = ($env.STARSHIP_CONFIG? | default ($state_home | path join "noctalia" "starship.toml"))
  let starship = if not ($starship_config | path exists) or (($starship_config | path type) != "file") {
    { ok: false, value: {} }
  } else {
    try { { ok: true, value: (open $starship_config) } } catch { { ok: false, value: {} } }
  }
  let starship_ok = $starship.ok and (starship-theme-valid $starship.value)
  let starship_check = if $starship_ok {
    observation "Starship projection structure" "PASS" "Noctalia selects a representative complete hex palette"
  } else if not ($starship_config | path exists) {
    observation "Starship projection structure" "FAIL" "Starship projection is absent"
  } else {
    observation "Starship projection structure" "FAIL" "Starship projection is invalid or incomplete"
  }

  {
    selector_check: $selector_check
    tail_checks: [$output_check $starship_check]
  }
}

def workstation-receipt-and-bootstrap-observations [
  state_home: string
  helper_sha256: string
  current_cache_frontier: list<string>
] {
  let receipt_path = ($state_home | path join "noctalia" "theme-apply-receipt.json")
  let receipt_guard = (guarded-runtime-file-state $receipt_path)
  let receipt_raw = if $receipt_guard.state != "file" {
    { ok: false, text: "" }
  } else {
    try { { ok: true, text: (open --raw $receipt_path) } } catch { { ok: false, text: "" } }
  }
  let receipt_document = if not $receipt_raw.ok {
    { ok: false, value: {} }
  } else {
    parse-json-record $receipt_raw.text
  }
  let receipt_sha256 = if $receipt_document.ok {
    $receipt_raw.text | hash sha256
  } else {
    ""
  }
  let receipt_matches_cache = (
    $receipt_document.ok
    and (theme-apply-receipt-valid $receipt_document.value)
    and ($receipt_document.value.inspector_sha256 == $helper_sha256)
    and ($receipt_document.value.frontier == $current_cache_frontier)
  )
  let receipt_check = if $receipt_guard.state == "absent" {
    observation "Noctalia theme apply receipt" "UNPROVEN" "the render worker has not published a terminal receipt"
  } else if $receipt_guard.state == "unsafe" {
    observation "Noctalia theme apply receipt" "FAIL" "the render worker receipt is not a regular non-symlink file"
  } else if not $receipt_document.ok {
    observation "Noctalia theme apply receipt" "FAIL" "the render worker receipt is invalid JSON"
  } else if not (theme-apply-receipt-valid $receipt_document.value) {
    observation "Noctalia theme apply receipt" "FAIL" "the render worker receipt has an invalid schema, mode, palette, inspector, or frontier"
  } else if ($receipt_document.value.inspector_sha256 != $helper_sha256) {
    observation "Noctalia theme apply receipt" "UNPROVEN" "the structurally valid receipt belongs to a different cache-inspector generation"
  } else if ($receipt_document.value.frontier != $current_cache_frontier) {
    observation "Noctalia theme apply receipt" "UNPROVEN" "the structurally valid receipt records a different cache frontier"
  } else {
    observation "Noctalia theme apply receipt" "PASS" "a terminal batch receipt sampled the active inspector and current cache frontier; request-start correlation, hook success, and live refresh remain unproven"
  }

  let bootstrap_status_path = ($state_home | path join "noctalia" "theme-bootstrap-status.json")
  let bootstrap_status_guard = (guarded-runtime-file-state $bootstrap_status_path)
  let bootstrap_status_document = if $bootstrap_status_guard.state != "file" {
    { ok: false, value: {} }
  } else {
    try { parse-json-record (open --raw $bootstrap_status_path) } catch { { ok: false, value: {} } }
  }
  let bootstrap_status_matches = (
    $bootstrap_status_document.ok
    and (theme-bootstrap-status-valid $bootstrap_status_document.value)
    and $receipt_matches_cache
    and ($bootstrap_status_document.value.inspector_sha256 == $helper_sha256)
    and ($bootstrap_status_document.value.receipt_sha256 == $receipt_sha256)
    and ($bootstrap_status_document.value.frontier == $current_cache_frontier)
  )
  let bootstrap_status_check = if $bootstrap_status_guard.state == "absent" {
    observation "Noctalia theme bootstrap status" "UNPROVEN" "the bootstrap has not published a completed request frontier"
  } else if $bootstrap_status_guard.state == "unsafe" {
    observation "Noctalia theme bootstrap status" "FAIL" "the bootstrap status is not a regular non-symlink file"
  } else if not $bootstrap_status_document.ok or not (theme-bootstrap-status-valid $bootstrap_status_document.value) {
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
    receipt_document: $receipt_document
    bootstrap_status_matches: $bootstrap_status_matches
  }
}

def workstation-gtk-appearance-observation [
  receipt_matches_cache: bool
  receipt_document: record
] {
  let graphical_session_result = if (command-exists "systemctl") {
    ^systemctl --user is-active graphical-session.target | complete
  } else {
    { exit_code: 127, stdout: "", stderr: "systemctl is absent from PATH" }
  }
  let graphical_session = if (
    ($graphical_session_result.exit_code == 0)
    and (($graphical_session_result.stdout | str trim) == "active")
  ) {
    "active"
  } else if ($graphical_session_result.stdout | str trim) == "inactive" {
    "inactive"
  } else {
    "unobservable"
  }
  let gtk_theme_result = if ($graphical_session == "active") and (command-exists "gsettings") {
    ^gsettings get org.gnome.desktop.interface gtk-theme | complete
  } else {
    { exit_code: 127, stdout: "", stderr: "an active graphical session and gsettings are required" }
  }
  let color_scheme_result = if ($graphical_session == "active") and (command-exists "gsettings") {
    ^gsettings get org.gnome.desktop.interface color-scheme | complete
  } else {
    { exit_code: 127, stdout: "", stderr: "an active graphical session and gsettings are required" }
  }
  gtk-appearance-observation $graphical_session $receipt_matches_cache (try { $receipt_document.value.mode | into string } catch { "" }) $gtk_theme_result $color_scheme_result
}

def workstation-bat-observations [cache_states: list<record>, config_home: string] {
  let bat_cache_observed = (community-cache-observed $cache_states "bat")
  let bat_root = ($config_home | path join "bat")
  let bat_config = ($bat_root | path join "config")
  let bat_environment_ok = (
    (($env.BAT_THEME? | default "") in ["" "noctalia"])
    and (($env.BAT_CONFIG_PATH? | default "") in ["" $bat_config])
  )
  let bat_selector_check = if not $bat_environment_ok {
    observation "Bat theme selector" "FAIL" "BAT_THEME or BAT_CONFIG_PATH competes with the contracted selector"
  } else if not ($bat_config | path exists) {
    if $bat_cache_observed {
      observation "Bat theme selector" "FAIL" "cache artifacts exist but Bat's theme selector is absent"
    } else {
      observation "Bat theme selector" "UNPROVEN" "the community cache has not initialized Bat's selector"
    }
  } else {
    let config_text = try { { ok: true, value: (open --raw $bat_config) } } catch { { ok: false, value: "" } }
    let selector_ok = (
      $config_text.ok
      and $bat_environment_ok
      and (bat-theme-selector-valid $config_text.value)
    )
    if not $config_text.ok {
      observation "Bat theme selector" "FAIL" "Bat's configuration is unreadable"
    } else if $selector_ok {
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
  let fastfetch_selector_check = if not ($fastfetch_config | path exists) {
    if $fastfetch_cache_observed {
      observation "Fastfetch theme root" "FAIL" "cache artifacts exist but Fastfetch's strict JSON root is absent"
    } else {
      observation "Fastfetch theme root" "UNPROVEN" "Fastfetch's strict JSON root has not been initialized"
    }
  } else if not (command-exists "jq") {
    observation "Fastfetch theme root" "FAIL" "jq is absent; the strict-JSON hook prerequisite cannot be verified"
  } else if not $parsed_fastfetch_config.ok {
    observation "Fastfetch theme root" "FAIL" "Fastfetch's root is not a strict JSON object"
  } else if not ($fastfetch_theme | path exists) {
    if $fastfetch_cache_observed {
      observation "Fastfetch theme root" "FAIL" "the rendered theme needed to verify Fastfetch's root is absent"
    } else {
      observation "Fastfetch theme root" "UNPROVEN" "the community cache has not initialized Fastfetch's theme"
    }
  } else if not $fastfetch_theme_structure_ok {
    observation "Fastfetch theme root" "FAIL" "the rendered Fastfetch theme is not a complete strict JSON theme object"
  } else if $fastfetch_theme_applied_ok {
    observation "Fastfetch theme root" "PASS" "root logo and display exactly match the rendered theme after the upstream logo nudge"
  } else {
    observation "Fastfetch theme root" "FAIL" "the strict JSON root does not contain the rendered theme structure"
  }
  let fastfetch_projection_check = (rendered-projection-observation
    "Fastfetch theme projection"
    $fastfetch_cache_observed
    [{
      exists: $parsed_fastfetch_theme.exists
      ok: $fastfetch_theme_structure_ok
    }]
  )
  [$fastfetch_selector_check $fastfetch_projection_check]
}

def workstation-lazygit-observations [cache_states: list<record>, config_home: string] {
  let lazygit_cache_observed = (community-cache-observed $cache_states "lazygit")
  let lazygit_root = ($config_home | path join "lazygit")
  let lazygit_config = ($lazygit_root | path join "config.yml")
  let lazygit_theme = ($lazygit_root | path join "themes" "noctalia.yml")
  let lazygit_theme_leaf = (inspect-rendered-file $lazygit_theme { |text| lazygit-theme-yaml-valid $text })
  let lazygit_selector_check = if not ($lazygit_config | path exists) {
    if $lazygit_cache_observed {
      observation "Lazygit theme root" "FAIL" "cache artifacts exist but Lazygit's configuration is absent"
    } else {
      observation "Lazygit theme root" "UNPROVEN" "the community cache has not initialized Lazygit's theme block"
    }
  } else {
    let parsed_config = try {
      { ok: true, value: (open --raw $lazygit_config | from yaml) }
    } catch {
      { ok: false, value: {} }
    }
    let parsed_theme = if $lazygit_theme_leaf.readable {
      try {
        { ok: true, value: ($lazygit_theme_leaf.text | from yaml) }
      } catch {
        { ok: false, value: {} }
      }
    } else {
      { ok: false, value: {} }
    }
    let config_theme = try { $parsed_config.value.gui.theme } catch { {} }
    let rendered_theme = try { $parsed_theme.value.gui.theme } catch { {} }
    let theme_matches = (
      $parsed_config.ok
      and $parsed_theme.ok
      and (($rendered_theme | describe) | str starts-with "record")
      and (not ($rendered_theme | columns | is-empty))
      and ($config_theme == $rendered_theme)
    )
    if not $parsed_config.ok {
      observation "Lazygit theme root" "FAIL" "Lazygit's configuration is invalid YAML"
    } else if not $lazygit_theme_leaf.exists {
      if $lazygit_cache_observed {
        observation "Lazygit theme root" "FAIL" "the rendered theme needed to verify Lazygit's root is absent"
      } else {
        observation "Lazygit theme root" "UNPROVEN" "the community cache has not initialized Lazygit's rendered theme"
      }
    } else if not $parsed_theme.ok {
      observation "Lazygit theme root" "FAIL" "the rendered Lazygit theme is invalid YAML"
    } else if $theme_matches {
      observation "Lazygit theme root" "PASS" "the effective gui.theme exactly matches the rendered theme block"
    } else if $lazygit_cache_observed {
      observation "Lazygit theme root" "FAIL" "the effective gui.theme differs from the rendered theme block"
    } else {
      observation "Lazygit theme root" "UNPROVEN" "the community cache has not initialized Lazygit's theme block"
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
    let parsed = try { { ok: true, value: (open $vesktop_settings) } } catch { { ok: false, value: {} } }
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
  } else if not ($zed_settings | path exists) {
    observation "Zed theme selector" "FAIL" "the Zed settings document is absent"
  } else {
    let parsed = try { { ok: true, value: (open $zed_settings) } } catch { { ok: false, value: {} } }
    let selector_ok = try {
      ($parsed.value.theme.mode == "system")
      and ($parsed.value.theme.dark == "Noctalia Dark")
      and ($parsed.value.theme.light == "Noctalia Light")
    } catch {
      false
    }
    if not $parsed.ok {
      observation "Zed theme selector" "FAIL" "the Zed settings document is invalid"
    } else if $selector_ok {
      observation "Zed theme selector" "PASS" "system mode selects standard Noctalia Dark and Light"
    } else {
      observation "Zed theme selector" "FAIL" "mode, dark, or light theme selection differs from policy"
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
  } else if not ($yazi_settings | path exists) {
    observation "Yazi flavor selector" "FAIL" "the Yazi theme document is absent"
  } else {
    let parsed = try { { ok: true, value: (open $yazi_settings) } } catch { { ok: false, value: {} } }
    let selector_ok = try {
      ($parsed.value.flavor.dark == "noctalia")
      and ($parsed.value.flavor.light == "noctalia")
    } catch {
      false
    }
    if not $parsed.ok {
      observation "Yazi flavor selector" "FAIL" "the Yazi theme document is invalid"
    } else if $selector_ok {
      observation "Yazi flavor selector" "PASS" "the noctalia flavor is selected for both modes"
    } else {
      observation "Yazi flavor selector" "FAIL" "dark or light flavor selection differs from policy"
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

def workstation-zen-observations [cache_states: list<record>, config_home: string, cache_home: string] {
  let zen_cache_observed = (community-cache-observed $cache_states "zen-browser")
  let zen_projection_root = ($cache_home | path join "noctalia" "zen-browser")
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
      ($config_home | path join "zen")
      ($env.HOME | path join ".zen")
    ]
    | where { |path| ($path | path exists) and (($path | path type) == "dir") }
  )
  let zen_profile_scan = if ($zen_profile_roots | is-empty) {
    { exit_code: 0, stdout: "", stderr: "" }
  } else if (command-exists "find") {
    ^find ...$zen_profile_roots -mindepth 2 -maxdepth 2 -type f -name "prefs.js" -print | complete
  } else {
    { exit_code: 127, stdout: "", stderr: "find is unavailable" }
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
      let user_chrome = ($profile_root | path join "chrome" "userChrome.css")
      let user_content = ($profile_root | path join "chrome" "userContent.css")
      let user_js = ($profile_root | path join "user.js")
      let chrome_text = try { { ok: true, value: (open --raw $user_chrome) } } catch { { ok: false, value: "" } }
      let content_text = try { { ok: true, value: (open --raw $user_content) } } catch { { ok: false, value: "" } }
      let user_text = try { { ok: true, value: (open --raw $user_js) } } catch { { ok: false, value: "" } }
      let chrome_ok = $chrome_text.ok and ((exact-trimmed-line-count $chrome_text.value $expected_chrome_import) == 1)
      let content_ok = $content_text.ok and ((exact-trimmed-line-count $content_text.value $expected_content_import) == 1)
      let prefs_ok = $user_text.ok and ($expected_prefs | all { |key|
        zen-user-pref-valid $user_text.value $key
      })
      { ok: ($chrome_ok and $content_ok and $prefs_ok) }
    })
    let broken_profiles = ($profile_states | where ok == false | length)
    if $broken_profiles == 0 {
      observation "Zen Browser theme consumer" "PASS" $"all ($profile_states | length) discovered profiles import both leaves and enable both stylesheet preferences"
    } else if $zen_cache_observed {
      observation "Zen Browser theme consumer" "FAIL" $"($broken_profiles) discovered profiles have incomplete imports or stylesheet preferences"
    } else {
      observation "Zen Browser theme consumer" "UNPROVEN" "the community cache has not initialized discovered Zen Browser profiles"
    }
  }
  [$zen_projection_check $zen_consumer_check]
}

def workstation-obsidian-observations [cache_states: list<record>] {
  # The community Obsidian resolver creates snippet directories while
  # discovering outputs. Mirror only its read side here so doctor never
  # initializes a vault merely by observing it.
  let obsidian_vault_scan = if (command-exists "find") {
    ^find $env.HOME -maxdepth 4 -name ".obsidian" -type d -print | complete
  } else {
    { exit_code: 127, stdout: "", stderr: "find is unavailable" }
  }
  let obsidian_vaults = (
    $obsidian_vault_scan.stdout
    | lines
    | where { |path| $path | is-not-empty }
    | uniq
  )
  let obsidian_cache_observed = (community-cache-observed $cache_states "obsidian")
  let obsidian_projection_check = if ($obsidian_vaults | is-empty) {
    observation "Obsidian theme projection" "UNPROVEN" (
      if $obsidian_vault_scan.exit_code == 0 {
        "no Obsidian vault has initialized a configuration"
      } else {
        "Obsidian vault configuration is unobservable"
      }
    )
  } else {
    let snippets = ($obsidian_vaults | each { |vault|
      $vault | path join "snippets" "noctalia.css"
    })
    (rendered-projection-observation
      "Obsidian theme projection"
      $obsidian_cache_observed
      ($snippets | each { |snippet|
        inspect-rendered-file $snippet { |text| obsidian-css-valid $text }
      })
    )
  }
  let obsidian_selector_check = if ($obsidian_vaults | is-empty) {
    observation "Obsidian theme selector" "UNPROVEN" (
      if $obsidian_vault_scan.exit_code == 0 {
        "no Obsidian vault has initialized a configuration"
      } else {
        "Obsidian vault configuration is unobservable"
      }
    )
  } else {
    let appearance_states = ($obsidian_vaults | each { |vault|
      let appearance = ($vault | path join "appearance.json")
      if not ($appearance | path exists) {
        { ok: false }
      } else {
        let parsed = try { { ok: true, value: (open $appearance) } } catch { { ok: false, value: {} } }
        let enabled = try { $parsed.value.enabledCssSnippets } catch { [] }
        let enabled_ok = try { $enabled | any { |snippet| $snippet == "noctalia" } } catch { false }
        { ok: ($parsed.ok and $enabled_ok) }
      }
    })
    let broken_vaults = ($appearance_states | where ok == false | length)
    if $broken_vaults == 0 {
      observation "Obsidian theme selector" "PASS" $"all ($appearance_states | length) discovered vaults enable the noctalia CSS snippet"
    } else if $obsidian_cache_observed {
      observation "Obsidian theme selector" "FAIL" $"($broken_vaults) discovered vaults have a missing, invalid, or disabled CSS snippet selector"
    } else {
      observation "Obsidian theme selector" "UNPROVEN" "the community cache has not initialized discovered vault selectors"
    }
  }
  [$obsidian_projection_check $obsidian_selector_check]
}

def workstation-theme-pipeline-observations [
  config_home: string
  cache_home: string
  state_home: string
] {
  let pinned = (workstation-pinned-theme-observations $config_home $state_home)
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
    $current_cache_frontier)
  let gtk_appearance_check = (workstation-gtk-appearance-observation
    $receipt_state.receipt_matches_cache
    $receipt_state.receipt_document)

  let vesktop = (workstation-vesktop-observations $community_cache_states $config_home)
  let zed = (workstation-zed-observations $community_cache_states $config_home)
  let receipt_projection_check = if not $receipt_state.bootstrap_status_matches {
    observation "Receipt-to-live-leaf palette" "UNPROVEN" "no completed bootstrap status matches the active inspector, receipt, and cache frontier"
  } else if not $vesktop.leaf.exists or not $zed.leaf.exists {
    observation "Receipt-to-live-leaf palette" "UNPROVEN" "Vesktop or Zed has not initialized its rendered leaf"
  } else if not $vesktop.leaf.readable or not $zed.leaf.readable {
    observation "Receipt-to-live-leaf palette" "FAIL" "a rendered live leaf is unreadable or not a regular file"
  } else if (live-theme-projections-match-receipt $receipt_state.receipt_document.value $vesktop.leaf.text $zed.leaf.text) {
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
    ++ (workstation-bat-observations $community_cache_states $config_home)
    ++ (workstation-fastfetch-observations $community_cache_states $config_home)
    ++ (workstation-lazygit-observations $community_cache_states $config_home)
    ++ $vesktop.checks
    ++ $zed.checks
    ++ [$receipt_projection_check]
    ++ (workstation-yazi-observations $community_cache_states $config_home)
    ++ (workstation-zen-observations $community_cache_states $config_home $cache_home)
    ++ (workstation-obsidian-observations $community_cache_states)
  )
}
