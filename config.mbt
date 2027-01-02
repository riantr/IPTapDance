///|
/// Runtime configuration for the IP rotator.
///
/// Every field is resolved once at startup so that the periodic loop never has
/// to re-parse the command line or re-detect the adapter.

///|
/// Inclusive millisecond range used by the random blocker.
pub(all) struct DurationRange {
  min_ms : Int32
  max_ms : Int32
}

///|
/// An optional, explicit target range inside one /24 subnet.
pub(all) struct IpRange {
  /// Lowest usable host octet (inclusive).
  start_host : Int32
  /// Highest usable host octet (inclusive).
  end_host : Int32
}

///|
pub(all) struct Config {
  /// Interface name as understood by `netsh`, e.g. `以太网`.
  mut iface : String
  /// First three octets of the subnet, e.g. `192.168.1`.
  mut prefix : String
  /// Explicit target range. `None` means the whole subnet (1~254).
  mut target_range : IpRange?
  /// Subnet mask to apply together with the new address.
  mut mask : String
  /// Default gateway to re-apply together with the new address.
  mut gateway : String
  /// Statically configured DNS servers. Empty means "leave DNS untouched".
  mut dns : Array[String]
  /// Explicit refresh interval. `None` means the default 1 minute.
  mut interval_ms : Int32?
  /// Random pause length. `None` disables blocking. Default is fixed 50 ms.
  mut block_duration : DurationRange?
  /// Delay between blocks. `None` disables blocking. Default is fixed 1 minute.
  mut block_interval : DurationRange?
  /// Per-host ICMP timeout of the pre-change subnet sweep, in milliseconds.
  mut sweep_timeout_ms : Int32
  /// Random probes to try before handing over to the full scan.
  mut max_probes : Int32
  /// Number of address changes to perform; `0` means run forever.
  mut max_changes : Int32
  /// Probe every change without touching the adapter.
  mut dry_run : Bool
  /// Classify the whole subnet before picking, instead of drawing at random.
  mut full_scan : Bool
  /// Rotate a second, static IPv6 address in parallel with IPv4 (default on).
  mut v6_enabled : Bool
  /// The /64 network prefix used for IPv6, e.g. `240e:331:2463:f700`.
  mut v6_prefix : String
  /// Inclusive interface-identifier pool inside that /64 (`::100` ~ `::244`).
  mut v6_start_iid : Int32
  mut v6_end_iid : Int32
  /// IPv6 gateway, excluded from the pool even when it falls inside it.
  mut v6_gateway : String
  /// Optional IPv6 DNS servers; empty leaves IPv6 DNS untouched.
  mut v6_dns : Array[String]
  /// Refresh interval of the outbound connection monitor, in milliseconds.
  mut monitor_refresh_ms : Int32
  /// Show only non-LAN destinations in the monitor; `false` shows every TCP peer.
  mut monitor_external_only : Bool
  /// Run the normal rotation loop in parallel with the interactive monitor.
  mut monitor_with_rotate : Bool
  /// Highlight processes that read the clipboard while holding outbound links.
  mut monitor_clip_alert : Bool
  /// Lookback window for clipboard-read events, in milliseconds.
  mut monitor_clip_window_ms : Int32
  /// TX rate in bytes/s above which the global TX figure is shown in red.
  /// `0` disables the highlight. Default 1 MB/s (screen-recording uploads).
  mut monitor_tx_alert_bps : Int64
  /// Remote TCP endpoints blocked through Windows Firewall.
  mut blocked_endpoints : Array[RemoteEndpoint]
  /// Endpoints whose firewall block should be removed at startup.
  mut unblock_endpoints : Array[RemoteEndpoint]
  /// Processes whose inbound traffic should be blocked. Each entry is a PID,
  /// an executable name, or a full executable path.
  mut block_inbound : Array[String]
  /// Inbound program blocks to remove. A name is resolved from running
  /// processes; a path is used verbatim.
  mut unblock_inbound : Array[String]
  /// Keep existing connections alive when installing a block.
  mut block_keep_existing : Bool
  /// Print the installed ipflip firewall rules and exit.
  mut list_blocks : Bool
  /// Enable system-level LAN stealth (firewall rules, discovery services,
  /// NetBIOS over TCP/IP).
  mut lan_stealth : Bool
  /// Remove LAN stealth firewall rules and restore saved service/NetBIOS state.
  mut lan_stealth_off : Bool
  /// Plain-text echo URL used to read the public egress IP, e.g.
  /// `https://api.ipify.org`. Empty disables egress verification.
  mut egress_url : String
  /// Command run once per egress rotation cycle to switch the public
  /// egress (proxy switch, dial-up redial, ...). Empty means verify only.
  mut rotate_cmd : String
}

///|
/// Default refresh interval: 1 minute, used when no interval is supplied.
pub let default_interval_ms : Int32 = 60_000

///|
/// Default: no explicit range, so any free address in the subnet can be used.
/// Pass `--range`, `--start` or `--end` to narrow it down.
pub fn Config::default() -> Config {
  {
    iface: "以太网",
    prefix: "192.168.1",
    target_range: None,
    mask: "255.255.255.0",
    gateway: "192.168.1.1",
    // DNS is deliberately left alone: `netsh interface ip set address` does not
    // modify the resolver list, and overwriting a working configuration would
    // be an unrequested change. Pass `--dns` to force static servers.
    dns: [],
    interval_ms: None,
    block_duration: Some({ min_ms: 50, max_ms: 50, }),
    block_interval: Some({ min_ms: 60_000, max_ms: 60_000, }),
    // The whole /24 is swept with asynchronous pings, so the timeout is paid
    // once rather than per address. 200 ms is plenty on a wired LAN and keeps
    // a full sweep under a second.
    sweep_timeout_ms: 200,
    max_probes: 10,
    max_changes: 0,
    dry_run: false,
    // Random pick is the default: it probes only the candidates it draws, so a
    // cycle costs a few hundred milliseconds. `--full-scan` opts back into the
    // slower whole-subnet classification.
    full_scan: false,
    v6_enabled: true,
    v6_prefix: "auto",
    v6_start_iid: 0x100,
    v6_end_iid: 0x244,
    v6_gateway: "",
    v6_dns: [],
    monitor_refresh_ms: 1000,
    monitor_external_only: true,
    monitor_with_rotate: false,
    monitor_clip_alert: true,
    monitor_clip_window_ms: 15_000,
    monitor_tx_alert_bps: 1_048_576L,
    blocked_endpoints: [],
    unblock_endpoints: [],
    block_inbound: [],
    unblock_inbound: [],
    block_keep_existing: false,
    list_blocks: false,
    lan_stealth: false,
    lan_stealth_off: false,
    egress_url: "",
    rotate_cmd: "",
  }
}

///|
/// Effective target range: explicit when supplied, otherwise the whole subnet.
pub fn Config::range(self : Config) -> IpRange {
  match self.target_range {
    Some(r) => r
    None => { start_host: 1, end_host: 254, }
  }
}

///|
/// Every host octet in the effective target range, in ascending order.
pub fn Config::hosts(self : Config) -> Array[Int32] {
  let r = self.range()
  let out : Array[Int32] = []
  for h = r.start_host; h <= r.end_host; h = h + 1 {
    out.push(h)
  }
  out
}

///|
/// True when `host` is inside the effective target range.
pub fn Config::in_range(self : Config, host : Int32) -> Bool {
  let r = self.range()
  host >= r.start_host && host <= r.end_host
}

///|
/// Human-readable range, marking the implicit whole-subnet default.
pub fn Config::range_text(self : Config) -> String {
  let r = self.range()
  let suffix = if self.target_range is None { " (whole subnet)" } else { "" }
  self.prefix +
  "." +
  r.start_host.to_string() +
  " ~ " +
  self.prefix +
  "." +
  r.end_host.to_string() +
  suffix
}

///|
/// Replace the explicit range, or clear it with `None`.
pub fn Config::set_range(self : Config, range : IpRange?) -> Unit {
  self.target_range = range
}

///|
/// Set only the lower bound, keeping the current upper bound.
pub fn Config::set_start(self : Config, host : Int32) -> Unit {
  let r = self.range()
  self.target_range = Some({ start_host: host, end_host: r.end_host, })
}

///|
/// Set only the upper bound, keeping the current lower bound.
pub fn Config::set_end(self : Config, host : Int32) -> Unit {
  let r = self.range()
  self.target_range = Some({ start_host: r.start_host, end_host: host, })
}

///|
/// Effective refresh interval in milliseconds. Falls back to 1 minute when
/// the user did not supply `--interval`.
pub fn Config::interval(self : Config) -> Int32 {
  match self.interval_ms {
    Some(ms) => ms
    None => default_interval_ms
  }
}

///|
/// Random blocking is active only when both the duration and the interval are
/// set. Clearing either one with `--no-block` turns the feature off.
pub fn Config::blocking_enabled(self : Config) -> Bool {
  self.block_duration is Some(_) && self.block_interval is Some(_)
}

///|
/// Build a full IPv4 address string from a host octet.
pub fn Config::addr(self : Config, host : Int32) -> String {
  self.prefix + "." + host.to_string()
}

///|
/// Extract the host octet of `ip` when it belongs to this pool, else `None`.
pub fn Config::host_of(self : Config, ip : String) -> Int32? {
  let parts = ip.split(".").collect()
  guard parts.length() == 4 else { return None }
  let head = [parts[0], parts[1], parts[2]]
    .map(fn(p) { p.to_owned() })
    .join(".")
  guard head == self.prefix else { return None }
  let v = @string.parse_int(parts[3]) catch { _ => return None }
  if v >= 0 && v <= 255 {
    Some(v)
  } else {
    None
  }
}

///|
/// One hexadecimal digit, or `-1` for anything else.
fn hex_digit(c : Char) -> Int32 {
  let v = c.to_int()
  if v >= 48 && v <= 57 {
    v - 48
  } else if v >= 97 && v <= 102 {
    v - 97 + 10
  } else if v >= 65 && v <= 70 {
    v - 65 + 10
  } else {
    -1
  }
}

///|
/// Parse a decimal or `0x`-free hexadecimal 32-bit IID value.
pub fn parse_hex32(s : String) -> Int32? {
  if s == "" {
    return None
  }
  let mut value : Int32 = 0
  for c in s {
    let d = hex_digit(c)
    guard d >= 0 else { return None }
    value = value * 16 + d
    guard value <= 0x7FFFFFFF else { return None }
  }
  Some(value)
}

///|
/// Parse one hextet, returning `None` for invalid hex or more than 16 bits.
fn parse_hextet(s : String) -> Int32? {
  if s == "" {
    return None
  }
  let mut value : Int32 = 0
  for c in s {
    let d = hex_digit(c)
    guard d >= 0 else { return None }
    value = value * 16 + d
    guard value <= 0xFFFF else { return None }
  }
  Some(value)
}

///|
/// Parse a colon-separated list of hextets (one side of a `::` compression).
fn parse_hextet_list(s : String) -> Array[Int32]? {
  if s == "" {
    return Some([])
  }
  let out : Array[Int32] = []
  for part in s.split(":") {
    let p = part.to_owned()
    guard p != "" else { return None }
    match parse_hextet(p) {
      Some(v) => out.push(v)
      None => return None
    }
  }
  Some(out)
}

///|
/// Parse an IPv6 text address into eight 16-bit hextets.
///
/// Zone indexes (`%16`) and CIDR suffixes (`/64`) are ignored, and the `::`
/// compression is expanded with zero hextets. Only textual parsing is needed:
/// every address is produced or consumed by Windows tooling afterwards.
pub fn parse_ipv6(addr : String) -> Array[Int32]? {
  let mut s = addr.trim().to_owned()
  let zoned : Array[StringView] = s.split("%").collect()
  s = zoned[0].to_owned()
  let cidr : Array[StringView] = s.split("/").collect()
  s = cidr[0].to_owned()
  let halves : Array[String] = s
    .split("::")
    .map(fn(x) { x.trim().to_owned() })
    .collect()
  if halves.length() == 2 {
    match parse_hextet_list(halves[0]) {
      Some(left) =>
        match parse_hextet_list(halves[1]) {
          Some(right) => {
            guard left.length() + right.length() <= 8 else { return None }
            let out : Array[Int32] = []
            for v in left {
              out.push(v)
            }
            let mut zeros = 8 - left.length() - right.length()
            while zeros > 0 {
              out.push(0)
              zeros = zeros - 1
            }
            for v in right {
              out.push(v)
            }
            Some(out)
          }
          None => None
        }
      None => None
    }
  } else if halves.length() == 1 {
    match parse_hextet_list(halves[0]) {
      Some(v) if v.length() == 8 => Some(v)
      _ => None
    }
  } else {
    None
  }
}

///|
/// Render one hextet in lower-case hex without leading zeroes.
fn hex_char(n : Int32) -> Char {
  if n < 10 {
    (48 + n).unsafe_to_char()
  } else {
    (87 + n).unsafe_to_char()
  }
}

///|
pub fn hex4(v : Int32) -> String {
  let digits : Array[Char] = []
  let mut n = v
  while n >= 16 {
    digits.push(hex_char(n % 16))
    n = n / 16
  }
  digits.push(hex_char(n))
  let out = StringBuilder()
  for i = digits.length() - 1; i >= 0; i = i - 1 {
    out.write_char(digits[i])
  }
  out.to_string()
}

///|
/// Parse a /64 prefix written as four hextets (`240e:331:2463:f700`) or as a
/// full address. Short forms are padded with zero hextets.
pub fn parse_v6_prefix(s : String) -> Array[Int32]? {
  match parse_ipv6(s) {
    Some(h) => Some(h)
    None => {
      let parts : Array[String] = s
        .trim()
        .to_owned()
        .split(":")
        .map(fn(x) { x.trim().to_owned() })
        .collect()
      guard parts.length() >= 1 && parts.length() <= 8 else { return None }
      let out : Array[Int32] = []
      for p in parts {
        match parse_hextet(p) {
          Some(v) => out.push(v)
          None => return None
        }
      }
      while out.length() < 8 {
        out.push(0)
      }
      Some(out)
    }
  }
}

///|
/// Derive the /64 prefix of a global IPv6 address, for `--v6-prefix auto`.
pub fn v6_prefix_of(addr : String) -> String? {
  match parse_ipv6(addr) {
    Some(h) =>
      Some(hex4(h[0]) + ":" + hex4(h[1]) + ":" + hex4(h[2]) + ":" + hex4(h[3]))
    None => None
  }
}

///|
/// Every IID in the configured IPv6 pool, in ascending order.
pub fn Config::v6_hosts(self : Config) -> Array[Int32] {
  let out : Array[Int32] = []
  for i = self.v6_start_iid; i <= self.v6_end_iid; i = i + 1 {
    out.push(i)
  }
  out
}

///|
/// Replace both ends of the IPv6 IID pool.
pub fn Config::set_v6_range(self : Config, start : Int32, end : Int32) -> Unit {
  self.v6_start_iid = start
  self.v6_end_iid = end
}

///|
/// True when `iid` belongs to the configured IPv6 pool.
pub fn Config::v6_in_range(self : Config, iid : Int32) -> Bool {
  iid >= self.v6_start_iid && iid <= self.v6_end_iid
}

///|
/// Human-readable IPv6 pool, e.g. `240e:...::100 ~ ::244`.
pub fn Config::v6_range_text(self : Config) -> String {
  self.v6_prefix +
  "::" +
  hex4(self.v6_start_iid) +
  " ~ ::" +
  hex4(self.v6_end_iid)
}

///|
/// Render eight hextets in RFC 5952 form: longest zero run compressed to `::`.
/// Windows cmdlets such as `Get-NetIPAddress -IPAddress` match the textual
/// address exactly, so a fully expanded address would never be found even
/// though it is bound to the adapter.
pub fn ipv6_text(h : Array[Int32]) -> String {
  if h.length() != 8 {
    return ""
  }
  let mut best_start = -1
  let mut best_len = 0
  let mut i = 0
  while i < 8 {
    if h[i] == 0 {
      let mut j = i
      while j < 8 && h[j] == 0 {
        j = j + 1
      }
      if j - i > best_len {
        best_start = i
        best_len = j - i
      }
      i = j
    } else {
      i = i + 1
    }
  }
  if best_len < 2 {
    let parts : Array[String] = []
    for k = 0; k < 8; k = k + 1 {
      parts.push(hex4(h[k]))
    }
    return parts.join(":")
  }
  let parts : Array[String] = []
  i = 0
  while i < 8 {
    if i == best_start {
      parts.push("")
      i = i + best_len
    } else {
      parts.push(hex4(h[i]))
      i = i + 1
    }
  }
  if parts.length() == 1 {
    "::"
  } else {
    parts.join(":")
  }
}

///|
/// Canonical textual form of any IPv6 address the tool handles.
pub fn canonical_ipv6(addr : String) -> String {
  match parse_ipv6(addr) {
    Some(h) => ipv6_text(h)
    None => addr.trim().to_owned()
  }
}

///|
/// Build a full /64 address from an IID. The upper 32 IID bits stay zero,
/// which is exactly the small-pool model this tool uses. The result is in
/// canonical form so Windows PowerShell cmdlets can look it up later.
pub fn Config::v6_addr(self : Config, iid : Int32) -> String {
  match parse_v6_prefix(self.v6_prefix) {
    Some(h) =>
      ipv6_text([h[0], h[1], h[2], h[3], 0, 0, iid / 0x10000, iid % 0x10000])
    None => ""
  }
}

///|
/// Extract the pool IID of `ip` when it lives under the configured prefix.
pub fn Config::v6_iid_of(self : Config, ip : String) -> Int32? {
  match parse_ipv6(ip) {
    Some(h) => {
      let p = parse_v6_prefix(self.v6_prefix)
      match p {
        Some(q) => {
          guard h[0] == q[0] && h[1] == q[1] && h[2] == q[2] && h[3] == q[3] else {
            return None
          }
          guard h[4] == 0 && h[5] == 0 else { return None }
          guard h[6] <= 0x7FFF else { return None }
          Some(h[6] * 0x10000 + h[7])
        }
        None => None
      }
    }
    None => None
  }
}
