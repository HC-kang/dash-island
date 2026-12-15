//! Local OTLP/JSON collector. The replay path uses only a new database.
mod server;
use chrono::DateTime;
use rusqlite::{params, Connection, OptionalExtension};
use serde_json::Value;
use sha2::{Digest, Sha256};
use std::{
    collections::HashMap,
    env, fs,
    io::{self, BufRead, Read, Write},
    os::unix::fs::OpenOptionsExt,
};

const MAX_BODY: usize = 4 * 1024 * 1024;
const SCHEMA: &str = "
CREATE TABLE IF NOT EXISTS usage_events (
 provider TEXT NOT NULL, identity TEXT NOT NULL, event_id TEXT NOT NULL,
 timestamp REAL NOT NULL, model TEXT NOT NULL,
 input INTEGER NOT NULL, output INTEGER NOT NULL,
 cache_write INTEGER NOT NULL, cache_read INTEGER NOT NULL,
 dollars REAL, PRIMARY KEY(provider, identity, event_id)
);
CREATE INDEX IF NOT EXISTS usage_events_time ON usage_events(provider,timestamp);
CREATE TABLE IF NOT EXISTS claude_sessions (
 identity TEXT NOT NULL, event_id TEXT NOT NULL, digest BLOB NOT NULL,
 PRIMARY KEY(identity, event_id)
) WITHOUT ROWID;
CREATE INDEX IF NOT EXISTS claude_legacy_sequence ON usage_events(identity,lower(substr(event_id,1,36)),ltrim(substr(event_id,38),'0'))
WHERE provider='claude' AND substr(event_id,37,1)=':';
CREATE TRIGGER IF NOT EXISTS prune_claude_session AFTER DELETE ON usage_events
WHEN OLD.provider='claude' BEGIN
 DELETE FROM claude_sessions WHERE identity=OLD.identity AND event_id=OLD.event_id;
END;";

type Attributes<'a> = HashMap<&'a str, &'a Value>;
type Prices = HashMap<String, [f64; 4]>;

fn attributes(items: &Value) -> Attributes<'_> {
    let mut result = HashMap::new();
    for item in items.as_array().into_iter().flatten() {
        let Some(key) = item["key"].as_str() else {
            continue;
        };
        for kind in ["stringValue", "intValue", "doubleValue", "boolValue"] {
            if let Some(v) = item["value"].get(kind) {
                result.insert(key, v);
                break;
            }
        }
    }
    result
}

fn number(value: &Value) -> Option<f64> {
    value
        .as_f64()
        .or_else(|| value.as_str()?.parse().ok())
        .filter(|x| x.is_finite())
}

fn counter(value: &Value) -> Option<i64> {
    let x = number(value)?;
    (x.fract() == 0.0 && (0.0..=1e12).contains(&x)).then_some(x as i64)
}

fn prices(catalog: &Value) -> Option<Prices> {
    if catalog["schemaVersion"] != 1 {
        return None;
    }
    let mut prices = Prices::new();
    for (model, obj) in catalog["models"].as_object()? {
        let mut rates = [0.0; 4];
        for (i, key) in [
            "inputPerMillion",
            "outputPerMillion",
            "cacheCreationPerMillion",
            "cacheReadPerMillion",
        ]
        .iter()
        .enumerate()
        {
            rates[i] = number(&obj[*key]).filter(|v| (0.0..=100_000.0).contains(v))?;
        }
        prices.insert(model.clone(), rates);
    }
    Some(prices)
}

fn estimate(rates: &Prices, model: &str, tokens: [i64; 4]) -> Option<f64> {
    let rate = rates.get(model).or_else(|| {
        let (base, suffix) = model.rsplit_once('-')?;
        if suffix.len() != 8 || !suffix.bytes().all(|b| b.is_ascii_digit()) {
            return None;
        }
        rates.get(base)
    })?;
    // Match the compensated summation in Python 3.12+ even for very
    // different cache and output costs. Preserve all bits before division.
    let mut sum: f64 = 0.0;
    let mut compensation = 0.0;
    for (count, unit) in tokens.iter().zip(rate) {
        let term = *count as f64 * unit;
        let next = sum + term;
        compensation += if sum.abs() >= term.abs() {
            (sum - next) + term
        } else {
            (term - next) + sum
        };
        sum = next;
    }
    Some((sum + compensation) / 1e6)
}

// Match the UUID representation used by the dashboard. Never persist an
// arbitrary telemetry attribute. A bad session must not drop a valid call.
fn session_digest(id: &str) -> Option<[u8; 32]> {
    if id.len() != 36
        || !id.bytes().enumerate().all(|(i, b)| match i {
            8 | 13 | 18 | 23 => b == b'-',
            _ => b.is_ascii_hexdigit(),
        })
        || id == "00000000-0000-0000-0000-000000000000"
    {
        return None;
    }
    Some(Sha256::digest(format!("claude-session-v1:{}", id.to_ascii_lowercase())).into())
}

struct Event<'a> {
    session: Option<[u8; 32]>,
    legacy: Option<(String, String)>,
    provider: &'static str,
    owner: String,
    id: String,
    timestamp: f64,
    model: &'a str,
    tokens: [i64; 4],
    dollars: Option<f64>,
}

fn parse<'a>(record: &'a Value, common: &Attributes<'a>, rates: &Prices) -> Option<Event<'a>> {
    let local = attributes(&record["attributes"]);
    let get = |key: &str| local.get(key).or_else(|| common.get(key)).copied();
    let text = |key: &str| get(key)?.as_str().filter(|s| !s.is_empty());
    let optional = |key: &str| get(key).map_or(Some(0), counter);
    if text("dash_island.purpose") == Some("auth_refresh") {
        return None;
    }
    let name = text("event.name").or_else(|| record["body"]["stringValue"].as_str())?;
    let model = text("model").or_else(|| text("slug"))?;
    if model.chars().count() > 256 {
        return None;
    }
    let ns = match record.get("timeUnixNano") {
        None | Some(Value::Null) => 0,
        Some(Value::String(x)) => x.parse::<u64>().ok()?,
        Some(x) => x.as_u64()?,
    };
    let (timestamp, stamp) = if ns != 0 {
        (ns as f64 / 1e9, ns.to_string())
    } else {
        let iso = text("event.timestamp")?;
        (
            DateTime::parse_from_rfc3339(iso).ok()?.timestamp_micros() as f64 / 1e6,
            iso.to_owned(),
        )
    };
    let mut legacy = None;
    let (provider, account, org, id, tokens, dollars) = match name {
        "claude_code.api_request" | "api_request" => {
            let id = if let Some(id) = text("request_id").or_else(|| text("client_request_id")) {
                id.to_owned()
            } else {
                let session = text("session.id")?;
                let digest = session_digest(session)?;
                let raw = get("event.sequence")?;
                let seq = match raw.as_str() {
                    Some(s) if s.len() <= 20 && s.bytes().all(|b| b.is_ascii_digit()) => {
                        s.parse::<u64>().ok()?
                    }
                    _ => raw.as_u64()?,
                };
                legacy = Some((session.to_ascii_lowercase(), seq.to_string()));
                let hex: String = digest.iter().map(|b| format!("{b:02x}")).collect();
                format!("session-v4:{hex}:{seq}")
            };
            let org = match get("organization.id") {
                None => "",
                Some(v) => v.as_str()?,
            };
            (
                "claude",
                text("user.account_uuid")?,
                org,
                id,
                [
                    counter(get("input_tokens")?)?,
                    counter(get("output_tokens")?)?,
                    optional("cache_creation_tokens")?,
                    optional("cache_read_tokens")?,
                ],
                get("cost_usd").and_then(number),
            )
        }
        "codex.sse_event" if text("event.kind") == Some("response.completed") => {
            let read = optional("cached_token_count")?;
            let write = optional("cache_write_token_count")?;
            let input = counter(get("input_token_count")?)? - read - write;
            if input < 0 {
                return None;
            }
            let tokens = [input, counter(get("output_token_count")?)?, write, read];
            (
                "codex",
                text("user.account_id")?,
                "",
                format!("{}:{}", text("conversation.id")?, stamp),
                tokens,
                estimate(rates, model, tokens),
            )
        }
        _ => return None,
    };
    if timestamp <= 0.0
        || account.chars().count() > 512
        || org.chars().count() > 512
        || id.chars().count() > 1024
        || tokens == [0; 4]
    {
        return None;
    }
    let key = format!(
        "{}\0{}\0{}",
        provider,
        account.to_lowercase(),
        org.to_lowercase()
    );
    let owner = format!("{:x}", Sha256::digest(key));
    Some(Event {
        legacy,
        session: if provider == "claude" {
            text("session.id").and_then(session_digest)
        } else {
            None
        },
        provider,
        owner,
        id,
        timestamp,
        model,
        tokens,
        dollars: dollars.filter(|v| (0.0..=1e6).contains(v)),
    })
}

fn ingest(db: &mut Connection, payload: &Value, rates: &Prices) -> rusqlite::Result<usize> {
    let tx = db.transaction()?;
    let mut accepted = 0;
    {
        let mut stmt =
            tx.prepare_cached("INSERT OR IGNORE INTO usage_events (provider, identity, event_id, timestamp, model, input, output, cache_write, cache_read, dollars) VALUES (?,?,?,?,?,?,?,?,?,?)")?;
        let mut prior = tx.prepare_cached("SELECT event_id FROM usage_events WHERE provider='claude' AND substr(event_id,37,1)=':'
 AND identity=? AND lower(substr(event_id,1,36))=? AND ltrim(substr(event_id,38),'0')=ltrim(?,'0')
 AND length(event_id)>37 LIMIT 1")?;
        // Retried events can supply a missing link. A conflicting retry
        // permanently marks the link ambiguous (empty blob), never last-wins.
        let mut link = tx.prepare_cached(
            "INSERT INTO claude_sessions(identity,event_id,digest) VALUES (?,?,?)
ON CONFLICT(identity,event_id) DO UPDATE SET digest=X'' WHERE digest<>excluded.digest",
        )?;
        for resource in payload["resourceLogs"].as_array().into_iter().flatten() {
            let common = attributes(&resource["resource"]["attributes"]);
            for scope in resource["scopeLogs"].as_array().into_iter().flatten() {
                for record in scope["logRecords"].as_array().into_iter().flatten() {
                    let Some(mut row) = parse(record, &common, rates) else {
                        continue;
                    };
                    // Preserve a v3 event key on a retry, including mixed-case UUIDs.
                    if let Some((session, seq)) = &row.legacy {
                        if let Some(id) = prior
                            .query_row(params![row.owner, session, seq], |r| r.get(0))
                            .optional()?
                        {
                            row.id = id;
                        }
                    }
                    let [input, output, write, read] = row.tokens;
                    accepted += stmt.execute(params![
                        row.provider,
                        row.owner,
                        row.id,
                        row.timestamp,
                        row.model,
                        input,
                        output,
                        write,
                        read,
                        row.dollars
                    ])?;
                    if let Some(digest) = row.session {
                        link.execute(params![row.owner, row.id, digest.as_slice()])?;
                    }
                }
            }
        }
    }
    tx.commit()?;
    Ok(accepted)
}

fn main() -> Result<(), Box<dyn std::error::Error>> {
    let args: Vec<_> = env::args_os().collect();
    let installed = args.len() == 6 && args[5] == "--installed";
    if (installed || args.len() == 5) && args[1] == "--directory" && args[3] == "--port" {
        let port = args[4].to_str().ok_or("invalid port")?.parse()?;
        return server::serve(std::path::Path::new(&args[2]), port, installed);
    }
    if args.len() != 3 {
        return Err("usage: dash-island-collector NEW_DATABASE PRICE_FIXTURE".into());
    }
    let rates = prices(&serde_json::from_slice(&fs::read(&args[2])?)?).unwrap_or_default();
    fs::OpenOptions::new()
        .write(true)
        .create_new(true)
        .mode(0o600)
        .open(&args[1])?;
    let mut db = Connection::open(&args[1])?;
    db.pragma_update(None, "journal_mode", "WAL")?;
    db.execute_batch(SCHEMA)?;
    let mut input = io::stdin().lock();
    let mut line = Vec::new();
    let mut output = io::stdout().lock();
    writeln!(output, "ready")?;
    output.flush()?;
    loop {
        line.clear();
        let n = (&mut input)
            .take(MAX_BODY as u64 + 2)
            .read_until(b'\n', &mut line)?;
        if n == 0 {
            break;
        }
        if line.last() != Some(&b'\n') || n > MAX_BODY + 1 {
            return Err("invalid frame".into());
        }
        match serde_json::from_slice::<Value>(&line) {
            Ok(payload) if payload.is_object() => {
                writeln!(output, "{}", ingest(&mut db, &payload, &rates)?)?
            }
            _ => writeln!(output, "rejected")?,
        }
        output.flush()?;
    }
    Ok(())
}
