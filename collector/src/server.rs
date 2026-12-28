//! Serial, authenticated loopback receiver for the same completed-call events.
//! Bind before opening SQLite. Live mode requires a colocated installation.
use super::{ingest, prices, Prices, MAX_BODY, SCHEMA};
use rusqlite::Connection;
use serde_json::{json, Value};
use std::{
    fs,
    io::{self, Read, Write},
    net::{TcpListener, TcpStream},
    path::{Path, PathBuf},
    time::{Duration, Instant, SystemTime, UNIX_EPOCH},
};
use subtle::ConstantTimeEq;

fn now() -> f64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_secs_f64()
}

/// The JSON in a file, or `None` when it is missing or damaged.
fn read_json(path: &Path) -> Option<Value> {
    serde_json::from_slice(&fs::read(path).ok()?).ok()
}

/// Reads more of a request into `buf`, which must have room. A client that ends
/// early or takes over five seconds sent a bad request.
fn read_more(stream: &mut TcpStream, buf: &mut [u8], start: Instant) -> Result<usize, u16> {
    if start.elapsed().as_secs() >= 5 {
        return Err(400);
    }
    match stream.read(buf) {
        Ok(n) if n > 0 => Ok(n),
        _ => Err(400),
    }
}

fn receive(stream: &mut TcpStream, auth: &[u8]) -> Result<Value, u16> {
    let mut buf = [0; 16384];
    let mut used = 0usize;
    let mut headers = [httparse::EMPTY_HEADER; 64];
    let mut req = httparse::Request::new(&mut headers);
    let start = Instant::now();
    let offset = loop {
        if used == buf.len() {
            return Err(400);
        }
        let n = read_more(stream, &mut buf[used..], start)?;
        let begin = used.saturating_sub(3);
        used += n;
        if buf[begin..used].windows(4).any(|s| s == b"\r\n\r\n") {
            break used;
        }
    };
    let httparse::Status::Complete(offset) = req.parse(&buf[..offset]).map_err(|_| 400u16)? else {
        return Err(400);
    };
    if req.method == Some("GET") && req.path == Some("/health") {
        // Reachability only. Do not update lastBatchAt or create fake rows.
        return Err(204);
    }
    if req.method != Some("POST") {
        return Err(501);
    }
    if req.path != Some("/v1/logs") {
        return Err(404);
    }
    let get = |name: &str| -> Result<Option<&[u8]>, u16> {
        let mut matches = req
            .headers
            .iter()
            .filter(|h| h.name.eq_ignore_ascii_case(name));
        let first = matches.next().map(|h| h.value);
        if matches.next().is_some() {
            return Err(400);
        }
        Ok(first)
    };
    if !bool::from(get("Authorization")?.unwrap_or_default().ct_eq(auth)) {
        return Err(401);
    }
    if get("Transfer-Encoding")?.is_some() {
        return Err(413);
    }
    if get("Content-Encoding")?.unwrap_or(b"identity") != b"identity" {
        return Err(415);
    }
    let length = get("Content-Length")?
        .and_then(|v| std::str::from_utf8(v).ok())
        .and_then(|s| s.parse::<usize>().ok())
        .filter(|n| (1..=MAX_BODY).contains(n))
        .ok_or(413u16)?;
    if let Some(expect) = get("Expect")? {
        if !expect.eq_ignore_ascii_case(b"100-continue") {
            return Err(417);
        }
        stream
            .write_all(b"HTTP/1.1 100 Continue\r\n\r\n")
            .map_err(|_| 400u16)?;
    }
    let mut data = vec![0; length];
    let n = (used - offset).min(length);
    data[..n].copy_from_slice(&buf[offset..offset + n]);
    let mut filled = n;
    while filled < length {
        filled += read_more(stream, &mut data[filled..], start)?;
    }
    serde_json::from_slice::<Value>(&data)
        .ok()
        .filter(Value::is_object)
        .ok_or(400)
}

struct Receiver {
    db: Connection,
    status: Value,
    directory: PathBuf,
    catalog: PathBuf,
    stamp: Option<SystemTime>,
    rates: Prices,
}

impl Receiver {
    fn save(&self) -> io::Result<()> {
        let tmp = self.directory.join("collector-status.tmp");
        fs::write(&tmp, self.status.to_string())?;
        fs::rename(tmp, self.directory.join("collector-status.json"))
    }
    fn store(&mut self, data: Value) -> Result<(), u16> {
        let stamp = fs::metadata(&self.catalog).and_then(|m| m.modified()).ok();
        if stamp != self.stamp {
            self.stamp = stamp;
            self.rates = read_json(&self.catalog)
                .and_then(|v| prices(&v))
                .unwrap_or_default();
        }
        let accepted = ingest(&mut self.db, &data, &self.rates).map_err(|_| 503u16)?;
        self.status["lastBatchAt"] = json!(now());
        self.status["accepted"] = json!(accepted);
        self.save().map_err(|_| 503u16)
    }
    fn maintain(&self) {
        let _ = self.db.execute(
            "DELETE FROM usage_events WHERE timestamp <
              (SELECT MIN(?,MAX(timestamp)) FROM usage_events) - 400*86400",
            [now()],
        );
        let log = self.directory.join("collector-errors.log");
        if fs::metadata(&log).is_ok_and(|m| m.len() > 1024 * 1024)
            && fs::copy(&log, self.directory.join("collector-errors.log.1")).is_ok()
        {
            let _ = fs::OpenOptions::new().write(true).truncate(true).open(log);
        }
    }
}

pub fn serve(
    directory: &Path,
    port: u16,
    installed: bool,
) -> Result<(), Box<dyn std::error::Error>> {
    // Dedicated process. Restrict all files SQLite creates, including sidecars.
    unsafe {
        libc::umask(0o077);
    }
    let directory = directory.canonicalize()?;
    if installed {
        use std::os::unix::fs::MetadataExt;
        let meta = directory.metadata()?;
        if meta.uid() != unsafe { libc::geteuid() }
            || meta.mode() & 0o022 != 0
            || std::env::current_exe()?.canonicalize()? != directory.join("dash-island-collector")
            || !directory.join("usage-collector.py").is_file()
        {
            return Err("invalid collector installation".into());
        }
        for file in [
            "collector-token",
            "collector-status.json",
            "collector-status.tmp",
            "account-usage.sqlite",
            "account-usage.sqlite-shm",
            "account-usage.sqlite-wal",
            "collector-errors.log",
            "collector-errors.log.1",
        ] {
            if directory.join(file).is_symlink() {
                return Err("indirect collector file".into());
            }
        }
    } else if !directory.join(".isolated-replay").is_file() {
        return Err("expected an isolated replay directory".into());
    }
    let token = fs::read_to_string(directory.join("collector-token"))?;
    if token.trim().is_empty() {
        return Err("missing token".into());
    }
    let auth = format!("Bearer {}", token.trim());
    let listener = TcpListener::bind(("127.0.0.1", port))?;
    let db = Connection::open(directory.join("account-usage.sqlite"))?;
    db.pragma_update(None, "journal_mode", "WAL")?;
    db.busy_timeout(Duration::from_secs(3))?;
    db.execute_batch(SCHEMA)?;
    db.prepare("SELECT provider,identity,event_id,timestamp,model,input,output,cache_write,cache_read,dollars FROM usage_events LIMIT 0")?;
    let mut status = read_json(&directory.join("collector-status.json"))
        .filter(Value::is_object)
        .unwrap_or_else(|| json!({}));
    status["version"] = json!(5);
    status["engine"] = json!("rust");
    status["startedAt"] = json!(now());
    let mut sink = Receiver {
        db,
        status,
        catalog: directory
            .parent()
            .ok_or("missing parent")?
            .join("usage-prices.json"),
        directory,
        stamp: None,
        rates: Prices::new(),
    };
    sink.maintain();
    sink.save()?;
    if installed {
        let _ = fs::remove_file(sink.directory.join(".native-starting"));
    }
    let mut maintained = Instant::now();
    let timeout = Some(Duration::from_secs(5));
    for connection in listener.incoming() {
        let mut stream = match connection {
            Ok(stream) => stream,
            Err(e)
                if matches!(
                    e.kind(),
                    io::ErrorKind::Interrupted | io::ErrorKind::ConnectionAborted
                ) =>
            {
                continue
            }
            Err(e) => return Err(e.into()),
        };
        if stream.set_read_timeout(timeout).is_err() || stream.set_write_timeout(timeout).is_err() {
            continue;
        }
        if maintained.elapsed().as_secs() >= 3600 {
            sink.maintain();
            maintained = Instant::now();
        }
        let code = match receive(&mut stream, auth.as_bytes()).and_then(|data| sink.store(data)) {
            Ok(()) => 200,
            Err(code) => code,
        };
        if code == 204 {
            let _ = stream.write_all(b"HTTP/1.0 204 No Content\r\nConnection: close\r\n\r\n");
            continue;
        }
        let reason = if code == 200 { "OK" } else { "Error" };
        let _ = write!(stream,"HTTP/1.0 {code} {reason}\r\nConnection: close\r\nContent-Type: application/json\r\nContent-Length: 2\r\n\r\n{{}}");
    }
    Ok(())
}
