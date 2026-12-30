///|
/// The rotation loop: find a free address, apply it, wait, repeat.
///
/// Two discovery strategies are available. The default draws random addresses
/// from the pool and stops at the first one that answers nothing, which costs
/// a few hundred milliseconds. `--full-scan` classifies the whole subnet
/// first and then picks from the free list, which is slower but sees every
/// live host.

///|
/// Outcome of a single rotation attempt.
pub(all) enum Outcome {
  /// Address was changed to `ip`.
  Changed(String)
  /// The pool had no usable address; the adapter was left untouched.
  NoFreeAddress
  /// A free address was picked but applying it failed.
  ApplyFailed(String, String)
}

///|
/// How many candidates to re-probe before giving up on a cycle.
let max_candidate_attempts : Int32 = 5

///|
/// Draw one value from an inclusive millisecond range. A degenerate range
/// (`min == max`) always yields that fixed value.
fn sample_ms(range : DurationRange?) -> Int32 {
  match range {
    Some(r) =>
      if r.max_ms <= r.min_ms {
        r.min_ms
      } else {
        let width = r.max_ms - r.min_ms + 1
        r.min_ms + @random.int32(limit=width)
      }
    None => 0
  }
}

///|
/// Render a pause length for logs: whole seconds keep the `Ns` form, shorter
/// or fractional pauses are shown in milliseconds so 50 ms does not print 0s.
fn pause_text(ms : Int32) -> String {
  if ms >= 1000 && ms % 1000 == 0 {
    (ms / 1000).to_string() + "s"
  } else {
    ms.to_string() + "ms"
  }
}

///|
/// Perform one rotation: find a free address and apply it.
///
/// The pool is always re-examined immediately before the change, never reused
/// from an earlier cycle: a cached "free" list goes stale within seconds on a
/// live network.
pub async fn rotate_once(cfg : Config) -> Outcome {
  let state = read_adapter(cfg.iface, cfg.prefix)
  if cfg.full_scan {
    rotate_with_scan(cfg, state)
  } else {
    rotate_with_pick(cfg, state)
  }
}

///|
/// Apply `ip`, then confirm the adapter really took it.
///
/// Shared by both discovery strategies so the write path cannot drift apart.
async fn commit(cfg : Config, ip : String, host : Int32) -> Outcome {
  if cfg.dry_run {
    log("dry-run: would set " + ip + " (host " + host.to_string() + ")")
    return Changed(ip)
  }

  let (ok, err) = apply_address(cfg, ip)
  if !ok {
    return ApplyFailed(ip, err)
  }

  // DNS is only touched when the user asked for it explicitly.
  if cfg.dns.length() > 0 {
    let (dns_ok, dns_err) = apply_dns(cfg)
    if !dns_ok {
      log("warn: DNS not fully applied -> " + dns_err)
    }
  }

  // Confirm the adapter really took the new address.
  let after = read_adapter(cfg.iface, cfg.prefix)
  if after.ip != ip {
    return ApplyFailed(ip, "adapter reports " + after.ip + " after change")
  }
  Changed(ip)
}

///|
/// Default strategy: draw random addresses until one is free, then apply it.
///
/// `pick_free` probes each candidate and returns the first one that stays
/// silent, so its own probe is already the last check before the change —
/// there is no stale list in between. The loop inside `pick_free` visits every
/// candidate at most once, so an exhausted pool terminates the cycle instead
/// of spinning.
async fn rotate_with_pick(cfg : Config, state : AdapterState) -> Outcome {
  let pick = cfg.pick_free(state.host, max_probes=cfg.max_probes)

  if pick.exhausted {
    log(
      "pick: no free address in " +
      pick.attempts.to_string() +
      " random probes (" +
      pick.elapsed_ms.to_string() +
      " ms); falling back to full scan",
    )
    // Ten failed guesses are the hand-off point: stop guessing and classify
    // the whole subnet instead. The fallback has its own bounded candidate
    // loop, so a cycle can never spin forever.
    return rotate_with_scan(cfg, state)
  }

  log(
    "pick: " +
    pick.ip +
    " free after " +
    pick.attempts.to_string() +
    " candidate(s) (" +
    pick.elapsed_ms.to_string() +
    " ms)",
  )
  commit(cfg, pick.ip, pick.host)
}

///|
/// Optional strategy (`--full-scan`): classify the whole subnet, then apply.
///
/// The free list is shuffled so successive addresses stay unpredictable, and
/// each candidate is re-probed right before it is applied because the sweep
/// takes long enough for a host to appear meanwhile.
async fn rotate_with_scan(cfg : Config, state : AdapterState) -> Outcome {
  let scan = cfg.scan(state.host)

  log(
    "scan: " +
    scan.free.length().to_string() +
    " free / " +
    cfg.occupied_in_pool(scan).to_string() +
    " occupied in pool, " +
    scan.occupied.length().to_string() +
    " live in " +
    cfg.prefix +
    ".0/24 (" +
    scan.via +
    ", " +
    scan.elapsed_ms.to_string() +
    " ms)",
  )

  if scan.free.length() == 0 {
    return NoFreeAddress
  }

  // Shuffle candidate positions so successive addresses are unpredictable.
  let order : Array[Int32] = []
  for i = 0; i < scan.free.length(); i = i + 1 {
    order.push(i)
  }
  @random.shuffle(length=order.length(), fn(a, b) {
    let t = order[a]
    order[a] = order[b]
    order[b] = t
  })

  let attempts = if scan.free.length() < max_candidate_attempts {
    scan.free.length()
  } else {
    max_candidate_attempts
  }

  for n = 0; n < attempts; n = n + 1 {
    let host = scan.free[order[n]]
    let ip = cfg.addr(host)

    // Guard against a host that appeared between the scan and the apply.
    if probe_alive(ip, timeout=cfg.sweep_timeout_ms) {
      log("skip " + ip + ": occupied since the scan, trying another address")
      continue
    }
    return commit(cfg, ip, host)
  }
  NoFreeAddress
}

///|
/// Rotate the IPv6 side once, in parallel with the IPv4 side.
///
/// The address is added as a temporary static address, checked by DAD, and
/// then every other preferred address on the adapter is deprecated so new
/// connections actually use the freshly picked source. The previous managed
/// address is deleted; link-local and default routes are never touched.
pub async fn rotate_v6_once(cfg : Config, previous : String?) -> Outcome {
  let addrs = read_v6_addresses(cfg.iface)
  let current : Array[String] = []
  for a in addrs {
    current.push(a.ip)
  }
  let pick = cfg.pick_free_v6(current)
  log(
    "v6 pick: " +
    (if pick.exhausted { "(none)" } else { pick.ip }) +
    " after " +
    pick.attempts.to_string() +
    " candidate(s), " +
    pick.probes.to_string() +
    " probe(s), " +
    pick.occupied.to_string() +
    " occupied (" +
    pick.elapsed_ms.to_string() +
    " ms)",
  )
  if pick.exhausted {
    log("v6: no free IID in " + cfg.v6_range_text())
    return NoFreeAddress
  }

  if cfg.dry_run {
    log("v6 dry-run: would add " + pick.ip)
    for a in addrs {
      if a.ip != pick.ip && a.state == "Preferred" {
        log("v6 dry-run: would deprecate " + a.ip)
      }
    }
    match previous {
      Some(ip) if ip != pick.ip => log("v6 dry-run: would delete " + ip)
      _ => ()
    }
    return Changed(pick.ip)
  }

  let (ok, err) = add_v6_address(cfg, pick.ip)
  if !ok {
    return ApplyFailed(pick.ip, err)
  }
  let mut state = v6_dad_state(cfg.iface, pick.ip, 2000)
  let mut usable = state == "Preferred" || state == "Deprecated"
  if !usable {
    // Some ISP links answer neighbor solicitations for every address in the
    // delegated /64, so DAD always reports Duplicate even for a free address.
    // Retry once with DAD disabled on this interface, then restore the setting.
    log(
      "v6 DAD state=" +
      (if state == "" { "none" } else { state }) +
      " for " +
      pick.ip +
      "; retrying with dadtransmits=0",
    )
    let original_dad = v6_dad_transmits(cfg.iface)
    if set_v6_dad_transmits(cfg.iface, 0) {
      let _ = delete_v6_address(cfg, pick.ip)
      let (again_ok, again_err) = add_v6_address(cfg, pick.ip)
      if again_ok {
        state = v6_dad_state(cfg.iface, pick.ip, 1000)
        usable = state == "Preferred" ||
          state == "Deprecated" ||
          state == "Tentative"
      } else {
        log("v6 re-add failed: " + again_err)
      }
      if !set_v6_dad_transmits(cfg.iface, original_dad) {
        log("warn: could not restore DadTransmits=" + original_dad.to_string())
      }
    } else {
      log("warn: could not disable DAD on " + cfg.iface)
    }
  }
  if !usable {
    let _ = delete_v6_address(cfg, pick.ip)
    return ApplyFailed(
      pick.ip,
      "DAD state " + (if state == "" { "none" } else { state }),
    )
  }
  if cfg.v6_dns.length() > 0 {
    let (dns_ok, dns_err) = apply_v6_dns(cfg)
    if !dns_ok {
      log("warn: IPv6 DNS not fully applied -> " + dns_err)
    }
  }

  // Deprecate the old SLAAC/temporary addresses so the new static address
  // becomes the preferred source for new connections.
  for a in read_v6_addresses(cfg.iface) {
    if a.ip != pick.ip && a.state == "Preferred" {
      let (d_ok, d_err) = deprecate_v6_address(cfg, a.ip)
      if d_ok {
        log("v6 deprecate: " + a.ip)
      } else {
        log("warn: could not deprecate " + a.ip + ": " + d_err)
      }
    }
  }

  // Remove this tool's previous address, plus any stale static address left
  // in the pool by an earlier run.
  let after = read_v6_addresses(cfg.iface)
  for a in after {
    let owned = match previous {
      Some(ip) => a.ip == ip
      None => false
    }
    let in_pool = match cfg.v6_iid_of(a.ip) {
      Some(i) => cfg.v6_in_range(i)
      None => false
    }
    let stale = a.prefix_origin == "Manual" && in_pool
    if a.ip != pick.ip && (owned || stale) {
      let (del_ok, del_err) = delete_v6_address(cfg, a.ip)
      if del_ok {
        log("v6 delete: " + a.ip)
      } else {
        log("warn: could not delete " + a.ip + ": " + del_err)
      }
    }
  }
  Changed(pick.ip)
}

///|
/// Run the rotator until `max_changes` is reached (forever when `0`).
pub async fn run_loop(original : Config) -> Unit {
  let cfg = original
  if !cfg.dry_run && !is_admin() {
    log("FATAL: administrator rights are required to change the IP address.")
    log(
      "       Re-run this tool from an elevated (Run as administrator) shell.",
    )
    return
  }

  if cfg.v6_enabled && cfg.v6_prefix == "auto" {
    let mut found = ""
    for a in read_v6_addresses(cfg.iface) {
      if found == "" &&
        (a.prefix_origin == "RouterAdvertisement" || a.prefix_origin == "DHCP") {
        match v6_prefix_of(a.ip) {
          Some(p) => found = p
          None => ()
        }
      }
    }
    if found == "" {
      // IPv6 is best-effort: a machine without global IPv6 must not lose
      // IPv4 rotation just because --with-rotate implies --v6.
      log(
        "warn: could not auto-detect a global IPv6 /64 prefix; IPv6 disabled (pass --v6-prefix to force).",
      )
      cfg.v6_enabled = false
    } else {
      cfg.v6_prefix = found
    }
  }
  if cfg.v6_enabled &&
    (cfg.v6_prefix == "" || parse_v6_prefix(cfg.v6_prefix) is None) {
    log(
      "warn: --v6 needs a valid /64 prefix, e.g. --v6-prefix 240e:331:2463:f700; IPv6 disabled.",
    )
    cfg.v6_enabled = false
  }
  if cfg.v6_enabled && cfg.v6_start_iid > cfg.v6_end_iid {
    log("warn: --v6-range start exceeds end; IPv6 disabled.")
    cfg.v6_enabled = false
  }

  let state = read_adapter(cfg.iface, cfg.prefix)
  if state.ip == "" {
    log("FATAL: no IPv4 address found on adapter '" + cfg.iface + "'.")
    log(
      "       Check the adapter name with: netsh interface ipv4 show interfaces",
    )
    return
  }
  if state.host is None {
    log(
      "FATAL: current address " +
      state.ip +
      " is outside subnet " +
      cfg.prefix +
      ".0/24",
    )
    return
  }

  // Warn when the configured mask/gateway differ from what the adapter uses
  // today: applying the wrong values would silently break connectivity.
  if state.mask != "" && state.mask != cfg.mask {
    log(
      "warn: adapter mask is " +
      state.mask +
      " but " +
      cfg.mask +
      " will be applied (use --mask to match)",
    )
  }
  if state.gateway != "" && state.gateway != cfg.gateway {
    log(
      "warn: adapter gateway is " +
      state.gateway +
      " but " +
      cfg.gateway +
      " will be applied (use --gateway to match)",
    )
  }

  log(
    "start: adapter=" +
    cfg.iface +
    " current=" +
    state.ip +
    " range=" +
    cfg.range_text() +
    " interval=" +
    (cfg.interval() / 1000).to_string() +
    "s block=" +
    (if cfg.blocking_enabled() { "on" } else { "off" }) +
    " mode=" +
    (if cfg.full_scan { "full-scan" } else { "random-pick" }) +
    (if cfg.v6_enabled { " v6=" + cfg.v6_range_text() } else { "" }) +
    (if cfg.dry_run { " [dry-run]" } else { "" }),
  )

  // `cycles` bounds the loop, not `changed`: a pool that stays exhausted or an
  // adapter that keeps rejecting the write would otherwise spin forever when
  // `--times` is set, because neither outcome advances a success counter.
  let mut cycles = 0
  let mut changed = 0
  let mut previous_v6 : String? = None
  let mut next_block_at : Int64? = None
  if cfg.blocking_enabled() {
    next_block_at = Some(
      @async.now() + sample_ms(cfg.block_interval).to_int64(),
    )
  }
  while cfg.max_changes == 0 || cycles < cfg.max_changes {
    cycles = cycles + 1
    // Random blocking: pause the loop for a sampled duration, then schedule
    // the next pause after another sampled interval. Dry-run only logs it.
    if next_block_at is Some(at) {
      if @async.now() >= at {
        let pause = sample_ms(cfg.block_duration)
        if cfg.dry_run {
          log("block: would pause " + pause_text(pause))
        } else {
          log("block: pausing " + pause_text(pause))
          // `0` is a valid zero-length block: log the event and reschedule,
          // but skip the sleep so the loop stays responsive.
          if pause > 0 {
            @async.sleep(pause)
          }
        }
        next_block_at = Some(
          @async.now() + sample_ms(cfg.block_interval).to_int64(),
        )
      }
    }
    match rotate_once(cfg) {
      Changed(ip) => {
        changed = changed + 1
        status_slot.last_event = "IPv4 -> " +
          ip +
          " (#" +
          changed.to_string() +
          ")"
        log("changed -> " + ip + " (change #" + changed.to_string() + ")")
      }
      NoFreeAddress =>
        log("no usable free address in pool; keeping current address")
      ApplyFailed(ip, err) =>
        log("FAILED to set " + ip + ": " + err + " (keeping current address)")
    }
    if cfg.v6_enabled {
      match rotate_v6_once(cfg, previous_v6) {
        Changed(ip) => {
          previous_v6 = Some(ip)
          changed = changed + 1
          status_slot.last_event = "IPv6 -> " +
            ip +
            " (#" +
            changed.to_string() +
            ")"
          log("v6 changed -> " + ip + " (change #" + changed.to_string() + ")")
        }
        NoFreeAddress =>
          log("v6: no usable address; keeping the current IPv6 configuration")
        ApplyFailed(ip, err) => log("v6 FAILED to set " + ip + ": " + err)
      }
    }
    if cfg.max_changes != 0 && cycles >= cfg.max_changes {
      break
    }
    // Sleep until the next rotation; cancel-aware so Ctrl-C stays responsive.
    @async.sleep(cfg.interval())
  }
  log(
    "done: " +
    changed.to_string() +
    " change(s) in " +
    cycles.to_string() +
    " cycle(s)",
  )
}
