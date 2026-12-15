///|
/// Reading and writing the IPv4 configuration of a single adapter.
///
/// State is read through PowerShell (locale-independent) and written through
/// `netsh`, which is the only interface that can change a static address.
/// DNS is left untouched unless the user explicitly asks for static servers.

///|
/// Snapshot of the adapter's current IPv4 configuration.
pub(all) struct AdapterState {
  /// IPv4 address currently bound, empty when none.
  ip : String
  /// Host octet of `ip` when it lies inside the pool.
  host : Int32?
  /// Subnet mask reported by netsh, empty when unavailable.
  mask : String
  /// Default gateway, empty when unavailable.
  gateway : String
}

///|
/// Convert a CIDR prefix length into a dotted subnet mask.
pub fn prefix_to_mask(prefix_len : Int32) -> String {
  let parts : Array[String] = []
  let mut remaining = prefix_len
  let mut i = 0
  while i < 4 {
    let n = if remaining >= 8 {
      255
    } else if remaining <= 0 {
      0
    } else {
      256 - (1 << (8 - remaining))
    }
    parts.push(n.to_string())
    remaining = remaining - 8
    i = i + 1
  }
  parts.join(".")
}

///|
/// Read the live IPv4 configuration of `iface`.
///
/// `Get-NetIPAddress` / `Get-NetRoute` are used instead of parsing `netsh`
/// output: their property names are stable across system languages, and they
/// print pure ASCII.
pub async fn read_adapter(iface : String, prefix : String) -> AdapterState {
  let q = ps_quote(iface)
  let ip = ps(
    "(Get-NetIPAddress -InterfaceAlias " +
    q +
    " -AddressFamily IPv4 -ErrorAction SilentlyContinue | Select-Object -First 1).IPAddress",
  )
  let plen = ps(
    "(Get-NetIPAddress -InterfaceAlias " +
    q +
    " -AddressFamily IPv4 -ErrorAction SilentlyContinue | Select-Object -First 1).PrefixLength",
  )
  let gw = ps(
    "(Get-NetRoute -InterfaceAlias " +
    q +
    " -DestinationPrefix '0.0.0.0/0' -ErrorAction SilentlyContinue | Select-Object -First 1).NextHop",
  )
  let mask = match to_int_opt(plen) {
    Some(n) if n >= 0 && n <= 32 => prefix_to_mask(n)
    _ => ""
  }
  let host = host_of_prefix(ip, prefix)
  { ip, host, mask, gateway: gw, }
}

///|
/// Parse an integer, returning `None` for anything non-numeric.
fn to_int_opt(s : String) -> Int32? {
  if s == "" {
    return None
  }
  let v = @string.parse_int(s) catch { _ => return None }
  Some(v)
}

///|
/// Host octet of `ip` when it lies inside `prefix`.
fn host_of_prefix(ip : String, prefix : String) -> Int32? {
  let parts = ip.split(".").collect()
  guard parts.length() == 4 else { return None }
  let head = [parts[0], parts[1], parts[2]]
    .map(fn(p) { p.to_owned() })
    .join(".")
  guard head == prefix else { return None }
  match to_int_opt(parts[3].to_owned()) {
    Some(v) if v >= 0 && v <= 255 => Some(v)
    _ => None
  }
}

///|
/// Apply `ip` as a static address on `iface`.
///
/// The mask and gateway are passed in the same call so the route table is
/// updated atomically with the address. Returns the raw command result so the
/// caller can log a meaningful failure.
pub async fn apply_address(cfg : Config, ip : String) -> (Bool, String) {
  let args = [
    "interface",
    "ip",
    "set",
    "address",
    "name=" + cfg.iface,
    "source=static",
    "address=" + ip,
    "mask=" + cfg.mask,
    "gateway=" + cfg.gateway,
    "gwmetric=1",
  ]
  let out = run_capture("netsh", args)
  if out.exit_code == 0 {
    (true, "")
  } else {
    let detail = out.stderr.trim().to_owned()
    let msg = if detail == "" { out.stdout.trim().to_owned() } else { detail }
    (false, msg)
  }
}

///|
/// Re-apply the configured DNS servers.
///
/// Called after every address change: a static-address switch can drop the
/// resolver list, and an adapter with no DNS cannot resolve anything.
pub async fn apply_dns(cfg : Config) -> (Bool, String) {
  let mut failed = ""
  let mut ok = true
  for i = 0; i < cfg.dns.length(); i = i + 1 {
    let server = cfg.dns[i]
    // The first server replaces the list, later ones are appended.
    let args = if i == 0 {
      [
        "interface",
        "ip",
        "set",
        "dnsservers",
        "name=" + cfg.iface,
        "source=static",
        "address=" + server,
        "validate=no",
      ]
    } else {
      [
        "interface",
        "ip",
        "add",
        "dnsservers",
        "name=" + cfg.iface,
        "address=" + server,
        "index=" + (i + 1).to_string(),
        "validate=no",
      ]
    }
    let out = run_capture("netsh", args)
    if out.exit_code != 0 {
      ok = false
      failed = server + ": " + out.stderr.trim().to_owned()
    }
  }
  (ok, failed)
}

///|
/// Re-apply the configured IPv6 DNS servers, if any.
pub async fn apply_v6_dns(cfg : Config) -> (Bool, String) {
  let mut failed = ""
  let mut ok = true
  for i = 0; i < cfg.v6_dns.length(); i = i + 1 {
    let server = cfg.v6_dns[i]
    let args = if i == 0 {
      [
        "interface",
        "ipv6",
        "set",
        "dnsservers",
        "name=" + cfg.iface,
        "source=static",
        "address=" + server,
        "validate=no",
      ]
    } else {
      [
        "interface",
        "ipv6",
        "add",
        "dnsservers",
        "name=" + cfg.iface,
        "address=" + server,
        "index=" + (i + 1).to_string(),
        "validate=no",
      ]
    }
    let out = run_capture("netsh", args)
    if out.exit_code != 0 {
      ok = false
      failed = server + ": " + out.stderr.trim().to_owned()
    }
  }
  (ok, failed)
}

///|
/// One non-link-local IPv6 address currently configured on the adapter.
pub(all) struct V6AddrInfo {
  ip : String
  prefix_origin : String
  suffix_origin : String
  state : String
}

///|
/// True for `fe80::/10` link-local and loopback addresses, which must never be
/// touched by the rotator.
pub fn is_link_local_v6(ip : String) -> Bool {
  ip == "::1" ||
  ip.has_prefix("fe8") ||
  ip.has_prefix("fe9") ||
  ip.has_prefix("fea") ||
  ip.has_prefix("feb")
}

///|
/// Read every non-link-local IPv6 address of `iface` through PowerShell.
/// Property names are stable across Windows languages and the output is ASCII.
pub async fn read_v6_addresses(iface : String) -> Array[V6AddrInfo] {
  let script = "Get-NetIPAddress -InterfaceAlias " +
    ps_quote(iface) +
    " -AddressFamily IPv6 -ErrorAction SilentlyContinue | ForEach-Object { $_.IPAddress + '|' + $_.PrefixOrigin + '|' + $_.SuffixOrigin + '|' + $_.AddressState }"
  let out : Array[V6AddrInfo] = []
  for line in split_lines(ps(script)) {
    let parts : Array[StringView] = line.split("|").collect()
    guard parts.length() == 4 else { continue }
    let ip = parts[0].trim().to_owned()
    guard ip != "" && !is_link_local_v6(ip) else { continue }
    out.push({
      ip,
      prefix_origin: parts[1].trim().to_owned(),
      suffix_origin: parts[2].trim().to_owned(),
      state: parts[3].trim().to_owned(),
    })
  }
  out
}

///|
/// Read reachable IPv6 neighbours of `iface`. Unreachable cache entries are
/// stale and must not block a candidate address.
pub async fn read_v6_neighbors(iface : String) -> Array[String] {
  let script = "Get-NetNeighbor -InterfaceAlias " +
    ps_quote(iface) +
    " -AddressFamily IPv6 -ErrorAction SilentlyContinue | Where-Object {$_.State -ne 'Unreachable'} | ForEach-Object {$_.IPAddress}"
  let out : Array[String] = []
  for line in split_lines(ps(script)) {
    let ip = line.trim().to_owned()
    if ip != "" && !is_link_local_v6(ip) {
      out.push(ip)
    }
  }
  out
}

///|
/// Add a temporary static IPv6 address. `store=active` keeps it out of the
/// persistent configuration so a reboot restores the original SLAAC setup.
pub async fn add_v6_address(cfg : Config, ip : String) -> (Bool, String) {
  let args = [
    "interface",
    "ipv6",
    "add",
    "address",
    "interface=" + cfg.iface,
    "address=" + ip + "/64",
    "store=active",
    "skipassource=false",
  ]
  let out = run_capture("netsh", args)
  if out.exit_code == 0 {
    (true, "")
  } else {
    let detail = out.stderr.trim().to_owned()
    (false, if detail == "" { out.stdout.trim().to_owned() } else { detail })
  }
}

///|
/// Remove the static IPv6 address installed by the previous cycle.
pub async fn delete_v6_address(cfg : Config, ip : String) -> (Bool, String) {
  let args = [
    "interface",
    "ipv6",
    "delete",
    "address",
    "interface=" + cfg.iface,
    "address=" + ip,
    "store=active",
  ]
  let out = run_capture("netsh", args)
  if out.exit_code == 0 {
    (true, "")
  } else {
    let detail = out.stderr.trim().to_owned()
    (false, if detail == "" { out.stdout.trim().to_owned() } else { detail })
  }
}

///|
/// Deprecate an existing SLAAC / privacy address so new connections prefer
/// the static address we just installed. The address stays bound, so existing
/// connections are not severed.
pub async fn deprecate_v6_address(cfg : Config, ip : String) -> (Bool, String) {
  let args = [
    "interface",
    "ipv6",
    "set",
    "address",
    "interface=" + cfg.iface,
    "address=" + ip,
    "preferredlifetime=0",
    "store=active",
  ]
  let out = run_capture("netsh", args)
  if out.exit_code == 0 {
    (true, "")
  } else {
    let detail = out.stderr.trim().to_owned()
    (false, if detail == "" { out.stdout.trim().to_owned() } else { detail })
  }
}

///|
/// Wait for duplicate-address detection to finish. `Tentative` means DAD is
/// still running; `Duplicate` / `Invalid` mean the address cannot be used.
pub async fn wait_v6_dad(
  iface : String,
  ip : String,
  timeout_ms : Int32,
) -> Bool {
  let script = "(Get-NetIPAddress -InterfaceAlias " +
    ps_quote(iface) +
    " -IPAddress " +
    ps_quote(canonical_ipv6(ip)) +
    " -ErrorAction SilentlyContinue).AddressState"
  let mut waited = 0
  while waited <= timeout_ms {
    let state = ps(script)
    if state == "Preferred" || state == "Deprecated" {
      return true
    }
    if state == "Duplicate" || state == "Invalid" {
      return false
    }
    @async.sleep(100)
    waited = waited + 100
  }
  false
}

///|
/// Final address state after waiting at most `timeout_ms`. Unlike
/// `wait_v6_dad`, this returns the raw state so callers can tell a genuine
/// `Duplicate` from a mere timeout. The poll loop runs inside one PowerShell
/// process, so waiting costs milliseconds instead of one process launch per
/// 100 ms tick.
pub async fn v6_dad_state(
  iface : String,
  ip : String,
  timeout_ms : Int32,
) -> String {
  let script = "$end=(Get-Date).AddMilliseconds(" +
    timeout_ms.to_string() +
    ");$s='';do{$a=Get-NetIPAddress -InterfaceAlias " +
    ps_quote(iface) +
    " -IPAddress " +
    ps_quote(canonical_ipv6(ip)) +
    " -ErrorAction SilentlyContinue;if($a){$s=[string]$a.AddressState};" +
    "if($s -eq 'Preferred' -or $s -eq 'Deprecated' -or $s -eq 'Duplicate'" +
    " -or $s -eq 'Invalid'){break};Start-Sleep -Milliseconds 100}" +
    "while((Get-Date) -lt $end);$s"
  ps(script)
}

///|
/// Current `DadTransmits` of the interface (normally 1).
pub async fn v6_dad_transmits(iface : String) -> Int32 {
  let script = "[string](Get-NetIPInterface -InterfaceAlias " +
    ps_quote(iface) +
    " -AddressFamily IPv6 -ErrorAction SilentlyContinue | Select-Object -First 1 -ExpandProperty DadTransmits)"
  let s = ps(script)
  let n = @string.parse_int(s) catch { _ => 1 }
  if n >= 0 {
    n
  } else {
    1
  }
}

///|
/// Temporarily set `DadTransmits` on the interface. `0` makes a newly added
/// address Preferred without neighbor solicitation, which is needed on links
/// where the upstream device answers DAD for every address in the prefix.
pub async fn set_v6_dad_transmits(iface : String, n : Int32) -> Bool {
  let out = run_capture("netsh", [
    "interface",
    "ipv6",
    "set",
    "interface",
    iface,
    "dadtransmits=" + n.to_string(),
    "store=active",
  ])
  out.exit_code == 0
}
