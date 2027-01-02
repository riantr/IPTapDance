///|
/// System-level LAN stealth.
///
/// Windows Firewall cannot drop ARP, so a LAN host can still learn this
/// machine's MAC address. What this mode can do:
///   * inbound firewall block rules scoped to LocalSubnet for probe and
///     broadcast protocols: ICMPv4/ICMPv6 echo, NetBIOS/SMB, mDNS, LLMNR,
///     SSDP and WS-Discovery;
///   * stop and disable the network discovery services (SSDP/UPnP/FDResPub);
///   * disable NetBIOS over TCP/IP on every interface.
/// The previous service start values and NetBIOS options are saved in
/// `ipflip-stealth.state` so `--lan-stealth-off` can restore them exactly.

///|
/// Firewall rules installed by `--lan-stealth`: (name, protocol, local ports).
fn stealth_rules() -> Array[(String, String, String)] {
  [
    ("ipflip-stealth-icmpv4", "icmpv4:8,any", ""),
    ("ipflip-stealth-icmpv6", "icmpv6:128,any", ""),
    ("ipflip-stealth-tcp", "TCP", "137-139,445,5357,5358"),
    ("ipflip-stealth-udp", "UDP", "137-139,5353,5355,1900,3702"),
  ]
}

///|
/// Install or replace one inbound stealth rule scoped to LocalSubnet.
async fn install_stealth_rule(
  name : String,
  proto : String,
  localport : String,
) -> Result[String, String] {
  if rule_exists(name) {
    let gone = run_capture("netsh", [
      "advfirewall",
      "firewall",
      "delete",
      "rule",
      "name=" + name,
    ])
    guard gone.exit_code == 0 else {
      return Err("failed to replace firewall rule " + name)
    }
  }
  let args : Array[String] = [
    "advfirewall",
    "firewall",
    "add",
    "rule",
    "name=" + name,
    "dir=in",
    "action=block",
    "protocol=" + proto,
  ]
  if localport != "" {
    args.push("localport=" + localport)
  }
  args.push("remoteip=localsubnet")
  args.push("profile=any")
  args.push("enable=yes")
  let out = run_capture("netsh", args)
  if out.exit_code == 0 {
    Ok("installed " + name)
  } else {
    let detail = out.stderr.trim().to_owned()
    Err(
      "failed to add firewall rule " +
      name +
      (if detail == "" { "" } else { ": " + detail }),
    )
  }
}

///|
/// Remove one stealth firewall rule if present; empty means already absent.
async fn remove_stealth_rule(name : String) -> Result[String, String] {
  guard rule_exists(name) else { return Ok("") }
  let out = run_capture("netsh", [
    "advfirewall",
    "firewall",
    "delete",
    "rule",
    "name=" + name,
  ])
  if out.exit_code == 0 {
    Ok(name)
  } else {
    Err("failed to remove firewall rule " + name)
  }
}

///|
/// PowerShell that records any untracked service/interface in the state file
/// (merging with whatever was saved by an earlier run), then disables the
/// discovery services and NetBIOS over TCP/IP, then reads the result back.
/// It reports `ok` only when every change is confirmed on disk/in the SCM.
fn stealth_enable_script() -> String {
  [
    "$ErrorActionPreference = 'Stop'", "$state = 'ipflip-stealth.state'", "$svcs = @('upnphost','SSDPSRV','FDResPub','fdPHost')",
    "$ifBase = 'HKLM:\\SYSTEM\\CurrentControlSet\\Services\\NetBT\\Parameters\\Interfaces'",
    "$out = ''", "try {", "  if (Test-Path -LiteralPath $state) {", "    $lines = @([IO.File]::ReadAllLines((Join-Path (Get-Location).Path $state)))",
    "    $changed = $false", "  } else {", "    $lines = @('# ipflip stealth state v1')",
    "    $changed = $true", "  }", "  foreach ($s in $svcs) {", "    $key = 'HKLM:\\SYSTEM\\CurrentControlSet\\Services\\' + $s",
    "    if (Test-Path $key) {", "      $known = $false", "      foreach ($l in $lines) { if ($l -like ('service ' + $s + ' *')) { $known = $true } }",
    "      if (-not $known) {", "        $st = (Get-ItemProperty -Path $key -Name Start -ErrorAction SilentlyContinue).Start",
    "        if ($null -eq $st) { $st = 3 }", "        $run = 0", "        $p = Get-Service -Name $s -ErrorAction SilentlyContinue",
    "        if ($p -and $p.Status -eq 'Running') { $run = 1 }", "        $lines += ('service ' + $s + ' ' + [int]$st + ' ' + $run)",
    "        $changed = $true", "      }", "    }", "  }", "  foreach ($k in @(Get-ChildItem -Path $ifBase -ErrorAction SilentlyContinue)) {",
    "    $n = $k.PSChildName", "    $known = $false", "    foreach ($l in $lines) { if ($l -like ('netbios ' + $n + ' *')) { $known = $true } }",
    "    if (-not $known) {", "      $v = (Get-ItemProperty -Path $k.PSPath -Name NetbiosOptions -ErrorAction SilentlyContinue).NetbiosOptions",
    "      if ($null -eq $v) { $old = 'absent' } else { $old = [string][int]$v }",
    "      $lines += ('netbios ' + $n + ' ' + $old)", "      $changed = $true", "    }",
    "  }", "  if ($changed) { [IO.File]::WriteAllLines((Join-Path (Get-Location).Path $state), [string[]]$lines) }",
    "  foreach ($s in $svcs) {", "    $key = 'HKLM:\\SYSTEM\\CurrentControlSet\\Services\\' + $s",
    "    if (Test-Path $key) {", "      New-ItemProperty -Path $key -Name Start -Value 4 -PropertyType DWord -Force | Out-Null",
    "      $p = Get-Service -Name $s -ErrorAction SilentlyContinue", "      if ($p -and $p.Status -ne 'Stopped') { Stop-Service -Name $s -Force -ErrorAction SilentlyContinue }",
    "    }", "  }", "  foreach ($k in @(Get-ChildItem -Path $ifBase -ErrorAction SilentlyContinue)) {",
    "    New-ItemProperty -Path $k.PSPath -Name NetbiosOptions -Value 2 -PropertyType DWord -Force | Out-Null",
    "  }", "  $fail = @()", "  foreach ($s in $svcs) {", "    $key = 'HKLM:\\SYSTEM\\CurrentControlSet\\Services\\' + $s",
    "    if (Test-Path $key) {", "      $now = (Get-ItemProperty -Path $key -Name Start -ErrorAction SilentlyContinue).Start",
    "      if ($null -eq $now -or [int]$now -ne 4) { $fail += ($s + ':StartNotDisabled') }",
    "      $p = Get-Service -Name $s -ErrorAction SilentlyContinue", "      if ($p -and $p.Status -ne 'Stopped') { $fail += ($s + ':StillRunning') }",
    "    }", "  }", "  foreach ($k in @(Get-ChildItem -Path $ifBase -ErrorAction SilentlyContinue)) {",
    "    $now = (Get-ItemProperty -Path $k.PSPath -Name NetbiosOptions -ErrorAction SilentlyContinue).NetbiosOptions",
    "    if ($null -eq $now -or [int]$now -ne 2) { $fail += ($k.PSChildName + ':NetbiosNotDisabled') }",
    "  }", "  if ($fail.Count -gt 0) { $out = 'fail ' + ($fail -join ',') } else { $out = 'ok' }",
    "} catch { $out = 'fail ' + $_.Exception.Message }", "$out",
  ].join("\n")
}

///|
/// PowerShell that restores services and NetBIOS from `ipflip-stealth.state`,
/// verifies every restored value, and only then removes the state file.
/// Without a state file nothing is changed.
fn stealth_disable_script() -> String {
  [
    "$ErrorActionPreference = 'Stop'", "$state = 'ipflip-stealth.state'", "$out = ''",
    "try {", "  if (-not (Test-Path -LiteralPath $state)) {", "    $out = 'ok nostate'",
    "  } else {", "    $startList = @()", "    $svcChecks = @()", "    $nbChecks = @()",
    "    foreach ($line in [IO.File]::ReadAllLines((Join-Path (Get-Location).Path $state))) {",
    "      $t = $line.Trim()", "      if ($t.Length -eq 0 -or $t.StartsWith('#')) { continue }",
    "      $parts = $t -split '\\s+'", "      if ($parts[0] -eq 'service' -and $parts.Length -ge 4) {",
    "        $name = $parts[1]", "        $st = [int]$parts[2]", "        $run = [int]$parts[3]",
    "        $key = 'HKLM:\\SYSTEM\\CurrentControlSet\\Services\\' + $name", "        if (Test-Path $key) {",
    "          New-ItemProperty -Path $key -Name Start -Value $st -PropertyType DWord -Force | Out-Null",
    "          if ($run -eq 1 -and $st -ne 4) { $startList += $name }", "          $svcChecks += ($name + '|' + $st)",
    "        }", "      } elseif ($parts[0] -eq 'netbios' -and $parts.Length -ge 3) {",
    "        $n = $parts[1]", "        $old = $parts[2]", "        $k = 'HKLM:\\SYSTEM\\CurrentControlSet\\Services\\NetBT\\Parameters\\Interfaces\\' + $n",
    "        if (Test-Path $k) {", "          if ($old -eq 'absent') {", "            Remove-ItemProperty -Path $k -Name NetbiosOptions -ErrorAction SilentlyContinue",
    "          } else {", "            New-ItemProperty -Path $k -Name NetbiosOptions -Value ([int]$old) -PropertyType DWord -Force | Out-Null",
    "          }", "          $nbChecks += ($n + '|' + $old)", "        }", "      }",
    "    }", "    foreach ($name in $startList) { Start-Service -Name $name -ErrorAction SilentlyContinue }",
    "    $fail = @()", "    foreach ($c in $svcChecks) {", "      $a = $c -split '\\|'",
    "      $key = 'HKLM:\\SYSTEM\\CurrentControlSet\\Services\\' + $a[0]", "      $v = (Get-ItemProperty -Path $key -Name Start -ErrorAction SilentlyContinue).Start",
    "      if ($null -eq $v -or [int]$v -ne [int]$a[1]) { $fail += ($a[0] + ':StartNotRestored') }",
    "    }", "    foreach ($c in $nbChecks) {", "      $a = $c -split '\\|'", "      $k = 'HKLM:\\SYSTEM\\CurrentControlSet\\Services\\NetBT\\Parameters\\Interfaces\\' + $a[0]",
    "      $v = (Get-ItemProperty -Path $k -Name NetbiosOptions -ErrorAction SilentlyContinue).NetbiosOptions",
    "      if ($a[1] -eq 'absent') {", "        if ($null -ne $v) { $fail += ($a[0] + ':NetbiosNotRemoved') }",
    "      } else {", "        if ($null -eq $v -or [int]$v -ne [int]$a[1]) { $fail += ($a[0] + ':NetbiosNotRestored') }",
    "      }", "    }", "    if ($fail.Count -gt 0) {", "      $out = 'fail ' + ($fail -join ',')",
    "    } else {", "      Remove-Item -LiteralPath $state -ErrorAction SilentlyContinue",
    "      $out = 'ok restored'", "    }", "  }", "} catch { $out = 'fail ' + $_.Exception.Message }",
    "$out",
  ].join("\n")
}

///|
/// Run a stealth PowerShell helper and fold its single-line result.
async fn run_stealth_script(script : String) -> Result[String, String] {
  let out = ps(script)
  if out.has_prefix("ok") {
    Ok(out)
  } else if out == "" {
    Err("stealth helper produced no output")
  } else {
    Err(out)
  }
}

///|
/// Apply LAN stealth: firewall rules, discovery services, NetBIOS over TCP/IP.
pub async fn enable_lan_stealth() -> Result[String, String] {
  guard is_admin() else {
    return Err("LAN stealth requires an elevated shell (Run as administrator)")
  }
  let rules = stealth_rules()
  for r in rules {
    let (name, proto, port) = r
    match install_stealth_rule(name, proto, port) {
      Ok(_) => ()
      Err(msg) => return Err(msg)
    }
  }
  match run_stealth_script(stealth_enable_script()) {
    Ok(_) =>
      Ok(
        "LAN stealth enabled: " +
        rules.length().to_string() +
        " firewall rules (LocalSubnet), discovery services disabled, NetBIOS over TCP/IP disabled",
      )
    Err(msg) =>
      Err(
        "firewall rules installed but failed to disable services/NetBIOS: " +
        msg,
      )
  }
}

///|
/// Remove LAN stealth firewall rules and restore services/NetBIOS from state.
pub async fn disable_lan_stealth() -> Result[String, String] {
  guard is_admin() else {
    return Err("LAN stealth requires an elevated shell (Run as administrator)")
  }
  let mut removed = 0
  let rule_errors : Array[String] = []
  let rules = stealth_rules()
  for r in rules {
    let (name, _, _) = r
    match remove_stealth_rule(name) {
      Ok(gone) => if gone != "" { removed = removed + 1 }
      Err(msg) => rule_errors.push(msg)
    }
  }
  match run_stealth_script(stealth_disable_script()) {
    Ok(status) => {
      let detail = if status == "ok restored" {
        "services and NetBIOS restored from ipflip-stealth.state"
      } else {
        "no saved state (ipflip-stealth.state missing); services and NetBIOS left unchanged"
      }
      let base = "LAN stealth disabled: removed " +
        removed.to_string() +
        " firewall rule(s); " +
        detail
      if rule_errors.length() > 0 {
        Err(
          base +
          "; failed to remove firewall rule(s): " +
          rule_errors.join(", "),
        )
      } else {
        Ok(base)
      }
    }
    Err(msg) => {
      let tail = if rule_errors.length() > 0 {
        " (also failed to remove firewall rule(s): " +
        rule_errors.join(", ") +
        ")"
      } else {
        ""
      }
      Err("restore failed: " + msg + tail)
    }
  }
}
