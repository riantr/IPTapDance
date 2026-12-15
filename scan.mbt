///|
/// Free-address discovery.
///
/// Three signals are combined so that a host which is silent for ICMP still
/// counts as occupied:
///   1. the ARP cache (`arp -a`) — cheap, covers recently seen neighbours;
///   2. an asynchronous whole-subnet ICMP sweep — one PowerShell process that
///      fires every echo request at once, so the whole /24 resolves in well
///      under a second;
///   3. a per-address `ping.exe` sweep, kept as a fallback for when the fast
///      path yields nothing at all.
/// A candidate is only considered free when no signal claims it.

///|
/// Occupancy information gathered by one scan pass.
pub(all) struct ScanResult {
  /// Host octets confirmed in use anywhere in the subnet.
  occupied : Array[Int32]
  /// Host octets of this pool that appear free, ascending.
  free : Array[Int32]
  /// Per-host detail for logging: `host -> reason`.
  reasons : Map[Int32, String]
  /// Wall-clock cost of the scan, in milliseconds.
  elapsed_ms : Int64
  /// Which discovery path produced the result: `fast`, `fallback` or `none`.
  via : String
}

///|
/// Append `v` to `arr` only when it is not already present. This gives the
/// scanner set semantics without using the Set collection, whose `insert` and
/// `add` methods are each deprecated by one of the two compilers in this
/// toolchain snapshot.
fn set_add(arr : Array[Int32], v : Int32) -> Unit {
  if !arr.contains(v) {
    arr.push(v)
  }
}

///|
/// Parse `arp -a` output and collect host octets of this subnet that have a
/// real hardware address.
///
/// Windows prints entries as `IP  MAC  TYPE`, and marks failed resolutions as
/// `incomplete` / `无效` with a zeroed MAC. Those are not real hosts, so they
/// are deliberately ignored.
pub fn Config::parse_arp(self : Config, text : String) -> Map[Int32, String] {
  let found : Map[Int32, String] = Map([])
  for line in split_lines(text) {
    let toks = tokenize(line)
    // An ARP record needs at least: IP, MAC, type.
    guard toks.length() >= 3 else { continue }
    let host = match self.host_of(toks[0]) {
      Some(h) => h
      None => continue
    }
    let mac = toks[1]
    // Skip broadcast/multicast style entries and unresolved addresses.
    guard mac != "ff-ff-ff-ff-ff-ff" else { continue }
    guard mac != "00-00-00-00-00-00" else { continue }
    guard !mac.contains("incomplete") else { continue }
    found[host] = "arp " + mac
  }
  found
}

///|
/// Probe one address with a single short ICMP echo.
///
/// The exit status alone is not trustworthy: Windows can report success for a
/// gateway-generated "host unreachable" answer, so a real reply is confirmed
/// by looking for `TTL=` in the output.
pub async fn probe_alive(ip : String, timeout~ : Int32 = 300) -> Bool {
  let out = run_capture("ping", ["-n", "1", "-w", timeout.to_string(), ip])
  if out.exit_code != 0 {
    return false
  }
  out.stdout.contains("TTL=") || out.stdout.contains("ttl=")
}

///|
/// Build the PowerShell snippet that sweeps a subnet with asynchronous ICMP.
///
/// Every echo request is started before any of them is awaited, so the total
/// cost is roughly one timeout instead of `count * timeout`. `SendPingAsync`
/// also reports a precise `Status`, which removes the need to trust the exit
/// code or to look for a `TTL=` marker.
fn sweep_script(
  prefix : String,
  first : Int32,
  last : Int32,
  timeout_ms : Int32,
) -> String {
  "$ErrorActionPreference='SilentlyContinue';" +
  "$p=" +
  ps_quote(prefix) +
  ";" +
  "$a=" +
  first.to_string() +
  ";$b=" +
  last.to_string() +
  ";" +
  "$m=" +
  timeout_ms.to_string() +
  ";" +
  "$ips=@();$ts=@();" +
  "foreach($i in $a..$b){" +
  "$ip=$p+'.'+$i;$ips+=$ip;" +
  "$ts+=(New-Object System.Net.NetworkInformation.Ping).SendPingAsync($ip,$m)};" +
  "[System.Threading.Tasks.Task]::WaitAll([System.Threading.Tasks.Task[]]$ts);" +
  "for($k=0;$k -lt $ts.Count;$k++){" +
  "try{if($ts[$k].Result.Status -eq 'Success'){$ips[$k]}}catch{}}"
}

///|
/// Sweep `first..last` of `prefix` and return the addresses that answered.
///
/// One process handles the whole range; an empty result means either a truly
/// empty subnet or a PowerShell failure, and the caller decides what to do
/// about it.
pub async fn subnet_sweep(
  prefix : String,
  first : Int32,
  last : Int32,
  timeout_ms : Int32,
) -> Array[String] {
  let out = ps(sweep_script(prefix, first, last, timeout_ms))
  let alive : Array[String] = []
  for line in split_lines(out) {
    let t = line.trim().to_owned()
    if t != "" {
      alive.push(t)
    }
  }
  alive
}

///|
/// Legacy sweep: one `ping.exe` per address, bounded by `limit`.
///
/// Only used when the fast path returns nothing, because spawning a process
/// per address costs seconds for a full subnet.
async fn Config::sweep_pool_ping(
  self : Config,
  occupied : Array[Int32],
  reasons : Map[Int32, String],
  limit : Int32,
) -> Unit {
  let sem = @semaphore.Semaphore(limit)
  @async.with_task_group(fn(tg) {
    for host in self.hosts() {
      tg.spawn_bg(async fn() {
        sem.acquire()
        defer sem.release()
        if probe_alive(self.addr(host)) {
          set_add(occupied, host)
          if !reasons.contains(host) {
            reasons[host] = "icmp reply"
          }
        }
      })
    }
  })
}

///|
/// Scan the subnet and classify every address of the pool.
///
/// The whole `/24` is swept rather than just the pool: it costs the same
/// (one process, one timeout) and it also refreshes the ARP cache, which is
/// what catches ICMP-silent neighbours.
pub async fn Config::scan(
  self : Config,
  current_host : Int32?,
  limit~ : Int32 = 32,
) -> ScanResult {
  let started = @async.now()
  let occupied : Array[Int32] = []
  let reasons : Map[Int32, String] = Map([])

  // 1. ARP cache: instant, and catches ICMP-silent neighbours.
  let arp_out = run_capture("arp", ["-a"])
  for host, reason in self.parse_arp(arp_out.stdout) {
    set_add(occupied, host)
    reasons[host] = reason
  }

  // 2. Fast asynchronous sweep over the entire subnet.
  let alive = subnet_sweep(self.prefix, 1, 254, self.sweep_timeout_ms)
  for ip in alive {
    match self.host_of(ip) {
      Some(host) => {
        set_add(occupied, host)
        if !reasons.contains(host) {
          reasons[host] = "icmp reply"
        }
      }
      None => ()
    }
  }

  // 3. A completely silent subnet is almost always a failed sweep (no
  //    PowerShell, blocked by policy), so fall back to per-address pings.
  let mut via = "fast"
  if alive.length() == 0 {
    via = "fallback"
    self.sweep_pool_ping(occupied, reasons, limit)
  }

  // The address we are holding right now is never a candidate.
  if current_host is Some(h) {
    set_add(occupied, h)
    reasons[h] = "current address"
  }
  // The gateway is never a candidate either, even when it answers neither ARP
  // nor ICMP. This matters now that the default range is the whole subnet.
  match self.host_of(self.gateway) {
    Some(h) => {
      set_add(occupied, h)
      reasons[h] = "gateway"
    }
    None => ()
  }

  let free : Array[Int32] = []
  for host in self.hosts() {
    if !occupied.contains(host) {
      free.push(host)
    }
  }
  { occupied, free, reasons, elapsed_ms: @async.now() - started, via, }
}

///|
/// How many of the occupied addresses fall inside the configured pool.
pub fn Config::occupied_in_pool(self : Config, scan : ScanResult) -> Int32 {
  let mut n = 0
  for host in self.hosts() {
    if scan.occupied.contains(host) {
      n = n + 1
    }
  }
  n
}

///|
/// Maximum number of random draws before the caller falls back to a full scan.
///
/// A mostly idle pool is solved by the first draw, so this budget is only
/// reached on a crowded network. Keeping it small bounds the cost of guessing.
pub let max_random_attempts : Int32 = 10

///|
/// Result of a random-probe search for one usable address.
pub(all) struct PickResult {
  /// Host octet that was found free; `-1` when the budget ran out.
  host : Int32
  /// The usable address, empty when nothing was found.
  ip : String
  /// How many candidates were evaluated before returning.
  attempts : Int32
  /// Wall-clock cost of the search, in milliseconds.
  elapsed_ms : Int64
  /// True when the attempt budget was used up without finding a free address.
  /// The caller should then run the full scan.
  exhausted : Bool
}

///|
/// Draw random addresses from the pool and return the first one that is free.
///
/// This is the cheap counterpart of `Config::scan`: instead of classifying the
/// whole subnet, it draws at most `max_probes` addresses in random order and
/// stops at the first one that answers nothing. On a mostly idle pool that is
/// a single probe, so the result is available in a few hundred milliseconds
/// instead of seconds.
///
/// The probe budget is deliberately small: if ten random draws all turn up
/// occupied, guessing is no longer cheaper than a full scan and the caller
/// should switch to `Config::scan`. The budget also guarantees termination —
/// this function can never loop forever.
///
/// An address counts as occupied when any of these holds:
///   * it has a hardware address in the ARP cache (catches ICMP-silent hosts);
///   * it is the address this machine holds right now;
///   * it is the configured gateway;
///   * it answers a direct ICMP echo.
pub async fn Config::pick_free(
  self : Config,
  current_host : Int32?,
  max_probes~ : Int32 = max_random_attempts,
) -> PickResult {
  let started = @async.now()

  // Addresses already known to be taken, without spending a probe on each.
  let blocked : Array[Int32] = []
  let arp_out = run_capture("arp", ["-a"])
  for host, _reason in self.parse_arp(arp_out.stdout) {
    set_add(blocked, host)
  }
  if current_host is Some(h) {
    set_add(blocked, h)
  }
  // Never take over the gateway, even when it sits inside the pool.
  match self.host_of(self.gateway) {
    Some(h) => set_add(blocked, h)
    None => ()
  }

  // Random order over the pool: no repeats, so the search is bounded.
  let order : Array[Int32] = []
  for host in self.hosts() {
    order.push(host)
  }
  @random.shuffle(length=order.length(), fn(a, b) {
    let t = order[a]
    order[a] = order[b]
    order[b] = t
  })

  let mut attempts = 0
  let mut probes = 0
  for host in order {
    attempts = attempts + 1
    if blocked.contains(host) {
      continue
    }
    probes = probes + 1
    if !probe_alive(self.addr(host), timeout=self.sweep_timeout_ms) {
      return {
        host,
        ip: self.addr(host),
        attempts,
        elapsed_ms: @async.now() - started,
        exhausted: false,
      }
    }
    // Ten failed guesses are enough: hand control back so the caller can run
    // the full scan instead of continuing to guess on a crowded pool.
    if probes >= max_probes {
      break
    }
  }
  {
    host: -1,
    ip: "",
    attempts,
    elapsed_ms: @async.now() - started,
    exhausted: true,
  }
}

///|
/// Probe one IPv6 address with a short ICMP echo.
///
/// Windows `ping -6` prints locale-dependent text and no `TTL=` marker, so the
/// PowerShell `.Status` is the only reliable success signal.
pub async fn probe_alive_v6(ip : String, timeout~ : Int32 = 300) -> Bool {
  let script = "try{$r=(New-Object System.Net.NetworkInformation.Ping).SendPingAsync(" +
    ps_quote(ip) +
    "," +
    timeout.to_string() +
    ").Result;if($r.Status -eq 'Success'){'alive'}}catch{}"
  ps(script) == "alive"
}

///|
/// Result of a bounded IPv6 search inside the configured /64 pool.
pub(all) struct V6PickResult {
  /// IID that was found free; `-1` when the pool is exhausted.
  iid : Int32
  /// Full IPv6 address, empty on exhaustion.
  ip : String
  /// Candidates examined, including known-blocked ones.
  attempts : Int32
  /// ICMP probes actually sent.
  probes : Int32
  /// Candidates rejected from the neighbour cache or address list.
  occupied : Int32
  /// Wall-clock cost of the search.
  elapsed_ms : Int64
  /// True when no usable address was found.
  exhausted : Bool
}

///|
/// Draw IPv6 IIDs at random, then fall back to a full sweep of the small pool.
///
/// A /64 cannot be scanned exhaustively, so this function only ever touches
/// the explicitly configured IID pool. Neighbour-cache entries, addresses
/// already bound to this adapter, and the gateway are rejected without a
/// probe. The random phase is bounded by `max_probes`; if it runs out, the
/// whole pool is swept once and the function returns — never a dead loop.
pub async fn Config::pick_free_v6(
  self : Config,
  current_ips : Array[String],
) -> V6PickResult {
  let started = @async.now()
  let blocked : Array[Int32] = []

  for ip in read_v6_neighbors(self.iface) {
    match self.v6_iid_of(ip) {
      Some(i) => set_add(blocked, i)
      None => ()
    }
  }
  for ip in current_ips {
    match self.v6_iid_of(ip) {
      Some(i) => set_add(blocked, i)
      None => ()
    }
  }
  match self.v6_iid_of(self.v6_gateway) {
    Some(i) => set_add(blocked, i)
    None => ()
  }

  let order = self.v6_hosts()
  @random.shuffle(length=order.length(), fn(a, b) {
    let t = order[a]
    order[a] = order[b]
    order[b] = t
  })

  let mut attempts = 0
  let mut probes = 0
  // Phase 1: random draws, at most `max_probes` real ICMP probes.
  for iid in order {
    attempts = attempts + 1
    if blocked.contains(iid) {
      continue
    }
    probes = probes + 1
    if !probe_alive_v6(self.v6_addr(iid), timeout=self.sweep_timeout_ms) {
      return {
        iid,
        ip: self.v6_addr(iid),
        attempts,
        probes,
        occupied: blocked.length(),
        elapsed_ms: @async.now() - started,
        exhausted: false,
      }
    }
    if probes >= self.max_probes {
      break
    }
  }

  // Phase 2: the random budget failed, so classify the whole bounded pool.
  for iid in order {
    attempts = attempts + 1
    if blocked.contains(iid) {
      continue
    }
    probes = probes + 1
    if !probe_alive_v6(self.v6_addr(iid), timeout=self.sweep_timeout_ms) {
      return {
        iid,
        ip: self.v6_addr(iid),
        attempts,
        probes,
        occupied: blocked.length(),
        elapsed_ms: @async.now() - started,
        exhausted: false,
      }
    }
  }
  {
    iid: -1,
    ip: "",
    attempts,
    probes,
    occupied: blocked.length(),
    elapsed_ms: @async.now() - started,
    exhausted: true,
  }
}
