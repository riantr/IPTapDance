///|
/// Public egress (WAN) IP rotation framework.
///
/// The default LAN rotation only changes this machine's local address behind
/// the router; NAT44/NAT66 means the address websites see does not change.
/// This loop instead runs a user-supplied switching command each cycle
/// (`--rotate-cmd`) and verifies the public egress IP through a plain-text
/// echo URL (`--egress-url`). The actual switch mechanism (proxy pool,
/// dial-up redial, multi-WAN, ...) stays external and pluggable.

///|
/// Shorten captured command output for one log line.
fn brief_text(s : String) -> String {
  let t = s.trim().to_owned()
  if t.length() > 200 {
    t[:200].to_owned() + "..."
  } else {
    t
  }
}

///|
/// True when `s` is a dotted-quad IPv4 or a valid IPv6 address.
fn looks_like_ip(s : String) -> Bool {
  if is_ipv4(s) {
    return true
  }
  match parse_ipv6(s) {
    Some(_) => true
    None => false
  }
}

///|
/// Fetch the public egress IP from a plain-text echo URL.
/// PowerShell is tried first because it honours the system (WinINET) proxy
/// settings; `curl.exe` is the fallback and only sees its own `http_proxy` /
/// `https_proxy` environment, not system proxy settings.
pub async fn fetch_egress_ip(url : String) -> Result[String, String] {
  let script = "[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12; try { (Invoke-WebRequest -Uri " +
    ps_quote(url) +
    " -UseBasicParsing -TimeoutSec 10).Content.Trim() } catch { '' }"
  let ps_body = ps(script)
  if looks_like_ip(ps_body) {
    return Ok(ps_body)
  }
  let ps_detail = if ps_body == "" {
    "powershell: no body or error"
  } else {
    "powershell body: " + brief_text(ps_body)
  }
  let out = run_capture("curl.exe", ["-fsS", "--max-time", "10", url])
  if out.exit_code == 0 {
    let body = out.stdout.trim().to_owned()
    if looks_like_ip(body) {
      return Ok(body)
    }
    return Err(
      url +
      " (" +
      ps_detail +
      "; curl unexpected body: " +
      brief_text(body) +
      ")",
    )
  }
  let err = out.stderr.trim().to_owned()
  let curl_detail = "curl exit " +
    out.exit_code.to_string() +
    (if err == "" { "" } else { ": " + brief_text(err) })
  Err(url + " (" + ps_detail + "; " + curl_detail + ")")
}

///|
/// Run the user-supplied egress switch command through PowerShell.
pub async fn run_rotate_command(cmd : String) -> Result[String, String] {
  let started = @async.now()
  let out = run_capture("powershell", [
    "-NoProfile", "-NonInteractive", "-Command", cmd,
  ])
  let ms = @async.now() - started
  if out.exit_code == 0 {
    Ok("exit=0 in " + ms.to_string() + " ms")
  } else {
    let detail = if out.stderr.trim() != "" { out.stderr } else { out.stdout }
    let d = brief_text(detail)
    Err(
      "exit=" +
      out.exit_code.to_string() +
      " in " +
      ms.to_string() +
      " ms" +
      (if d == "" { "" } else { ": " + d }),
    )
  }
}

///|
/// Egress rotation loop: run `--rotate-cmd` each cycle and verify the public
/// IP through `--egress-url`. Never touches the adapter, so no administrator
/// rights are required here (the switch command handles its own privileges).
pub async fn run_egress_loop(cfg : Config) -> Unit {
  let mut previous : String? = None
  let mut changes = 0
  if cfg.egress_url == "" {
    log(
      "warn: --rotate-cmd is set without --egress-url; egress IP change cannot be verified",
    )
  } else {
    match fetch_egress_ip(cfg.egress_url) {
      Ok(ip) => {
        previous = Some(ip)
        log("egress: current " + ip)
      }
      Err(msg) => log("egress: initial check failed: " + msg)
    }
  }
  let mut cycles = 0
  while cfg.max_changes == 0 || cycles < cfg.max_changes {
    cycles = cycles + 1
    if cfg.rotate_cmd != "" {
      if cfg.dry_run {
        log("dry-run: would run rotate command: " + cfg.rotate_cmd)
      } else {
        match run_rotate_command(cfg.rotate_cmd) {
          Ok(detail) => log("egress: rotate command ok (" + detail + ")")
          Err(detail) => log("egress: rotate command failed (" + detail + ")")
        }
      }
    }
    if cfg.egress_url != "" {
      match fetch_egress_ip(cfg.egress_url) {
        Ok(ip) => {
          match previous {
            Some(old) =>
              if old == ip {
                log("egress: unchanged " + ip)
              } else {
                changes = changes + 1
                log("egress: changed " + old + " -> " + ip)
              }
            None => log("egress: current " + ip)
          }
          previous = Some(ip)
        }
        Err(msg) => log("egress: check failed: " + msg)
      }
    }
    if cfg.max_changes != 0 && cycles >= cfg.max_changes {
      break
    }
    @async.sleep(cfg.interval())
  }
  log(
    "egress done: " +
    changes.to_string() +
    " ip change(s) in " +
    cycles.to_string() +
    " cycle(s)",
  )
}
