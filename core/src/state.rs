use std::collections::{HashMap, VecDeque};
use std::io::Write;
use std::path::PathBuf;
use std::sync::{Mutex, RwLock};

use serde::{Deserialize, Serialize};
use tokio::runtime::Handle;
use tokio::sync::oneshot;

use crate::config::{self, Config, Connection};
use crate::db::{self, DbPool, DryRun};

const MAX_LOG: usize = 500;

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct WriteRequest {
    pub id: String,
    pub agent: String,
    pub connection_id: String,
    pub connection_name: String,
    pub engine: String,
    pub sql: String,
    pub reason: String,
    pub dry_run: DryRun,
    pub created_at: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct LogEntry {
    pub time: String,
    pub agent: String,
    pub connection: String,
    pub tool: String,
    pub sql: String,
    pub status: String,
    pub result: String,
}

pub struct Pending {
    pub request: WriteRequest,
    pub responder: oneshot::Sender<bool>,
}

pub type Notify = Box<dyn Fn(&str) + Send + Sync>;

pub struct AppState {
    rt: Handle,
    notify: Notify,
    pub config_path: PathBuf,
    pub token_path: PathBuf,
    pub log_path: PathBuf,
    pub config: RwLock<Config>,
    pub token: RwLock<String>,
    pub server_error: RwLock<Option<String>>,
    pools: Mutex<HashMap<String, DbPool>>,
    passwords: Mutex<HashMap<String, Option<String>>>,
    pending: Mutex<HashMap<String, Pending>>,
    log: Mutex<VecDeque<LogEntry>>,
}

impl AppState {
    pub fn new(dir: PathBuf, rt: Handle, notify: Notify) -> Result<Self, String> {
        std::fs::create_dir_all(&dir).map_err(|e| e.to_string())?;
        let config_path = dir.join("config.json");
        let token_path = dir.join("token");
        let log_path = dir.join("activity.jsonl");
        for p in [&dir, &config_path, &log_path, &token_path] {
            if p.exists() {
                config::make_private(p);
            }
        }
        let config = Config::load(&config_path);
        let token = config::load_or_create_token(&token_path)?;
        let log = std::fs::read_to_string(&log_path)
            .unwrap_or_default()
            .lines()
            .filter_map(|l| serde_json::from_str::<LogEntry>(l).ok())
            .collect::<Vec<_>>();
        let start = log.len().saturating_sub(MAX_LOG);
        Ok(Self {
            rt,
            notify,
            config_path,
            token_path,
            log_path,
            config: RwLock::new(config),
            token: RwLock::new(token),
            server_error: RwLock::new(None),
            pools: Mutex::new(HashMap::new()),
            passwords: Mutex::new(HashMap::new()),
            pending: Mutex::new(HashMap::new()),
            log: Mutex::new(log[start..].iter().cloned().collect()),
        })
    }

    pub fn emit(&self, event: &str) {
        (self.notify)(event);
    }

    pub fn save_config(&self) -> Result<(), String> {
        self.config.read().unwrap().save(&self.config_path)
    }

    pub fn find_connection(&self, name: &str) -> Option<Connection> {
        self.config.read().unwrap().find_by_name(name).cloned()
    }

    pub fn pool_for(&self, conn: &Connection) -> Result<DbPool, String> {
        if let Some(p) = self.pools.lock().unwrap().get(&conn.id) {
            return Ok(p.clone());
        }
        let password = self.password_for(&conn.id)?;
        let has = password.is_some();
        if conn.has_password != Some(has) {
            {
                let mut cfg = self.config.write().unwrap();
                if let Some(c) = cfg.connections.iter_mut().find(|c| c.id == conn.id) {
                    c.has_password = Some(has);
                }
            }
            let _ = self.save_config();
            self.emit("server");
        }
        let pool = {
            let _guard = self.rt.enter();
            db::make_pool(conn, password)
        };
        self.pools
            .lock()
            .unwrap()
            .insert(conn.id.clone(), pool.clone());
        Ok(pool)
    }

    pub fn password_for(&self, conn_id: &str) -> Result<Option<String>, String> {
        if let Some(p) = self.passwords.lock().unwrap().get(conn_id) {
            return Ok(p.clone());
        }
        let p = config::get_password(conn_id)?;
        self.passwords
            .lock()
            .unwrap()
            .insert(conn_id.to_string(), p.clone());
        Ok(p)
    }

    pub fn drop_pool(&self, conn_id: &str) {
        self.passwords.lock().unwrap().remove(conn_id);
        if let Some(p) = self.pools.lock().unwrap().remove(conn_id) {
            self.rt.spawn(db::close(p));
        }
    }

    pub fn add_log(&self, entry: LogEntry) {
        use std::os::unix::fs::OpenOptionsExt;
        if let Ok(mut f) = std::fs::OpenOptions::new()
            .create(true)
            .append(true)
            .mode(0o600)
            .open(&self.log_path)
            && let Ok(line) = serde_json::to_string(&entry)
        {
            let _ = writeln!(f, "{line}");
        }
        {
            let mut log = self.log.lock().unwrap();
            log.push_back(entry);
            while log.len() > MAX_LOG {
                log.pop_front();
            }
        }
        self.emit("activity");
    }

    pub fn logs(&self) -> Vec<LogEntry> {
        self.log.lock().unwrap().iter().rev().cloned().collect()
    }

    pub fn clear_logs(&self) {
        self.log.lock().unwrap().clear();
        let _ = std::fs::write(&self.log_path, "");
        self.emit("activity");
    }

    pub fn add_pending(&self, request: WriteRequest) -> oneshot::Receiver<bool> {
        let (tx, rx) = oneshot::channel();
        self.pending.lock().unwrap().insert(
            request.id.clone(),
            Pending {
                request,
                responder: tx,
            },
        );
        self.emit("approvals");
        self.emit("attention");
        rx
    }

    pub fn remove_pending(&self, id: &str) {
        if self.pending.lock().unwrap().remove(id).is_some() {
            self.emit("approvals");
        }
    }

    pub fn decide(&self, id: &str, approve: bool) -> Result<(), String> {
        let p = self
            .pending
            .lock()
            .unwrap()
            .remove(id)
            .ok_or("This request is no longer waiting. The agent may have cancelled it.")?;
        let _ = p.responder.send(approve);
        self.emit("approvals");
        Ok(())
    }

    pub fn pending_list(&self) -> Vec<WriteRequest> {
        let mut v: Vec<WriteRequest> = self
            .pending
            .lock()
            .unwrap()
            .values()
            .map(|p| p.request.clone())
            .collect();
        v.sort_by(|a, b| a.created_at.cmp(&b.created_at));
        v
    }
}

pub fn now_string() -> String {
    chrono::Local::now().format("%Y-%m-%d %H:%M:%S").to_string()
}
