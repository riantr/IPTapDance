///|
/// Logging that writes to the console and to a rolling file, so a long
/// unattended run leaves an audit trail of every address change.

///|
/// Console output can be muted while a full-screen UI (the monitor) owns the
/// terminal. File logging always stays on.
pub(all) struct LogCtrl {
  mut quiet : Bool
}

///|
pub let log_ctrl : LogCtrl = { quiet: false, }

///|
/// Last rotation event, shared with the monitor so it can surface address
/// changes on screen while console logging is muted.
pub(all) struct StatusSlot {
  mut last_event : String
}

///|
pub let status_slot : StatusSlot = { last_event: "", }

///|
let log_path : String = "ipflip.log"

///|
/// Render a wall-clock timestamp for a log line.
///
/// `Get-Date` is used rather than `%DATE% %TIME%`: the latter is rendered in the
/// system locale (and therefore garbled under a non-UTF-8 code page), while an
/// explicit format string is always plain ASCII.
async fn timestamp() -> String {
  let t = ps("Get-Date -Format 'yyyy-MM-dd HH:mm:ss'")
  if t == "" {
    "--"
  } else {
    t
  }
}

///|
/// Write one line to both stdout and the log file.
pub async fn log(msg : String) -> Unit {
  let line = "[" + timestamp() + "] " + msg
  if !log_ctrl.quiet {
    println(line)
  }
  @fs.write_text(log_path, line + "\r\n", append=true) catch {
    // Logging must never break the rotation loop.
    _ => ()
  }
}
