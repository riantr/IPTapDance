///|
/// Thin wrapper around `moonbitlang/core/async/process`.
///
/// All external interaction of this tool goes through `netsh`, `arp` and
/// `ping`, so a small, well-typed helper keeps the rest of the code free of
/// process plumbing.

///|
/// Result of running one external command.
pub(all) struct CmdOutput {
  exit_code : Int32
  stdout : String
  stderr : String
}

///|
/// Decode command output without ever raising.
///
/// Windows tools emit text in the legacy OEM code page (GBK on a Chinese
/// system), which is not valid UTF-8, so `stdout_text()` would raise and the
/// output would be silently lost. Everything this tool parses — IPv4
/// addresses, MAC addresses and the `TTL=` marker — is pure ASCII, and in GBK
/// every byte of a multi-byte character is >= 0x80. Mapping those bytes to `?`
/// therefore preserves every token we care about while staying locale-agnostic.
pub fn ascii_decode(b : Bytes) -> String {
  let sb = StringBuilder()
  for i = 0; i < b.length(); i = i + 1 {
    let byte = b[i]
    if byte == b'\n' || byte == b'\r' || byte == b'\t' {
      sb.write_char(byte.to_int().unsafe_to_char())
    } else if byte >= b'\x20' && byte < b'\x80' {
      sb.write_char(byte.to_int().unsafe_to_char())
    } else {
      sb.write_char('?')
    }
  }
  sb.to_string()
}

///|
/// Run `program` with `args`, capture both streams and never raise on a
/// non-zero exit status: callers decide what an exit code means.
pub async fn run_capture(program : String, args : Array[String]) -> CmdOutput {
  let r = @process.run(
    program,
    args,
    stdout=@process.Collect,
    stderr=@process.Collect,
    accepted_exit_code=fn(_code) { true },
  )
  {
    exit_code: r.exit_code,
    stdout: ascii_decode(r.stdout_binary()),
    stderr: ascii_decode(r.stderr_binary()),
  }
}

///|
/// Escape a value for use inside a PowerShell single-quoted string.
pub fn ps_quote(s : String) -> String {
  "'" + s.split("'").map(fn(p) { p.to_owned() }).join("''") + "'"
}

///|
/// Run a PowerShell snippet and return its trimmed stdout.
///
/// Used for reading adapter state: `Get-NetIPAddress` / `Get-NetRoute` expose
/// stable, locale-independent property names and print pure ASCII, so parsing
/// never depends on the system language.
pub async fn ps(script : String) -> String {
  let out = run_capture("powershell", [
    "-NoProfile", "-NonInteractive", "-Command", script,
  ])
  out.stdout.trim().to_owned()
}

///|
/// True when the current process holds administrator rights, which `netsh
/// interface ip set address` requires.
pub async fn is_admin() -> Bool {
  // `net session` also requires the LanmanServer service, which is disabled on
  // many workstations, so its exit status is not a reliable elevation test.
  // Ask Windows directly for the current token's administrator membership.
  let out = ps(
    "([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)",
  )
  out == "True"
}

///|
/// Split arbitrary text into whitespace-separated tokens.
pub fn tokenize(s : String) -> Array[String] {
  let out : Array[String] = []
  let sb = StringBuilder()
  for c in s {
    if c == ' ' || c == '\t' || c == '\r' || c == '\n' {
      if sb.to_string() != "" {
        out.push(sb.to_string())
        sb.reset()
      }
    } else {
      sb.write_char(c)
    }
  }
  if sb.to_string() != "" {
    out.push(sb.to_string())
  }
  out
}

///|
/// Split text into lines, tolerating both LF and CRLF endings.
pub fn split_lines(s : String) -> Array[String] {
  let out : Array[String] = []
  for part in s.split("\n") {
    out.push(part.trim().to_owned())
  }
  out
}
