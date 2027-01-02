///|
/// Command line front end.

///|
fn usage() -> String {
  let lines : Array[String] = [
    "ipflip - rotate local IPv4/IPv6 addresses and pause periodically", "", "Usage: ipflip [options]",
    "", "Options:", "  --iface <name>     adapter name passed to netsh        (default 以太网)",
    "  --prefix <a.b.c>   first three octets of the pool      (default 192.168.1)",
    "  --range <spec>     optional target range, e.g. 100-244 or all", "                     (default: whole subnet 1-254)",
    "  --start <n>        lowest host octet (implies an explicit range)", "  --end <n>          highest host octet (implies an explicit range)",
    "  --mask <m>         subnet mask                         (default 255.255.255.0)",
    "  --gateway <ip>     default gateway                     (default 192.168.1.1)",
    "  --dns <a,b>        force static DNS servers (default: leave DNS untouched)",
    "  --interval <min>   minutes between changes             (default 1)", "  --sweep-timeout <ms> per-host ICMP timeout of the sweep (default 200)",
    "  --max-probes <n>   random probes before full-scan fallback (default 10)",
    "  --block-duration <t|t-t>  pause length, ms/s suffix (default 50ms, 0 = off)",
    "  --block-interval <m|m-m>  minutes between pauses (default 1)", "  --no-block         disable random blocking",
    "  --v6               rotate IPv6 in parallel with IPv4 (default: on)", "  --v6-prefix <p|auto> /64 prefix; auto detects the current global prefix",
    "  --v6-range <a-b>   IID pool, decimal or 0x/:: (default 100-244)", "  --v6-gateway <ip>  IPv6 gateway excluded from the pool",
    "  --v6-dns <a,b>     static IPv6 DNS servers", "  --monitor          htop-style outbound TCP monitor (arrows select, k/F9 kill)",
    "  --monitor-once     print one outbound snapshot and exit", "  --monitor-refresh <ms|s>  monitor refresh interval          (default 1s)",
    "  --monitor-scope <external|all>  peer filter                 (default external)",
    "  --with-rotate      rotate IPs while monitoring (implies --v6 dual-stack)",
    "  --no-v6            disable IPv6 rotation", "  --no-clip-alert    disable clipboard-read + outbound detection",
    "  --clip-window <ms|s> clipboard-read lookback window          (default 15s)",
    "  --tx-alert <kb|mb|bps> red TX threshold; 0 disables          (default 1mb)",
    "  --block-remote <ep> block outbound TCP to a peer, e.g. [240e:930:c300:100::98]:443",
    "  --unblock-remote <ep>  remove a previous block; --list-blocks shows all rules",
    "  --block-inbound <pid|name|path>  block inbound for one process or program",
    "  --unblock-inbound <name|path>   remove an inbound program block", "  --block-keep       keep existing connections when installing a block",
    "  --lan-stealth      LAN stealth: block LAN probes, disable discovery services and NetBIOS",
    "  --lan-stealth-off  remove stealth rules and restore saved service/NetBIOS state",
    "  --egress-url <url> plain-text echo URL to read the public egress IP (starts egress loop)",
    "  --rotate-cmd <cmd> PowerShell command run each egress cycle to switch the public IP",
    "  --times <n>        number of changes, 0 = forever      (default 0)", "  --once             perform exactly one change",
    "  --dry-run          scan and report, never touch the adapter", "  --full-scan        classify the whole subnet before picking (slower)",
    "  --scan             draw random addresses until one is free, print it and exit",
    "  --scan-all         list the full pool occupancy and exit", "  -h, --help         show this help",
    "", "Equivalent spellings:", "  --option=value     any valued option may use `=` instead of a space",
    "  --range 100..244   separators - .. ~ : are all accepted; one host is fine too",
    "  --range all        also any / * / /24 / an open end such as 100-", "  --block-duration 3s-8s, --block-interval 8m-12m, --interval 2m / 120s",
    "  --start/--end also accept full IPv4 addresses in the configured prefix", "",
    "  --block-remote repeats or takes a comma-separated list; IPv6 peers need []:port",
    "  block example: --block-remote \"[240e:930:c300:100::98]:443\"", "  --block-inbound accepts a PID, a process name, or an executable path; '?' in",
    "  the monitor is a placeholder for an unresolved PID, not a real process name.",
    "  a PID without a readable path falls back to its current listening ports;",
    "  port rules are shared by every process using that port.", "", "Must run from an elevated shell (Run as administrator) to change the address",
    "or to install/remove firewall blocks.", "", "Defaults: IPv4 + IPv6 rotation every 1 minute, 50 ms pause every 1 minute.",
  ]
  lines.join("\n")
}

///|
/// Parse an integer argument, returning `None` when it is not numeric.
fn to_int(s : String) -> Int32? {
  let v = @string.parse_int(s) catch { _ => return None }
  Some(v)
}

///|
/// Parse an IPv6 interface identifier: decimal, `0x100`, or `::100`.
fn parse_iid(s : String) -> Int32? {
  let t = s.trim().to_owned()
  if t.has_prefix("0x") || t.has_prefix("::") {
    parse_hex32(t[2:].to_owned())
  } else {
    to_int(t)
  }
}

///|
/// Split an IPv6 IID range on `-`, `..`, or `~`.
fn split_iid_range(s : String) -> Array[String] {
  for sep in ["..", "~", "-"] {
    if s.contains(sep) {
      return s.split(sep).map(fn(x) { x.trim().to_owned() }).collect()
    }
  }
  [s.trim().to_owned()]
}

///|
/// Parse a number with an optional unit suffix. Units are `ms`, `s`/`sec`,
/// and `m`/`min` (plus long forms). With no suffix `default_scale` is used,
/// so the same helper serves seconds-based, minutes-based, and ms-based flags.
fn parse_scaled(s : String, default_scale : Int32) -> Int32? {
  let t = s.trim().to_owned()
  let pairs : Array[(String, Int32)] = [
    ("milliseconds", 1),
    ("millisecond", 1),
    ("ms", 1),
    ("seconds", 1000),
    ("second", 1000),
    ("secs", 1000),
    ("sec", 1000),
    ("s", 1000),
    ("minutes", 60_000),
    ("minute", 60_000),
    ("mins", 60_000),
    ("min", 60_000),
    ("hours", 3_600_000),
    ("hour", 3_600_000),
    ("hrs", 3_600_000),
    ("hr", 3_600_000),
    ("h", 3_600_000),
    ("m", 60_000),
  ]
  for (suffix, scale) in pairs {
    if t.has_suffix(suffix) {
      let head = t[:t.length() - suffix.length()].trim().to_owned()
      match to_int(head) {
        Some(n) => return Some(n * scale)
        None => return None
      }
    }
  }
  match to_int(t) {
    Some(n) => Some(n * default_scale)
    None => None
  }
}

///|
/// Split an inclusive range on any of `-`, `..`, `~`, or `:`.
fn split_range(v : String) -> Array[String] {
  let seps : Array[String] = ["..", "~", ":", "-"]
  for sep in seps {
    if v.contains(sep) {
      return v.split(sep).map(fn(x) { x.trim().to_owned() }).collect()
    }
  }
  [v.trim().to_owned()]
}

///|
/// Parse a numeric inclusive range like `5`, `3-8`, `3s-8s`, or `8m..12m`.
fn parse_num_range(v : String, scale : Int32) -> (Int32, Int32)? {
  let parts = split_range(v)
  if parts.length() == 1 {
    match parse_scaled(parts[0], scale) {
      Some(n) => Some((n, n))
      None => None
    }
  } else if parts.length() == 2 {
    match parse_scaled(parts[0], scale) {
      Some(a) =>
        match parse_scaled(parts[1], scale) {
          Some(b) => Some((a, b))
          None => None
        }
      None => None
    }
  } else {
    None
  }
}

///|
/// Split `--key=value` into its two halves. Values containing `=` are kept
/// intact. Options without `=` return `None` as the inline value.
fn split_option(raw : String) -> (String, String?) {
  if raw.has_prefix("--") && raw.contains("=") {
    let kv : Array[StringView] = raw.split("=").collect()
    let tail : Array[String] = []
    for j = 1; j < kv.length(); j = j + 1 {
      tail.push(kv[j].to_owned())
    }
    (kv[0].to_owned(), Some(tail.join("=")))
  } else {
    (raw, None)
  }
}

///|
/// Parse a byte-rate threshold like `1mb`, `500kb`, `1048576` or `0`.
/// Plain numbers are bytes per second.
fn parse_rate(s : String) -> Int64? {
  let t = s.trim().to_owned()
  let pairs : Array[(String, Int64)] = [
    ("KB", 1024L),
    ("Kb", 1024L),
    ("kb", 1024L),
    ("K", 1024L),
    ("k", 1024L),
    ("MB", 1_048_576L),
    ("Mb", 1_048_576L),
    ("mb", 1_048_576L),
    ("M", 1_048_576L),
    ("m", 1_048_576L),
    ("GB", 1_073_741_824L),
    ("Gb", 1_073_741_824L),
    ("gb", 1_073_741_824L),
    ("G", 1_073_741_824L),
    ("g", 1_073_741_824L),
  ]
  for (suffix, scale) in pairs {
    if t.has_suffix(suffix) {
      let head = t[:t.length() - suffix.length()].trim().to_owned()
      let n = @string.parse_int64(head) catch { _ => return None }
      if n < 0L {
        return None
      }
      return Some(n * scale)
    }
  }
  let n = @string.parse_int64(t) catch { _ => return None }
  if n < 0L {
    None
  } else {
    Some(n)
  }
}

///|
/// Parse one endpoint of `--range`: either a host octet or a full IPv4 address.
fn parse_endpoint(cfg : Config, s : String) -> Int32? {
  if s.contains(".") {
    cfg.host_of(s)
  } else {
    to_int(s)
  }
}

///|
/// Apply an optional `--range` value. `all` clears the range back to the whole
/// subnet; otherwise the spec is `<start>-<end>` with host numbers or full IPs.
fn apply_range(cfg : Config, v : String) -> Result[Unit, String] {
  let spec = v.trim().to_owned()
  if spec.equal_ignore_ascii_case("all") ||
    spec.equal_ignore_ascii_case("any") ||
    spec.equal_ignore_ascii_case("full") ||
    spec.equal_ignore_ascii_case("whole") ||
    spec == "*" ||
    spec.has_suffix("/24") {
    cfg.set_range(None)
    return Ok(())
  }
  let parts = split_range(v)
  if parts.length() == 1 {
    match parse_endpoint(cfg, parts[0]) {
      Some(host) => {
        cfg.set_range(Some({ start_host: host, end_host: host, }))
        Ok(())
      }
      None => Err("--range endpoint is not a valid address: " + v)
    }
  } else if parts.length() != 2 {
    Err("--range expects <start>-<end> or all, got " + v)
  } else {
    // Open-ended forms: `100-` means 100..254, `-244` means 1..244.
    let a = if parts[0] == "" { Some(1) } else { parse_endpoint(cfg, parts[0]) }
    let b = if parts[1] == "" {
      Some(254)
    } else {
      parse_endpoint(cfg, parts[1])
    }
    match a {
      Some(start) =>
        match b {
          Some(end) => {
            cfg.set_range(Some({ start_host: start, end_host: end, }))
            Ok(())
          }
          None => Err("--range endpoint is not a valid address: " + v)
        }
      None => Err("--range endpoint is not a valid address: " + v)
    }
  }
}

///|
/// Build a `Config` from the process arguments.
///
/// The second element of the result is the mode: `0` rotation loop, `1` a
/// single random pick, `2` a full occupancy dump, `3` interactive monitor,
/// `4` one-shot monitor snapshot, `5` firewall actions only.
fn parse_args(args : Array[String]) -> Result[(Config, Int32), String] {
  let cfg = Config::default()
  let mut i = 0
  let mut mode = 0
  // Deferred until parsing finishes so full-IP endpoints see the final prefix.
  let mut range_spec : String? = None
  // `--with-rotate` implies IPv6 unless `--no-v6` appears anywhere.
  let mut v6_off = false
  // Any firewall-only action runs its own mode unless a monitor/scan mode was
  // selected; blocks are applied before that mode starts.
  let mut block_requested = false
  while i < args.length() {
    // Accept both `--flag value` and `--flag=value`.
    let (a, inline) = split_option(args[i])
    let mut inline_used = inline is Some(_)
    // Every valued option takes either the inline value or the next argument.
    let mut need = true
    let mut cur = ""
    match a {
      "--iface" => cur = "iface"
      "--prefix" => cur = "prefix"
      "--range" => cur = "range"
      "--start" => cur = "start"
      "--end" => cur = "end"
      "--mask" => cur = "mask"
      "--gateway" => cur = "gateway"
      "--dns" => cur = "dns"
      "--interval" => cur = "interval"
      "--sweep-timeout" => cur = "sweep-timeout"
      "--max-probes" => cur = "max-probes"
      "--block-duration" => cur = "block-duration"
      "--block-interval" => cur = "block-interval"
      "--no-block" => {
        cfg.block_duration = None
        cfg.block_interval = None
        need = false
      }
      "--v6" => {
        cfg.v6_enabled = true
        need = false
      }
      "--no-v6" => {
        v6_off = true
        need = false
      }
      "--no-clip-alert" => {
        cfg.monitor_clip_alert = false
        need = false
      }
      "--clip-window" => cur = "clip-window"
      "--tx-alert" => cur = "tx-alert"
      "--block-remote" => cur = "block-remote"
      "--unblock-remote" => cur = "unblock-remote"
      "--block-inbound" => cur = "block-inbound"
      "--unblock-inbound" => cur = "unblock-inbound"
      "--block-keep" => {
        cfg.block_keep_existing = true
        need = false
      }
      "--lan-stealth" => {
        cfg.lan_stealth = true
        block_requested = true
        need = false
      }
      "--lan-stealth-off" => {
        cfg.lan_stealth_off = true
        block_requested = true
        need = false
      }
      "--egress-url" => cur = "egress-url"
      "--rotate-cmd" => cur = "rotate-cmd"
      "--list-blocks" => {
        cfg.list_blocks = true
        need = false
        block_requested = true
      }
      "--v6-prefix" => cur = "v6-prefix"
      "--v6-range" => cur = "v6-range"
      "--v6-start" => cur = "v6-start"
      "--v6-end" => cur = "v6-end"
      "--v6-gateway" => cur = "v6-gateway"
      "--v6-dns" => cur = "v6-dns"
      "--monitor" => {
        mode = 3
        need = false
      }
      "--monitor-once" => {
        mode = 4
        need = false
      }
      "--monitor-refresh" => cur = "monitor-refresh"
      "--monitor-scope" => cur = "monitor-scope"
      "--with-rotate" => {
        cfg.monitor_with_rotate = true
        need = false
      }
      "--times" => cur = "times"
      "--once" => {
        cfg.max_changes = 1
        need = false
      }
      "--dry-run" => {
        cfg.dry_run = true
        need = false
      }
      "--full-scan" => {
        cfg.full_scan = true
        need = false
      }
      "--scan" => {
        // `--scan=all` / `--scan all` is a natural alias for `--scan-all`.
        match inline {
          Some(x) if x.equal_ignore_ascii_case("all") => {
            mode = 2
            inline_used = false
          }
          Some(x) => return Err("--scan takes no value, got " + x)
          None => {
            mode = 1
            if i + 1 < args.length() &&
              args[i + 1].equal_ignore_ascii_case("all") {
              mode = 2
              i = i + 1
            }
          }
        }
        need = false
      }
      "--scan-all" => {
        mode = 2
        need = false
      }
      "-h" | "--help" => return Err("help")
      _ => return Err("unknown option: " + a)
    }
    if !need && inline_used {
      return Err(a + " does not take a value")
    }
    if need {
      let v = match inline {
        Some(x) => x
        None => {
          i = i + 1
          if i >= args.length() {
            return Err("missing value for " + a)
          }
          args[i]
        }
      }
      match cur {
        "iface" => cfg.iface = v
        "prefix" => cfg.prefix = v
        "mask" => cfg.mask = v
        "gateway" => cfg.gateway = v
        "dns" =>
          cfg.dns = v.split(",").map(fn(x) { x.trim().to_owned() }).collect()
        "v6-prefix" => cfg.v6_prefix = v.trim().to_owned()
        "v6-range" => {
          let parts = split_iid_range(v)
          if parts.length() == 1 {
            match parse_iid(parts[0]) {
              Some(i) => cfg.set_v6_range(i, i)
              None => return Err("--v6-range expects an IID, got " + v)
            }
          } else if parts.length() == 2 {
            match parse_iid(parts[0]) {
              Some(a) =>
                match parse_iid(parts[1]) {
                  Some(b) => cfg.set_v6_range(a, b)
                  None => return Err("--v6-range endpoint is invalid: " + v)
                }
              None => return Err("--v6-range endpoint is invalid: " + v)
            }
          } else {
            return Err("--v6-range expects <start>-<end>, got " + v)
          }
        }
        "v6-start" =>
          match parse_iid(v) {
            Some(i) => cfg.v6_start_iid = i
            None => return Err("--v6-start expects an IID, got " + v)
          }
        "v6-end" =>
          match parse_iid(v) {
            Some(i) => cfg.v6_end_iid = i
            None => return Err("--v6-end expects an IID, got " + v)
          }
        "v6-gateway" => cfg.v6_gateway = v.trim().to_owned()
        "v6-dns" =>
          cfg.v6_dns = v.split(",").map(fn(x) { x.trim().to_owned() }).collect()
        "monitor-refresh" =>
          match parse_scaled(v, 1) {
            Some(n) if n >= 100 && n <= 60_000 => cfg.monitor_refresh_ms = n
            Some(_) =>
              return Err("--monitor-refresh must be between 100 ms and 60 s")
            None => return Err("--monitor-refresh expects a duration, got " + v)
          }
        "clip-window" =>
          match parse_scaled(v, 1) {
            Some(n) if n >= 100 && n <= 3_600_000 =>
              cfg.monitor_clip_window_ms = n
            Some(_) =>
              return Err("--clip-window must be between 100 ms and 1 h")
            None => return Err("--clip-window expects a duration, got " + v)
          }
        "tx-alert" =>
          match parse_rate(v) {
            Some(n) => cfg.monitor_tx_alert_bps = n
            None => return Err("--tx-alert expects a rate, got " + v)
          }
        "block-remote" | "unblock-remote" => {
          block_requested = true
          for spec in v.split(",") {
            let s = spec.trim().to_owned()
            if s == "" {
              continue
            }
            match parse_remote_endpoint(s) {
              Ok(ep) =>
                if cur == "block-remote" {
                  cfg.blocked_endpoints.push(ep)
                } else {
                  cfg.unblock_endpoints.push(ep)
                }
              Err(msg) => return Err("--" + cur + ": " + msg + ": " + s)
            }
          }
        }
        "block-inbound" | "unblock-inbound" => {
          block_requested = true
          for spec in v.split(",") {
            let s = spec.trim().to_owned()
            if s == "" {
              continue
            }
            if cur == "block-inbound" {
              cfg.block_inbound.push(s)
            } else {
              cfg.unblock_inbound.push(s)
            }
          }
        }
        "monitor-scope" => {
          let s = v.trim().to_owned()
          if s.equal_ignore_ascii_case("external") ||
            s.equal_ignore_ascii_case("wan") {
            cfg.monitor_external_only = true
          } else if s.equal_ignore_ascii_case("all") ||
            s.equal_ignore_ascii_case("lan") {
            cfg.monitor_external_only = false
          } else {
            return Err("--monitor-scope expects external or all, got " + v)
          }
        }
        "range" => range_spec = Some(v)
        "start" =>
          match parse_endpoint(cfg, v) {
            Some(n) => cfg.set_start(n)
            None => return Err("--start expects a host or IP, got " + v)
          }
        "end" =>
          match parse_endpoint(cfg, v) {
            Some(n) => cfg.set_end(n)
            None => return Err("--end expects a host or IP, got " + v)
          }
        "times" =>
          match to_int(v) {
            Some(n) => cfg.max_changes = n
            None => return Err("--times expects a number, got " + v)
          }
        "interval" =>
          // Default unit is minutes; `120s` or `120sec` are accepted as well.
          match parse_scaled(v, 60_000) {
            Some(n) if n >= 60_000 => cfg.interval_ms = Some(n)
            Some(_) => return Err("--interval must be at least 1 minute")
            None => return Err("--interval expects a duration, got " + v)
          }
        "sweep-timeout" =>
          // Default unit is milliseconds; `0.2s` is not accepted, `200ms` is.
          match parse_scaled(v, 1) {
            Some(n) if n >= 20 && n <= 5000 => cfg.sweep_timeout_ms = n
            Some(_) =>
              return Err("--sweep-timeout must be between 20 and 5000 ms")
            None => return Err("--sweep-timeout expects a duration, got " + v)
          }
        "max-probes" =>
          match to_int(v) {
            Some(n) if n >= 1 && n <= 100 => cfg.max_probes = n
            Some(_) => return Err("--max-probes must be between 1 and 100")
            None => return Err("--max-probes expects a number, got " + v)
          }
        "block-duration" =>
          match parse_num_range(v, 1000) {
            Some((a, 0)) if a == 0 => cfg.block_duration = None
            Some((a, b)) if a >= 0 && b >= a =>
              cfg.block_duration = Some({ min_ms: a, max_ms: b, })
            Some(_) =>
              return Err(
                "--block-duration needs non-negative durations, min <= max",
              )
            None =>
              return Err(
                "--block-duration expects <s> or <min>-<max>, got " + v,
              )
          }
        "block-interval" =>
          match parse_num_range(v, 60_000) {
            Some((a, b)) if a >= 0 && b >= a =>
              cfg.block_interval = Some({ min_ms: a, max_ms: b, })
            Some(_) =>
              return Err(
                "--block-interval needs non-negative durations, min <= max",
              )
            None =>
              return Err(
                "--block-interval expects <m> or <min>-<max>, got " + v,
              )
          }
        "egress-url" => {
          let t = v.trim().to_owned()
          if !(t.has_prefix("http://") || t.has_prefix("https://")) {
            return Err(
              "--egress-url expects an http:// or https:// URL, got " + v,
            )
          }
          cfg.egress_url = t
        }
        "rotate-cmd" => {
          let t = v.trim().to_owned()
          if t == "" {
            return Err("--rotate-cmd must not be empty")
          }
          cfg.rotate_cmd = t
        }
        _ => return Err("unhandled option " + a)
      }
    }
    i = i + 1
  }
  if range_spec is Some(spec) {
    match apply_range(cfg, spec) {
      Ok(_) => ()
      Err(msg) => return Err(msg)
    }
  }
  match cfg.target_range {
    Some(r) =>
      if r.start_host < 1 || r.end_host > 254 || r.start_host > r.end_host {
        return Err(
          "invalid host range: " +
          r.start_host.to_string() +
          "-" +
          r.end_host.to_string(),
        )
      }
    None => ()
  }
  // Applied last so `--no-v6` wins regardless of argument order, and so an
  // explicit `--v6` outside monitor mode is still honoured.
  if v6_off {
    cfg.v6_enabled = false
  } else if cfg.monitor_with_rotate {
    cfg.v6_enabled = true
  }
  if cfg.v6_enabled {
    if cfg.v6_start_iid < 1 ||
      cfg.v6_end_iid > 0x7FFFFFFF ||
      cfg.v6_start_iid > cfg.v6_end_iid {
      return Err(
        "invalid --v6-range: " +
        cfg.v6_start_iid.to_string() +
        "-" +
        cfg.v6_end_iid.to_string(),
      )
    }
  }
  // Egress rotation is its own loop: it never touches the adapter, so it gets
  // its own mode instead of the LAN rotation loop. Firewall actions still run
  // before the loop (see main). A firewall-only invocation must not silently
  // start the LAN rotation loop.
  if mode == 0 && (cfg.egress_url != "" || cfg.rotate_cmd != "") {
    mode = 6
  } else if block_requested && mode == 0 {
    mode = 5
  }
  Ok((cfg, mode))
}

///|
/// Draw random addresses until one turns out to be free, then print it.
///
/// This is the fast path: no full-subnet classification, just one probe per
/// candidate and an early exit as soon as an address answers nothing.
async fn print_pick(cfg : Config) -> Unit {
  let state = read_adapter(cfg.iface, cfg.prefix)
  let pick = cfg.pick_free(state.host, max_probes=cfg.max_probes)
  println("adapter : " + cfg.iface)
  println("current : " + (if state.ip == "" { "(none)" } else { state.ip }))
  println("range   : " + cfg.range_text())
  if pick.exhausted {
    // Ten random probes failed: switch to the full scan rather than reporting
    // a false "no free address" or continuing to guess.
    println(
      "random  : no free address in " +
      pick.attempts.to_string() +
      " probes (" +
      pick.elapsed_ms.to_string() +
      " ms), falling back to full scan",
    )
    let scan = cfg.scan(state.host)
    println(
      "sweep   : " +
      scan.via +
      ", " +
      scan.elapsed_ms.to_string() +
      " ms, " +
      scan.free.length().to_string() +
      " free / " +
      cfg.occupied_in_pool(scan).to_string() +
      " occupied in pool",
    )
    if scan.free.length() == 0 {
      println("free    : (none)")
    } else {
      // Pick deterministically from the confirmed free list so the result is
      // still a usable single address.
      println("free    : " + cfg.addr(scan.free[0]))
    }
    return
  }
  println(
    "tried   : " +
    pick.attempts.to_string() +
    " candidate(s) in " +
    pick.elapsed_ms.to_string() +
    " ms",
  )
  println("free    : " + pick.ip)
}

///|
/// Print the full occupancy of the pool and exit.
async fn print_scan(cfg : Config) -> Unit {
  let state = read_adapter(cfg.iface, cfg.prefix)
  let scan = cfg.scan(state.host)
  println("adapter : " + cfg.iface)
  println("current : " + (if state.ip == "" { "(none)" } else { state.ip }))
  println("range   : " + cfg.range_text())
  println(
    "sweep   : " +
    cfg.prefix +
    ".0/24, " +
    scan.via +
    ", " +
    scan.elapsed_ms.to_string() +
    " ms",
  )
  println("occupied: " + cfg.occupied_in_pool(scan).to_string() + " in pool")
  println("free    : " + scan.free.length().to_string())
  println("")
  println("live addresses in the subnet:")
  let hosts : Array[Int32] = []
  for h in scan.occupied {
    hosts.push(h)
  }
  hosts.sort()
  for h in hosts {
    let why = match scan.reasons.get(h) {
      Some(r) => r
      None => "unknown"
    }
    let in_pool = cfg.in_range(h)
    println(
      "  " +
      cfg.addr(h) +
      "  (" +
      why +
      ")" +
      (if in_pool { "  [pool]" } else { "" }),
    )
  }
  println("")
  println("free addresses:")
  if scan.free.length() == 0 {
    println("  (none)")
  } else {
    println("  " + scan.free.map(fn(h) { cfg.addr(h) }).join("\n  "))
  }
}

///|
async fn main {
  let argv = @env.args()
  let args : Array[String] = []
  for i = 1; i < argv.length(); i = i + 1 {
    args.push(argv[i])
  }
  match parse_args(args) {
    Err("help") => println(usage())
    Err(msg) => {
      println("error: " + msg)
      println("")
      println(usage())
    }
    Ok((cfg, mode)) => {
      // Firewall rules are applied before any other mode: monitoring a block
      // should show the live state, and a block-only run needs no rotation.
      apply_blocks(cfg)
      if mode == 1 {
        print_pick(cfg)
      } else if mode == 2 {
        print_scan(cfg)
      } else if mode == 3 {
        run_monitor(
          cfg.monitor_refresh_ms,
          cfg.monitor_external_only,
          if cfg.monitor_with_rotate {
            Some(cfg)
          } else {
            None
          },
          cfg.iface,
          cfg.monitor_clip_alert,
          cfg.monitor_clip_window_ms,
          cfg.monitor_tx_alert_bps,
          cfg.blocked_endpoints,
        )
      } else if mode == 4 {
        run_monitor_once(
          cfg.monitor_external_only,
          cfg.monitor_clip_alert,
          cfg.monitor_clip_window_ms,
          cfg.monitor_tx_alert_bps,
          cfg.blocked_endpoints,
        )
      } else if mode == 6 {
        run_egress_loop(cfg)
      } else if mode != 5 {
        run_loop(cfg)
      }
    }
  }
}
