///|
/// Live outbound-connection monitor.
///
/// Windows does not expose per-process network byte counters through a stable
/// public API, so this view separates two things that are often confused:
/// global adapter throughput (TX/RX bytes per second) and per-process outbound
/// TCP connections (ports and remote endpoints). The table is htop-like: it
/// refreshes in place and lets the user kill a process with `k`.

///|
/// One outbound TCP connection owned by a process.
pub(all) struct Conn {
  pid : Int32
  name : String
  local_addr : String
  local_port : Int32
  remote_addr : String
  remote_port : Int32
  state : String
  age_s : Int32
}

///|
/// PIDs with a live connection to one of the explicitly blocked endpoints.
pub fn blocked_pids(
  conns : Array[Conn],
  endpoints : Array[RemoteEndpoint],
) -> Array[Int32] {
  let out : Array[Int32] = []
  for c in conns {
    let mut hit = false
    for ep in endpoints {
      if endpoint_matches(ep, c.remote_addr, c.remote_port) {
        hit = true
      }
    }
    if hit && !out.contains(c.pid) {
      out.push(c.pid)
    }
  }
  out
}

///|
/// Cumulative byte counters of one adapter.
pub(all) struct IfaceStat {
  name : String
  sent : Int64
  recv : Int64
}

///|
/// Per-process aggregate shown in the table.
pub(all) struct ProcRow {
  mut pid : Int32
  mut name : String
  mut conns : Int32
  mut established : Int32
  mut ports : Array[Int32]
  mut remotes : Array[String]
  mut age_s : Int32
}

///|
/// Mutable buffer filled by the background key-reader process.
priv struct KeyState {
  mut pending : String
}

///|
fn to_i32(s : String) -> Int32 {
  @string.parse_int(s.trim()) catch {
    _ => 0
  }
}

///|
fn to_i64(s : String) -> Int64 {
  @string.parse_int64(s.trim()) catch {
    _ => 0
  }
}

///|
fn starts_ci(s : StringView, p : StringView) -> Bool {
  if s.length() < p.length() {
    false
  } else {
    s[:p.length()].equal_ignore_ascii_case(p)
  }
}

///|
/// False for loopback, private LAN, link-local and unique-local destinations.
fn is_external(addr : String) -> Bool {
  let a = addr.trim()
  if a == "" || a == "0.0.0.0" || a == "::" || a == "127.0.0.1" || a == "::1" {
    return false
  }
  if starts_ci(a, "127.") || starts_ci(a, "10.") || starts_ci(a, "192.168.") {
    return false
  }
  if starts_ci(a, "169.254.") ||
    starts_ci(a, "fe80") ||
    starts_ci(a, "fc") ||
    starts_ci(a, "fd") ||
    starts_ci(a, "ff") {
    return false
  }
  if starts_ci(a, "172.") {
    let parts = a.split(".").collect()
    if parts.length() >= 2 {
      let second = to_i32(parts[1].to_owned())
      if second >= 16 && second <= 31 {
        return false
      }
    }
  }
  true
}

///|
/// Read the current outbound TCP connections via Get-NetTCPConnection.
pub async fn collect_conns(external_only : Bool) -> Array[Conn] {
  let script = "$skip=@('127.0.0.1','::1','0.0.0.0','::');" +
    "Get-NetTCPConnection | Where-Object { $_.State -in @('Established','SynSent','CloseWait') -and $_.RemoteAddress -notin $skip } | ForEach-Object {" +
    "$p=Get-Process -Id $_.OwningProcess -ErrorAction SilentlyContinue;" +
    "$n=if($p){$p.ProcessName}else{'?'};" +
    "$age=0;if($_.CreationTime -and $_.CreationTime -ne [datetime]::MinValue){$age=[int]((Get-Date)-$_.CreationTime).TotalSeconds};" +
    "\"$($_.OwningProcess)|$n|$($_.LocalAddress)|$($_.LocalPort)|$($_.RemoteAddress)|$($_.RemotePort)|$($_.State)|$age\"" +
    "}"
  let out = ps(script)
  let conns : Array[Conn] = []
  for line in split_lines(out) {
    let f : Array[StringView] = line.split("|").collect()
    if f.length() >= 8 {
      let c = {
        pid: to_i32(f[0].to_owned()),
        name: f[1].to_owned(),
        local_addr: f[2].to_owned(),
        local_port: to_i32(f[3].to_owned()),
        remote_addr: f[4].to_owned(),
        remote_port: to_i32(f[5].to_owned()),
        state: f[6].to_owned(),
        age_s: to_i32(f[7].to_owned()),
      }
      if !external_only || is_external(c.remote_addr) {
        conns.push(c)
      }
    }
  }
  conns
}

///|
/// PIDs that read the clipboard within the last `window_ms`, from the
/// `Microsoft-Windows-Kernel-Clipboard/Operational` event log (event 706).
///
/// Event 706 stores the caller PID in a structured property, so no parsing of
/// localized Chinese/English message text is needed. The log query is fast
/// (~80 ms) and reading it does not itself touch the clipboard.
pub async fn read_clipboard_readers(window_ms : Int32) -> Array[Int32] {
  let w = if window_ms < 1000 { 1000 } else { window_ms }
  let script = "$cut=(Get-Date).AddMilliseconds(-" +
    w.to_string() +
    ");" +
    "Get-WinEvent -FilterHashtable @{LogName='Microsoft-Windows-Kernel-Clipboard/Operational';Id=706;StartTime=$cut}" +
    " -ErrorAction SilentlyContinue | ForEach-Object { $_.Properties[0].Value }"
  let pids : Array[Int32] = []
  for line in split_lines(ps(script)) {
    let pid = to_i32(line)
    if pid > 0 && !pids.contains(pid) {
      pids.push(pid)
    }
  }
  pids
}

///|
/// Read cumulative sent/received bytes of every adapter.
pub async fn read_iface_stats() -> Array[IfaceStat] {
  let script = "Get-NetAdapterStatistics | ForEach-Object { \"$($_.Name)|$($_.SentBytes)|$($_.ReceivedBytes)\" }"
  let out = ps(script)
  let stats : Array[IfaceStat] = []
  for line in split_lines(out) {
    let f : Array[StringView] = line.split("|").collect()
    if f.length() >= 3 {
      stats.push({
        name: f[0].to_owned(),
        sent: to_i64(f[1].to_owned()),
        recv: to_i64(f[2].to_owned()),
      })
    }
  }
  stats
}

///|
fn total_sent(stats : Array[IfaceStat]) -> Int64 {
  let mut t = 0L
  for s in stats {
    t = t + s.sent
  }
  t
}

///|
fn total_recv(stats : Array[IfaceStat]) -> Int64 {
  let mut t = 0L
  for s in stats {
    t = t + s.recv
  }
  t
}

///|
/// Group connections by owning PID. `by_conns` selects the sort column.
pub fn aggregate(conns : Array[Conn], by_conns : Bool) -> Array[ProcRow] {
  let rows : Array[ProcRow] = []
  for c in conns {
    let mut idx = -1
    for i = 0; i < rows.length(); i = i + 1 {
      if rows[i].pid == c.pid {
        idx = i
      }
    }
    if idx < 0 {
      rows.push({
        pid: c.pid,
        name: c.name,
        conns: 0,
        established: 0,
        ports: [],
        remotes: [],
        age_s: c.age_s,
      })
      idx = rows.length() - 1
    }
    let row = rows[idx]
    row.conns = row.conns + 1
    if c.state == "Established" {
      row.established = row.established + 1
    }
    if c.age_s > row.age_s {
      row.age_s = c.age_s
    }
    if row.ports.length() < 4 && !row.ports.contains(c.local_port) {
      row.ports.push(c.local_port)
    }
    let ep = if c.remote_addr.contains(":") {
      "[" + c.remote_addr + "]:" + c.remote_port.to_string()
    } else {
      c.remote_addr + ":" + c.remote_port.to_string()
    }
    if row.remotes.length() < 3 && !row.remotes.contains(ep) {
      row.remotes.push(ep)
    }
  }
  rows.sort_by(fn(a, b) {
    if by_conns {
      if a.conns == b.conns {
        a.pid - b.pid
      } else {
        b.conns - a.conns
      }
    } else {
      a.pid - b.pid
    }
  })
  rows
}

///|
fn clip(s : String, w : Int32) -> String {
  if s.length() <= w {
    s
  } else {
    s[:w].to_owned()
  }
}

///|
fn pad(s : String, w : Int32) -> String {
  let t = clip(s, w)
  t + " ".repeat(w - t.length())
}

///|
fn fmt_rate(v : Int64) -> String {
  let x = if v < 0L { 0L } else { v }
  if x < 1024L {
    x.to_string() + " B/s"
  } else if x < 1_048_576L {
    (x / 1024L).to_string() + " KB/s"
  } else {
    (x / 1_048_576L).to_string() + " MB/s"
  }
}

///|
fn table_text(
  rows : Array[ProcRow],
  limit : Int32,
  top : Int32,
  selected : Int32,
  clip_pids : Array[Int32],
  blocked : Array[Int32],
) -> String {
  let mut out = " PID    PROCESS           CONNS  LOCAL PORTS       REMOTE ENDPOINT                                 AGE   CLIP  BLOCK\n" +
    "------  ----------------  -----  ----------------  ------------------------------------------  ----  ----  -----\n"
  let mut available = rows.length() - top
  if available < 0 {
    available = 0
  }
  let n = if available < limit { available } else { limit }
  for i = 0; i < n; i = i + 1 {
    let idx = top + i
    let r = rows[idx]
    let ports = r.ports.map(fn(p) { p.to_string() }).join(",")
    let remote = if r.remotes.length() == 0 { "-" } else { r.remotes[0] }
    let line = pad(r.pid.to_string(), 6) +
      "  " +
      pad(r.name, 16) +
      "  " +
      pad(r.conns.to_string(), 5) +
      "  " +
      pad(ports, 16) +
      "  " +
      pad(remote, 42) +
      "  " +
      r.age_s.to_string() +
      "s" +
      (if clip_pids.contains(r.pid) { "  CLIP" } else { "     " }) +
      (if blocked.contains(r.pid) { "  BLOCK" } else { "" })
    let clip_read = clip_pids.contains(r.pid)
    let is_blocked = blocked.contains(r.pid)
    if clip_read || is_blocked {
      // Red foreground marks a clipboard reader or a process connected to a
      // firewall-blocked endpoint. Reverse video still wins for selection.
      if idx == selected {
        out = out + "\u001b[31;7m" + line + "\u001b[0m\n"
      } else {
        out = out + "\u001b[31m" + line + "\u001b[0m\n"
      }
    } else if idx == selected {
      out = out + "\u001b[7m" + line + "\u001b[0m\n"
    } else {
      out = out + line + "\n"
    }
  }
  if n == 0 {
    out = out + "  (no outbound TCP connections)\n"
  }
  out
}

///|
/// Render one full-screen frame.
fn render(
  rows : Array[ProcRow],
  conn_count : Int32,
  tx : Int64,
  rx : Int64,
  ifaces : Int32,
  clock : String,
  scope : String,
  sort_name : String,
  status : String,
  prompt : Int32,
  kill_buf : String,
  top : Int32,
  selected : Int32,
  current_ip : String,
  current_v6 : String,
  rotate_on : Bool,
  v6_on : Bool,
  last_event : String,
  clip_count : Int32,
  tx_alert_bps : Int64,
  clip_pids : Array[Int32],
  blocked : Array[Int32],
) -> String {
  let mut out = "\u001b[2J\u001b[H\u001b[?25l"
  out = out +
    "ipflip netmon  |  " +
    clock +
    "  |  refresh 1s  |  scope=" +
    scope +
    "  |  sort=" +
    sort_name +
    "\n"
  let tx_text = if tx_alert_bps > 0L && tx >= tx_alert_bps {
    "\u001b[31m" + fmt_rate(tx) + "\u001b[0m"
  } else {
    fmt_rate(tx)
  }
  out = out +
    "TX " +
    tx_text +
    "   RX " +
    fmt_rate(rx) +
    "   adapters " +
    ifaces.to_string() +
    "   outbound TCP " +
    conn_count.to_string() +
    "   processes " +
    rows.length().to_string() +
    "\n"
  out = out +
    "   IPv4 " +
    (if current_ip == "" { "(none)" } else { current_ip }) +
    "   IPv6 " +
    (if current_v6 == "" { "(none)" } else { current_v6 }) +
    "   rotate=" +
    (if rotate_on { "on" } else { "off" }) +
    "   v6=" +
    (if v6_on { "on" } else { "off" }) +
    "\n"
  out = out +
    "   last change: " +
    (if last_event == "" { "(none yet)" } else { last_event }) +
    (if clip_count > 0 {
      "   \u001b[31mCLIP-READ+OUT " + clip_count.to_string() + "\u001b[0m"
    } else {
      ""
    }) +
    (if blocked.length() > 0 {
      "   \u001b[31mBLOCKED+OUT " + blocked.length().to_string() + "\u001b[0m"
    } else {
      ""
    }) +
    "\n"
  out = out +
    "----------------------------------------------------------------------------------------------------------------------------\n"
  out = out + table_text(rows, 18, top, selected, clip_pids, blocked)
  if prompt == 1 {
    out = out + "\nkill PID or #row: " + kill_buf + "_"
  } else if prompt == 2 {
    out = out + "\nkill PID " + kill_buf + "? [y/N] "
  } else {
    out = out + "\n" + status
  }
  out = out +
    "\n\nup/down select   k/F9 kill   p PID   s sort   a scope   r refresh   q quit\n"
  out
}

///|
/// Take the next queued key, if any.
fn take_key(keys : KeyState) -> Char? {
  if keys.pending == "" {
    return None
  }
  let cs = keys.pending.to_array()
  let sb = StringBuilder()
  for i = 1; i < cs.length(); i = i + 1 {
    sb.write_char(cs[i])
  }
  keys.pending = sb.to_string()
  Some(cs[0])
}

///|
/// Kill a PID with taskkill. System PIDs are refused.
async fn kill_pid(pid : Int32) -> String {
  if pid <= 4 {
    return "refusing to kill system PID " + pid.to_string()
  }
  let out = run_capture("taskkill", ["/PID", pid.to_string(), "/F"])
  if out.exit_code == 0 {
    "killed PID " + pid.to_string()
  } else {
    let msg = out.stderr.trim().to_owned()
    "kill failed: " +
    (if msg == "" { "access denied or no such process" } else { msg })
  }
}

///|
/// One PowerShell call for the two small header values, instead of three
/// separate calls through read_adapter plus another one for the clock.
async fn read_monitor_meta(iface : String) -> (String, String, String) {
  let q = ps_quote(iface)
  let script = "$c=Get-Date -Format 'HH:mm:ss';" +
    "$i=(Get-NetIPAddress -InterfaceAlias " +
    q +
    " -AddressFamily IPv4 -ErrorAction SilentlyContinue | Select-Object -First 1).IPAddress;" +
    "$v=(Get-NetIPAddress -InterfaceAlias " +
    q +
    " -AddressFamily IPv6 -ErrorAction SilentlyContinue | Where-Object {$_.IPAddress -notlike 'fe80*'}" +
    " | Sort-Object {if($_.PrefixOrigin -eq 'Manual'){0}else{1}} | Select-Object -First 1).IPAddress;" +
    "\"$c|$i|$v\""
  let lines = split_lines(ps(script))
  if lines.length() == 0 {
    return ("--", "", "")
  }
  let f : Array[StringView] = lines[0].split("|").collect()
  if f.length() >= 3 {
    (f[0].to_owned(), f[1].to_owned(), f[2].to_owned())
  } else if f.length() == 2 {
    (f[0].to_owned(), f[1].to_owned(), "")
  } else {
    (lines[0], "", "")
  }
}

///|
/// Enable ANSI escape processing on legacy Windows consoles so the selected
/// row is actually shown in reverse video instead of printing raw escape text.
async fn enable_vt() -> Unit {
  let script = "$sig='[DllImport(\"kernel32.dll\")] public static extern bool SetConsoleMode(IntPtr h,uint m);" +
    "[DllImport(\"kernel32.dll\")] public static extern bool GetConsoleMode(IntPtr h,ref uint m);" +
    "[DllImport(\"kernel32.dll\")] public static extern IntPtr GetStdHandle(int n);';" +
    "$t=Add-Type -MemberDefinition $sig -Name Vt -Namespace Ipflip -PassThru;" +
    "$h=$t::GetStdHandle(-11);$m=[uint32]0;" +
    "if($t::GetConsoleMode($h,[ref]$m)){[void]$t::SetConsoleMode($h,($m -bor 0x4))}"
  let _ = ps(script)
}

///|
/// Interactive htop-style monitor. Arrows select a row; `k`/`F9` kills it.
pub async fn run_monitor(
  refresh_ms : Int32,
  external_only : Bool,
  rotate_cfg : Config?,
  iface : String,
  clip_alert : Bool,
  clip_window_ms : Int32,
  tx_alert_bps : Int64,
  blocked_endpoints : Array[RemoteEndpoint],
) -> Unit {
  let rotate_on = rotate_cfg is Some(_)
  let v6_on = match rotate_cfg {
    Some(c) => c.v6_enabled
    None => false
  }
  log_ctrl.quiet = rotate_on
  if rotate_on {
    log("monitor: rotation worker started")
  }
  enable_vt()
  @async.with_task_group() <| group => {
    match rotate_cfg {
      Some(rcfg) => group.spawn_bg() <| () => { run_loop(rcfg) }
      None => ()
    }
    let keys = KeyState::{ pending: "", }
    let expr = "while($true){try{if([Console]::KeyAvailable){" +
      "$k=[Console]::ReadKey($true);" +
      "$c=$k.KeyChar;" +
      "switch([int]$k.Key){" +
      "38{$c=[char]'U'}40{$c=[char]'D'}36{$c=[char]'H'}35{$c=[char]'E'}120{$c=[char]'F'}}" +
      "if($c -ne [char]0){[Console]::Out.Write($c);[Console]::Out.Flush()}" +
      "}else{Start-Sleep -Milliseconds 40}}catch{break}}"
    group.spawn_bg() <| () => {
      let child = @process.spawn(
        group,
        "powershell",
        ["-NoProfile", "-Command", expr],
        stdout=Collect,
        stderr=Collect,
      )
      defer child.stdout.close()
      defer child.stderr.close()
      while child.stdout.text.read() is Some(s) {
        keys.pending = keys.pending + s
      }
    }
    let mut prev = read_iface_stats()
    let mut prev_t = @async.now()
    let mut tx = 0L
    let mut rx = 0L
    let mut scope_external = external_only
    let mut by_conns = true
    let mut selected = 0
    let mut top = 0
    let mut prompt = 0
    let mut kill_buf = ""
    let mut status = "up/down to select, k or F9 to kill"
    let mut running = true
    while running {
      let conns = collect_conns(scope_external)
      let rows = aggregate(conns, by_conns)
      let blocked = blocked_pids(conns, blocked_endpoints)
      let max_row = rows.length() - 1
      if max_row < 0 {
        selected = 0
        top = 0
      } else {
        if selected > max_row {
          selected = max_row
        }
        if selected < 0 {
          selected = 0
        }
        if selected < top {
          top = selected
        }
        if selected >= top + 18 {
          top = selected - 17
        }
      }
      let now = @async.now()
      let stats = read_iface_stats()
      let dt = now - prev_t
      if dt > 0L {
        tx = (total_sent(stats) - total_sent(prev)) * 1000L / dt
        rx = (total_recv(stats) - total_recv(prev)) * 1000L / dt
      }
      prev = stats
      prev_t = now
      let (clock, current_ip, current_v6) = read_monitor_meta(iface)
      let clip_pids = if clip_alert {
        read_clipboard_readers(clip_window_ms)
      } else {
        []
      }
      // Only count readers that actually have outbound links: those are the
      // rows rendered in red. Plain clipboard reads (local copy/paste) stay
      // out of the alert count.
      let mut clip_count = 0
      for r in rows {
        if clip_pids.contains(r.pid) {
          clip_count = clip_count + 1
        }
      }
      let scope = if scope_external { "external" } else { "all" }
      let sort_name = if by_conns { "conns" } else { "pid" }
      println(
        render(
          rows,
          conns.length(),
          tx,
          rx,
          prev.length(),
          clock,
          scope,
          sort_name,
          status,
          prompt,
          kill_buf,
          top,
          selected,
          current_ip,
          current_v6,
          rotate_on,
          v6_on,
          status_slot.last_event,
          clip_count,
          tx_alert_bps,
          clip_pids,
          blocked,
        ),
      )
      let mut deadline = @async.now() + refresh_ms.to_int64()
      while @async.now() < deadline && running {
        match take_key(keys) {
          None => @async.sleep(25)
          Some(c) => {
            let code = c.to_int()
            if prompt == 0 {
              if code == 113 || code == 81 || code == 3 {
                running = false
              } else if code == 85 || code == 117 {
                if selected > 0 {
                  selected = selected - 1
                }
                deadline = @async.now()
              } else if code == 68 || code == 100 {
                if max_row >= 0 && selected < max_row {
                  selected = selected + 1
                }
                deadline = @async.now()
              } else if code == 72 || code == 104 {
                selected = 0
                deadline = @async.now()
              } else if code == 69 || code == 101 {
                if max_row >= 0 {
                  selected = max_row
                }
                deadline = @async.now()
              } else if code == 107 || code == 75 || code == 70 || code == 102 {
                if rows.length() > 0 {
                  kill_buf = rows[selected].pid.to_string()
                  prompt = 2
                } else {
                  status = "no row to kill"
                }
                deadline = @async.now()
              } else if code == 112 || code == 80 {
                prompt = 1
                kill_buf = ""
                deadline = @async.now()
              } else if code == 115 || code == 83 {
                by_conns = !by_conns
                selected = 0
                top = 0
                deadline = @async.now()
              } else if code == 97 || code == 65 {
                scope_external = !scope_external
                selected = 0
                top = 0
                deadline = @async.now()
              } else if code == 114 || code == 82 {
                deadline = @async.now()
              }
            } else if prompt == 1 {
              if code == 13 || code == 10 {
                let buf = kill_buf.trim().to_owned()
                let pid = if buf.has_prefix("#") {
                  let idx = to_i32(buf[1:].to_owned())
                  if idx >= 1 && idx <= rows.length() {
                    rows[idx - 1].pid
                  } else {
                    0
                  }
                } else {
                  to_i32(buf)
                }
                if pid > 0 {
                  prompt = 2
                  deadline = @async.now()
                } else {
                  status = "invalid PID or row number"
                  prompt = 0
                  kill_buf = ""
                  deadline = @async.now()
                }
              } else if code == 27 {
                prompt = 0
                kill_buf = ""
                deadline = @async.now()
              } else if code == 8 || code == 127 {
                if kill_buf.length() > 0 {
                  kill_buf = kill_buf[:kill_buf.length() - 1].to_owned()
                }
                deadline = @async.now()
              } else if (code >= 48 && code <= 57) || code == 35 {
                let sb = StringBuilder()
                sb.write_string(kill_buf)
                sb.write_char(c)
                kill_buf = sb.to_string()
                deadline = @async.now()
              }
            } else if code == 121 || code == 89 {
              status = kill_pid(to_i32(kill_buf))
              prompt = 0
              kill_buf = ""
              deadline = @async.now()
            } else if code == 110 || code == 78 || code == 27 || code == 13 {
              status = "kill cancelled"
              prompt = 0
              kill_buf = ""
              deadline = @async.now()
            }
          }
        }
      }
    }
  }
  println("\u001b[?25h\u001b[2J\u001b[H")
  log_ctrl.quiet = false
}

///|
/// One-shot snapshot for scripting and for verifying the data collection.
pub async fn run_monitor_once(
  external_only : Bool,
  clip_alert : Bool,
  clip_window_ms : Int32,
  tx_alert_bps : Int64,
  blocked_endpoints : Array[RemoteEndpoint],
) -> Unit {
  let conns = collect_conns(external_only)
  let rows = aggregate(conns, true)
  let blocked = blocked_pids(conns, blocked_endpoints)
  let before = read_iface_stats()
  let t0 = @async.now()
  @async.sleep(500)
  let after = read_iface_stats()
  let dt = @async.now() - t0
  let tx = if dt > 0L {
    (total_sent(after) - total_sent(before)) * 1000L / dt
  } else {
    0L
  }
  let rx = if dt > 0L {
    (total_recv(after) - total_recv(before)) * 1000L / dt
  } else {
    0L
  }
  let clip_pids = if clip_alert {
    read_clipboard_readers(clip_window_ms)
  } else {
    []
  }
  let mut clip_count = 0
  for r in rows {
    if clip_pids.contains(r.pid) {
      clip_count = clip_count + 1
    }
  }
  let scope = if external_only { "external" } else { "all" }
  let tx_text = if tx_alert_bps > 0L && tx >= tx_alert_bps {
    "\u001b[31m" + fmt_rate(tx) + "\u001b[0m"
  } else {
    fmt_rate(tx)
  }
  println("ipflip netmon - one-shot outbound snapshot")
  println(
    "scope=" +
    scope +
    "  TX=" +
    tx_text +
    "  RX=" +
    fmt_rate(rx) +
    "  TCP=" +
    conns.length().to_string() +
    "  processes=" +
    rows.length().to_string(),
  )
  if clip_alert {
    println(
      "clipboard-readers(last " +
      clip_window_ms.to_string() +
      "ms) with outbound links=" +
      clip_count.to_string() +
      "  (red rows in table)",
    )
  }
  if blocked.length() > 0 {
    println(
      "blocked-endpoint processes=" +
      blocked.length().to_string() +
      "  (red rows in table)",
    )
  }
  println("")
  println(table_text(rows, 50, 0, -1, clip_pids, blocked))
}
