///|
/// Remote endpoint blocking.
///
/// The monitor can identify which process talks to which peer, but a block has
/// to survive process restarts. Windows Defender Firewall is the right layer:
/// an outbound rule for one remote address and TCP port stops new requests
/// from every process, and can be removed later without touching the adapter.
///
/// Existing TCP connections are not torn down by a firewall rule, so blocking
/// also kills the processes that currently own a matching connection unless
/// `--block-keep` is supplied.

///|
/// One remote TCP endpoint. Port `0` means every TCP port.
pub(all) struct RemoteEndpoint {
  addr : String
  port : Int32
}

///|
/// Human-readable, bracketed form used by the monitor and by the CLI help.
pub fn RemoteEndpoint::text(self : RemoteEndpoint) -> String {
  let a = self.addr
  let host = if a.contains(":") { "[" + a + "]" } else { a }
  if self.port == 0 {
    host
  } else {
    host + ":" + self.port.to_string()
  }
}

///|
/// Strip a zone index so `fe80::1%12` can be compared with `fe80::1`.
fn bare_ip(s : String) -> String {
  let parts : Array[StringView] = s.trim().split("%").collect()
  parts[0].to_owned()
}

///|
/// True when two addresses denote the same host. IPv6 is compared hextet by
/// hextet so compressed and expanded spellings match.
pub fn same_ip(a0 : String, b0 : String) -> Bool {
  let a = bare_ip(a0)
  let b = bare_ip(b0)
  if a.equal_ignore_ascii_case(b) {
    return true
  }
  match parse_ipv6(a) {
    Some(x) =>
      match parse_ipv6(b) {
        Some(y) => {
          if x.length() != y.length() {
            return false
          }
          for i = 0; i < x.length(); i = i + 1 {
            if x[i] != y[i] {
              return false
            }
          }
          true
        }
        None => false
      }
    None => false
  }
}

///|
/// True when a connection belongs to `ep`. A zero port matches any port.
pub fn endpoint_matches(
  ep : RemoteEndpoint,
  addr : String,
  port : Int32,
) -> Bool {
  (ep.port == 0 || ep.port == port) && same_ip(ep.addr, addr)
}

///|
/// Canonical address passed to `netsh`: IPv6 is expanded to eight hextets so
/// that no compressed form is ever misread as a port specification.
fn canonical_ip(addr : String) -> String {
  match parse_ipv6(bare_ip(addr)) {
    Some(h) => {
      let out = StringBuilder()
      for i = 0; i < h.length(); i = i + 1 {
        if i > 0 {
          out.write_char(':')
        }
        out.write_string(hex4(h[i]))
      }
      out.to_string()
    }
    None => addr.trim().to_owned()
  }
}

///|
/// Parse one decimal octet of an IPv4 address.
fn parse_octet(s : String) -> Int32? {
  let v = @string.parse_int(s) catch { _ => return None }
  if v >= 0 && v <= 255 {
    Some(v)
  } else {
    None
  }
}

///|
/// True for a dotted-quad IPv4 address with octets in 0~255.
fn is_ipv4(s : String) -> Bool {
  let parts : Array[String] = s
    .split(".")
    .map(fn(x) { x.trim().to_owned() })
    .collect()
  if parts.length() != 4 {
    return false
  }
  for p in parts {
    match parse_octet(p) {
      Some(_) => ()
      None => return false
    }
  }
  true
}

///|
/// Parse a port. `*` and `any` mean every TCP port.
fn parse_port(s : String) -> Int32? {
  let t = s.trim().to_owned()
  if t == "*" || t.equal_ignore_ascii_case("any") {
    return Some(0)
  }
  let v = @string.parse_int(t) catch { _ => return None }
  if v >= 0 && v <= 65535 {
    Some(v)
  } else {
    None
  }
}

///|
/// Parse an endpoint specification:
///   `[240e:930:c300:100::98]:443`  bracketed IPv6 with a port
///   `[240e:930:c300:100::98]`      bracketed IPv6, every port
///   `192.168.1.8:443`              IPv4 with a port
///   `1.2.3.4` / `240e::98`         one host, every port
///   `*:443` / `any`                every host, one port / every port
pub fn parse_remote_endpoint(spec : String) -> Result[RemoteEndpoint, String] {
  let s = spec.trim().to_owned()
  if s == "" {
    return Err("empty endpoint")
  }
  if s.has_prefix("[") {
    let cs = s.to_array()
    let mut close = -1
    for i = 1; i < cs.length(); i = i + 1 {
      if cs[i] == ']' {
        close = i
        break
      }
    }
    guard close > 1 else { return Err("endpoint is missing ']': " + spec) }
    let addr = s[1:close]
    guard parse_ipv6(addr.to_owned()) is Some(_) else {
      return Err("invalid IPv6 address in endpoint: " + spec)
    }
    let rest = s[close + 1:].to_owned()
    let port = if rest == "" {
      0
    } else if rest.has_prefix(":") {
      match parse_port(rest[1:].to_owned()) {
        Some(p) => p
        None => return Err("invalid endpoint port: " + spec)
      }
    } else {
      return Err("expected '[ipv6]:port', got " + spec)
    }
    return Ok({ addr: canonical_ip(addr.to_owned()), port, })
  }
  let parts : Array[String] = s
    .split(":")
    .map(fn(x) { x.trim().to_owned() })
    .collect()
  if parts.length() == 2 {
    let host = parts[0]
    if host == "*" || host.equal_ignore_ascii_case("any") {
      match parse_port(parts[1]) {
        Some(p) => return Ok({ addr: "any", port: p, })
        None => return Err("invalid endpoint port: " + spec)
      }
    }
    if is_ipv4(host) {
      match parse_port(parts[1]) {
        Some(p) => return Ok({ addr: host, port: p, })
        None => return Err("invalid endpoint port: " + spec)
      }
    }
    // A bare IPv6 address with a trailing port is ambiguous; insist on the
    // bracket form so `::98:443` is never silently changed into port 443.
    return Err("use [ipv6]:port for IPv6 endpoints: " + spec)
  }
  if parts.length() > 2 {
    guard parse_ipv6(s) is Some(_) else {
      return Err("invalid endpoint: " + spec)
    }
    return Ok({ addr: canonical_ip(s), port: 0, })
  }
  let host = parts[0]
  if host == "*" || host.equal_ignore_ascii_case("any") {
    return Ok({ addr: "any", port: 0, })
  }
  if is_ipv4(host) {
    return Ok({ addr: host, port: 0, })
  }
  Err("invalid endpoint: " + spec)
}

///|
/// Deterministic, ASCII-only rule name derived from the endpoint.
pub fn rule_name(ep : RemoteEndpoint) -> String {
  let sb = StringBuilder()
  sb.write_string("ipflip-block-")
  for c in ep.addr {
    let n = c.to_int()
    if (n >= 48 && n <= 57) || (n >= 65 && n <= 90) || (n >= 97 && n <= 122) {
      sb.write_char(c)
    } else {
      sb.write_char('-')
    }
  }
  sb.write_string("-")
  sb.write_string(if ep.port == 0 { "any" } else { ep.port.to_string() })
  sb.to_string()
}

///|
/// Last path component, accepting both Windows and POSIX separators.
fn program_basename(path : String) -> String {
  let parts : Array[StringView] = path.split("\\").collect()
  let mut last = parts[0]
  for p in parts {
    let segs : Array[StringView] = p.split("/").collect()
    for s in segs {
      last = s
    }
  }
  last.to_owned()
}

///|
/// ASCII-only, stable firewall rule name for one executable path. The short
/// checksum keeps executables with the same base name distinct.
pub fn program_rule_name(path : String) -> String {
  let sb = StringBuilder()
  sb.write_string("ipflip-in-")
  for c in program_basename(path) {
    let n = c.to_int()
    if (n >= 48 && n <= 57) || (n >= 65 && n <= 90) || (n >= 97 && n <= 122) {
      sb.write_char(c)
    } else {
      sb.write_char('-')
    }
  }
  let mut h = 5381
  for c in path {
    h = (h % 30011 * 33 + c.to_int()) % 1000000007
  }
  sb.write_string("-")
  sb.write_string(h.to_string())
  sb.to_string()
}

///|
/// One inbound block target. A path produces a program rule; otherwise the
/// TCP/UDP ports the process currently listens on are blocked instead.
pub(all) struct InboundTarget {
  path : String
  tcp_ports : Array[Int32]
  udp_ports : Array[Int32]
  label : String
}

///|
/// Human-readable summary used by `--dry-run` and by the rule helpers.
pub fn InboundTarget::detail(self : InboundTarget) -> String {
  if self.path != "" {
    self.path
  } else {
    let parts : Array[String] = []
    for p in self.tcp_ports {
      parts.push("TCP " + p.to_string())
    }
    for p in self.udp_ports {
      parts.push("UDP " + p.to_string())
    }
    self.label + " [" + parts.join(",") + "]"
  }
}

///|
/// Executable path of a running PID. Empty means the process exited or the
/// path is protected, in which case a program rule cannot be built.
async fn pid_executable(pid : Int32) -> String {
  let script = "$p=Get-CimInstance Win32_Process -Filter \"ProcessId=" +
    pid.to_string() +
    "\" -ErrorAction SilentlyContinue;if($p){[string]$p.ExecutablePath}"
  ps(script)
}

///|
/// Listening ports of a PID, prefixed with `T` for TCP and `U` for UDP.
/// Used as a fallback when the executable path is unavailable -- exactly the
/// case where the monitor shows `?` instead of a process name.
async fn pid_listen_ports(pid : Int32) -> (Array[Int32], Array[Int32]) {
  let script = "$id=" +
    pid.to_string() +
    ";" +
    "$t=@(Get-NetTCPConnection -OwningProcess $id -State Listen -ErrorAction SilentlyContinue | ForEach-Object {$_.LocalPort} | Sort-Object -Unique);" +
    "$u=@(Get-NetUDPEndpoint -OwningProcess $id -ErrorAction SilentlyContinue | ForEach-Object {$_.LocalPort} | Sort-Object -Unique);" +
    "foreach($p in $t){\"T$p\"};foreach($p in $u){\"U$p\"}"
  let tcp : Array[Int32] = []
  let udp : Array[Int32] = []
  for line in split_lines(ps(script)) {
    if line.length() > 1 {
      let port = @string.parse_int(line[1:].to_owned()) catch { _ => -1 }
      if port >= 1 && port <= 65535 {
        if line.has_prefix("T") {
          tcp.push(port)
        } else if line.has_prefix("U") {
          udp.push(port)
        }
      }
    }
  }
  (tcp, udp)
}

///|
/// Distinct executable paths of running processes with a given name. The
/// comparison ignores case and the `.exe` suffix is optional.
async fn named_executables(name : String) -> Array[String] {
  let script = "$w=" +
    ps_quote(name) +
    ";$w2=$w;if($w2 -notlike '*.exe'){$w2=\"$w2.exe\"};" +
    "Get-CimInstance Win32_Process -ErrorAction SilentlyContinue |" +
    " Where-Object { $_.Name -ieq $w -or $_.Name -ieq $w2 } |" +
    " ForEach-Object { [string]$_.ExecutablePath } | Sort-Object -Unique"
  let out : Array[String] = []
  for line in split_lines(ps(script)) {
    if line != "" {
      out.push(line)
    }
  }
  out
}

///|
/// Resolve a CLI spec to inbound targets. A spec containing a separator is a
/// path verbatim; digits are a PID; anything else is a process name. When a
/// PID's executable path is unreadable, its listening ports are used instead.
async fn resolve_inbound(spec : String) -> Result[Array[InboundTarget], String] {
  let s = spec.trim().to_owned()
  if s == "" {
    return Err("empty process specification")
  }
  if s.contains("\\") || s.contains("/") {
    return Ok([{ path: s, tcp_ports: [], udp_ports: [], label: s, }])
  }
  let mut digits = s.length() > 0
  for c in s {
    let n = c.to_int()
    if n < 48 || n > 57 {
      digits = false
    }
  }
  if digits {
    let pid = @string.parse_int(s) catch {
      _ => return Err("invalid PID: " + s)
    }
    let path = pid_executable(pid)
    if path != "" {
      return Ok([{ path, tcp_ports: [], udp_ports: [], label: path, }])
    }
    let (tcp, udp) = pid_listen_ports(pid)
    if tcp.length() == 0 && udp.length() == 0 {
      return Err("PID " + s + " has exited or has no listening ports")
    }
    return Ok([
      {
        path: "",
        tcp_ports: tcp,
        udp_ports: udp,
        label: "PID " + s + " listening ports",
      },
    ])
  }
  let paths = named_executables(s)
  if paths.length() == 0 {
    return Err("no running process named " + s)
  }
  let out : Array[InboundTarget] = []
  for path in paths {
    out.push({ path, tcp_ports: [], udp_ports: [], label: path, })
  }
  Ok(out)
}

///|
/// Ask netsh whether a rule exists. Its output is localized and decoded to
/// `?` on a Chinese system, but the exit status is stable.
async fn rule_exists(name : String) -> Bool {
  let out = run_capture("netsh", [
    "advfirewall",
    "firewall",
    "show",
    "rule",
    "name=" + name,
  ])
  out.exit_code == 0
}

///|
/// Install one outbound block rule. Existing ipflip rules with the same name
/// are replaced so repeated commands are idempotent.
pub async fn add_block(ep : RemoteEndpoint) -> Result[String, String] {
  guard is_admin() else {
    return Err("blocking requires an elevated shell (Run as administrator)")
  }
  let name = rule_name(ep)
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
  let addr = if ep.addr == "any" { "any" } else { canonical_ip(ep.addr) }
  let out = run_capture("netsh", [
    "advfirewall",
    "firewall",
    "add",
    "rule",
    "name=" + name,
    "dir=out",
    "action=block",
    "protocol=TCP",
    "remoteip=" + addr,
    "remoteport=" + (if ep.port == 0 { "any" } else { ep.port.to_string() }),
    "profile=any",
    "enable=yes",
  ])
  if out.exit_code == 0 {
    Ok("blocked " + ep.text())
  } else {
    let detail = out.stderr.trim().to_owned()
    Err(
      "failed to block " +
      ep.text() +
      (if detail == "" { "" } else { ": " + detail }),
    )
  }
}

///|
/// Remove one outbound block rule.
pub async fn remove_block(ep : RemoteEndpoint) -> Result[String, String] {
  guard is_admin() else {
    return Err("unblocking requires an elevated shell (Run as administrator)")
  }
  let name = rule_name(ep)
  guard rule_exists(name) else { return Ok("not blocked: " + ep.text()) }
  let out = run_capture("netsh", [
    "advfirewall",
    "firewall",
    "delete",
    "rule",
    "name=" + name,
  ])
  if out.exit_code == 0 {
    Ok("unblocked " + ep.text())
  } else {
    Err("failed to unblock " + ep.text())
  }
}

///|
/// Install an inbound block rule for one executable. The rule is keyed to the
/// program path, not the current PID, so it survives process restarts.
pub async fn add_inbound_block(path : String) -> Result[String, String] {
  guard is_admin() else {
    return Err("blocking requires an elevated shell (Run as administrator)")
  }
  let name = program_rule_name(path)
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
  let out = run_capture("netsh", [
    "advfirewall",
    "firewall",
    "add",
    "rule",
    "name=" + name,
    "dir=in",
    "action=block",
    "program=" + path,
    "profile=any",
    "enable=yes",
  ])
  if out.exit_code == 0 {
    Ok("inbound blocked: " + path)
  } else {
    let detail = out.stderr.trim().to_owned()
    Err(
      "failed to block inbound for " +
      path +
      (if detail == "" { "" } else { ": " + detail }),
    )
  }
}

///|
/// Remove the inbound block rule for one executable.
pub async fn remove_inbound_block(path : String) -> Result[String, String] {
  guard is_admin() else {
    return Err("unblocking requires an elevated shell (Run as administrator)")
  }
  let name = program_rule_name(path)
  guard rule_exists(name) else { return Ok("inbound not blocked: " + path) }
  let out = run_capture("netsh", [
    "advfirewall",
    "firewall",
    "delete",
    "rule",
    "name=" + name,
  ])
  if out.exit_code == 0 {
    Ok("inbound unblocked: " + path)
  } else {
    Err("failed to unblock inbound for " + path)
  }
}

///|
/// Rule name for one local port, with the protocol encoded in the prefix.
fn port_rule_name(proto : String, port : Int32) -> String {
  "ipflip-in-" + proto + port.to_string()
}

///|
/// Install or replace one inbound port rule.
async fn set_port_rule(proto : String, port : Int32) -> Result[String, String] {
  let name = port_rule_name(proto, port)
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
  let out = run_capture("netsh", [
    "advfirewall",
    "firewall",
    "add",
    "rule",
    "name=" + name,
    "dir=in",
    "action=block",
    "protocol=" + (if proto == "t" { "TCP" } else { "UDP" }),
    "localport=" + port.to_string(),
    "profile=any",
    "enable=yes",
  ])
  if out.exit_code == 0 {
    Ok(name)
  } else {
    Err("failed to add " + name)
  }
}

///|
/// Remove one inbound port rule, if present.
async fn clear_port_rule(
  proto : String,
  port : Int32,
) -> Result[String, String] {
  let name = port_rule_name(proto, port)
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
    Err("failed to remove " + name)
  }
}

///|
/// Apply an inbound target: a program rule when the executable is known,
/// otherwise rules for the ports the process listens on.
pub async fn add_inbound_target(t : InboundTarget) -> Result[String, String] {
  if t.path != "" {
    return add_inbound_block(t.path)
  }
  guard is_admin() else {
    return Err("blocking requires an elevated shell (Run as administrator)")
  }
  let added : Array[String] = []
  for p in t.tcp_ports {
    match set_port_rule("t", p) {
      Ok(n) => added.push(n)
      Err(m) => return Err(m)
    }
  }
  for p in t.udp_ports {
    match set_port_rule("u", p) {
      Ok(n) => added.push(n)
      Err(m) => return Err(m)
    }
  }
  Ok("inbound blocked: " + t.label + " (" + added.join(",") + ")")
}

///|
/// Remove an inbound target's rules.
pub async fn remove_inbound_target(t : InboundTarget) -> Result[String, String] {
  if t.path != "" {
    return remove_inbound_block(t.path)
  }
  guard is_admin() else {
    return Err("unblocking requires an elevated shell (Run as administrator)")
  }
  let removed : Array[String] = []
  for p in t.tcp_ports {
    match clear_port_rule("t", p) {
      Ok(n) => if n != "" { removed.push(n) }
      Err(m) => return Err(m)
    }
  }
  for p in t.udp_ports {
    match clear_port_rule("u", p) {
      Ok(n) => if n != "" { removed.push(n) }
      Err(m) => return Err(m)
    }
  }
  Ok("inbound unblocked: " + t.label + " (" + removed.join(",") + ")")
}

///|
/// List ipflip firewall rules currently installed.
pub async fn list_blocks() -> Array[String] {
  let out = run_capture("netsh", [
    "advfirewall", "firewall", "show", "rule", "name=all",
  ])
  let seen : Array[String] = []
  for line in split_lines(out.stdout) {
    let t = line.trim().to_owned()
    let ipflip_rule = t.contains("ipflip-block-") ||
      t.contains("ipflip-in-") ||
      t.contains("ipflip-stealth-")
    if ipflip_rule && !seen.contains(t) {
      seen.push(t)
    }
  }
  seen
}

///|
/// Apply all firewall actions requested on the command line.
///
/// Unblocks run first, then blocks, then an optional rule listing. With
/// `--dry-run` nothing is changed: the intended endpoints are printed instead.
pub async fn apply_blocks(cfg : Config) -> Unit {
  for ep in cfg.unblock_endpoints {
    if cfg.dry_run {
      println("dry-run: would unblock " + ep.text())
    } else {
      match remove_block(ep) {
        Ok(msg) => println(msg)
        Err(msg) => println("error: " + msg)
      }
    }
  }
  for spec in cfg.unblock_inbound {
    match resolve_inbound(spec) {
      Ok(targets) =>
        for t in targets {
          if cfg.dry_run {
            println("dry-run: would unblock inbound for " + t.detail())
          } else {
            match remove_inbound_target(t) {
              Ok(msg) => println(msg)
              Err(msg) => println("error: " + msg)
            }
          }
        }
      Err(msg) => println("error: " + msg)
    }
  }
  if cfg.lan_stealth_off {
    if cfg.dry_run {
      println(
        "dry-run: would disable LAN stealth (remove ipflip-stealth-* rules; restore services and NetBIOS)",
      )
    } else {
      match disable_lan_stealth() {
        Ok(msg) => println(msg)
        Err(msg) => println("error: " + msg)
      }
    }
  }
  if cfg.lan_stealth {
    if cfg.dry_run {
      println(
        "dry-run: would enable LAN stealth (LocalSubnet inbound block rules; disable discovery services and NetBIOS over TCP/IP)",
      )
    } else {
      match enable_lan_stealth() {
        Ok(msg) => println(msg)
        Err(msg) => println("error: " + msg)
      }
    }
  }
  for ep in cfg.blocked_endpoints {
    if cfg.dry_run {
      println("dry-run: would block " + ep.text())
    } else {
      match add_block(ep) {
        Ok(msg) => {
          println(msg)
          if !cfg.block_keep_existing {
            let endpoints : Array[RemoteEndpoint] = [ep]
            for line in kill_matching(endpoints) {
              println("  " + line)
            }
          }
        }
        Err(msg) => println("error: " + msg)
      }
    }
  }
  for spec in cfg.block_inbound {
    match resolve_inbound(spec) {
      Ok(targets) =>
        for t in targets {
          if cfg.dry_run {
            println("dry-run: would block inbound for " + t.detail())
          } else {
            match add_inbound_target(t) {
              Ok(msg) => println(msg)
              Err(msg) => println("error: " + msg)
            }
          }
        }
      Err(msg) => println("error: " + msg)
    }
  }
  if cfg.list_blocks {
    let rules = list_blocks()
    if rules.length() == 0 {
      println("no ipflip firewall rules")
    } else {
      println("ipflip firewall rules:")
      for rule in rules {
        println("  " + rule)
      }
    }
  }
}

///|
/// Kill the processes that currently own a connection to any of `endpoints`.
/// A firewall rule only stops new packets; this makes the block immediate.
pub async fn kill_matching(endpoints : Array[RemoteEndpoint]) -> Array[String] {
  let killed : Array[String] = []
  let pids : Array[Int32] = []
  for c in collect_conns(false) {
    let mut hit = false
    for ep in endpoints {
      if endpoint_matches(ep, c.remote_addr, c.remote_port) {
        hit = true
      }
    }
    if hit && c.pid > 4 && !pids.contains(c.pid) {
      pids.push(c.pid)
    }
  }
  for pid in pids {
    let out = run_capture("taskkill", ["/PID", pid.to_string(), "/F"])
    if out.exit_code == 0 {
      killed.push("killed PID " + pid.to_string())
    } else {
      killed.push("kill failed for PID " + pid.to_string())
    }
  }
  killed
}
