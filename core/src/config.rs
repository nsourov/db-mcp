use std::path::{Path, PathBuf};

use serde::{Deserialize, Serialize};

const KEYCHAIN_SERVICE: &str = "com.narahman.dbmcp";
const TOKEN_ACCOUNT: &str = "mcp-token";

#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "lowercase")]
pub enum Engine {
    Postgres,
    Mysql,
}

impl Engine {
    pub fn label(&self) -> &'static str {
        match self {
            Engine::Postgres => "PostgreSQL",
            Engine::Mysql => "MySQL",
        }
    }
}

#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "lowercase")]
pub enum Mode {
    Read,
    Ask,
    Allow,
}

#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq, Default)]
#[serde(rename_all = "lowercase")]
pub enum SslMode {
    Disable,
    #[default]
    Prefer,
    Require,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Connection {
    pub id: String,
    pub name: String,
    pub engine: Engine,
    pub host: String,
    pub port: u16,
    pub database: String,
    pub user: String,
    #[serde(default)]
    pub ssl: SslMode,
    pub mode: Mode,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub has_password: Option<bool>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Config {
    #[serde(default = "default_port")]
    pub port: u16,
    #[serde(default)]
    pub connections: Vec<Connection>,
}

fn default_port() -> u16 {
    7420
}

impl Default for Config {
    fn default() -> Self {
        Self {
            port: default_port(),
            connections: vec![],
        }
    }
}

impl Config {
    pub fn load(path: &PathBuf) -> Self {
        std::fs::read_to_string(path)
            .ok()
            .and_then(|s| serde_json::from_str(&s).ok())
            .unwrap_or_default()
    }

    pub fn save(&self, path: &PathBuf) -> Result<(), String> {
        if let Some(dir) = path.parent() {
            std::fs::create_dir_all(dir).map_err(|e| e.to_string())?;
        }
        let json = serde_json::to_string_pretty(self).map_err(|e| e.to_string())?;
        std::fs::write(path, json).map_err(|e| e.to_string())?;
        make_private(path);
        Ok(())
    }

    pub fn find_by_name(&self, name: &str) -> Option<&Connection> {
        let wanted = name.trim().to_lowercase();
        self.connections
            .iter()
            .find(|c| c.name.to_lowercase() == wanted || c.id == name)
    }
}

pub fn make_private(path: &Path) {
    use std::os::unix::fs::PermissionsExt;
    let mode = if path.is_dir() { 0o700 } else { 0o600 };
    let _ = std::fs::set_permissions(path, std::fs::Permissions::from_mode(mode));
}

fn entry(account: &str) -> Result<keyring::Entry, String> {
    keyring::Entry::new(KEYCHAIN_SERVICE, account).map_err(|e| format!("Keychain error: {e}"))
}

pub fn set_password(conn_id: &str, password: &str) -> Result<(), String> {
    entry(&format!("db-{conn_id}"))?
        .set_password(password)
        .map_err(|e| format!("Could not save password to keychain: {e}"))
}

pub fn get_password(conn_id: &str) -> Result<Option<String>, String> {
    match entry(&format!("db-{conn_id}"))?.get_password() {
        Ok(p) => Ok(Some(p)),
        Err(keyring::Error::NoEntry) => Ok(None),
        Err(e) => Err(format!("Could not read password from keychain: {e}")),
    }
}

pub fn delete_password(conn_id: &str) {
    if let Ok(e) = entry(&format!("db-{conn_id}")) {
        let _ = e.delete_credential();
    }
}

pub fn load_or_create_token(path: &Path) -> Result<String, String> {
    if let Ok(t) = std::fs::read_to_string(path) {
        let t = t.trim().to_string();
        if !t.is_empty() {
            return Ok(t);
        }
    }
    let t = entry(TOKEN_ACCOUNT)
        .ok()
        .and_then(|e| e.get_password().ok())
        .unwrap_or_else(new_token);
    write_token(path, &t)?;
    Ok(t)
}

pub fn rotate_token(path: &Path) -> Result<String, String> {
    let t = new_token();
    write_token(path, &t)?;
    Ok(t)
}

fn write_token(path: &Path, token: &str) -> Result<(), String> {
    use std::io::Write;
    use std::os::unix::fs::OpenOptionsExt;
    let mut f = std::fs::OpenOptions::new()
        .write(true)
        .create(true)
        .truncate(true)
        .mode(0o600)
        .open(path)
        .map_err(|e| format!("Could not save token: {e}"))?;
    f.write_all(token.as_bytes())
        .map_err(|e| format!("Could not save token: {e}"))
}

fn new_token() -> String {
    format!(
        "dbm_{}{}",
        uuid::Uuid::new_v4().simple(),
        uuid::Uuid::new_v4().simple()
    )
}
