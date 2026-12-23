use serde::{Deserialize, Serialize};
use serde_json::Value;
use tokio::runtime::Handle;

use crate::config::{self, Connection, Engine, Mode, SslMode};
use crate::db;
use crate::state::AppState;

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct Overview {
    connections: Vec<Connection>,
    url: String,
    token: String,
    server_error: Option<String>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct ConnectionInput {
    id: Option<String>,
    name: String,
    engine: Engine,
    host: String,
    port: u16,
    database: String,
    user: String,
    ssl: SslMode,
    mode: Mode,
}

impl ConnectionInput {
    fn into_connection(self) -> Connection {
        Connection {
            id: self
                .id
                .filter(|s| !s.is_empty())
                .unwrap_or_else(|| uuid::Uuid::new_v4().to_string()),
            name: self.name.trim().to_string(),
            engine: self.engine,
            host: self.host.trim().to_string(),
            port: self.port,
            database: self.database.trim().to_string(),
            user: self.user.trim().to_string(),
            ssl: self.ssl,
            mode: self.mode,
            has_password: None,
        }
    }
}

#[derive(Deserialize)]
struct SaveArgs {
    input: ConnectionInput,
    password: Option<String>,
}

#[derive(Deserialize)]
struct IdArgs {
    id: String,
}

#[derive(Deserialize)]
struct ModeArgs {
    id: String,
    mode: Mode,
}

#[derive(Deserialize)]
struct DecideArgs {
    id: String,
    approve: bool,
}

fn overview(state: &AppState) -> Overview {
    let cfg = state.config.read().unwrap();
    Overview {
        connections: cfg.connections.clone(),
        url: format!("http://127.0.0.1:{}/mcp", cfg.port),
        token: state.token.read().unwrap().clone(),
        server_error: state.server_error.read().unwrap().clone(),
    }
}

fn save_connection(state: &AppState, args: SaveArgs) -> Result<Connection, String> {
    let mut conn = args.input.into_connection();
    if conn.name.is_empty() {
        return Err("Give the database a name.".into());
    }
    {
        let cfg = state.config.read().unwrap();
        if cfg
            .connections
            .iter()
            .any(|c| c.id != conn.id && c.name.to_lowercase() == conn.name.to_lowercase())
        {
            return Err(format!("A database named '{}' already exists.", conn.name));
        }
    }
    let previous = state
        .config
        .read()
        .unwrap()
        .connections
        .iter()
        .find(|c| c.id == conn.id)
        .and_then(|c| c.has_password);
    conn.has_password = previous;
    if let Some(p) = args.password.filter(|p| !p.is_empty()) {
        config::set_password(&conn.id, &p)?;
        conn.has_password = Some(true);
    }
    {
        let mut cfg = state.config.write().unwrap();
        match cfg.connections.iter_mut().find(|c| c.id == conn.id) {
            Some(existing) => *existing = conn.clone(),
            None => cfg.connections.push(conn.clone()),
        }
    }
    state.drop_pool(&conn.id);
    state.save_config()?;
    Ok(conn)
}

fn delete_connection(state: &AppState, id: &str) -> Result<(), String> {
    state
        .config
        .write()
        .unwrap()
        .connections
        .retain(|c| c.id != id);
    config::delete_password(id);
    state.drop_pool(id);
    state.save_config()
}

fn set_mode(state: &AppState, id: &str, mode: Mode) -> Result<(), String> {
    {
        let mut cfg = state.config.write().unwrap();
        let c = cfg
            .connections
            .iter_mut()
            .find(|c| c.id == id)
            .ok_or("Database not found")?;
        c.mode = mode;
    }
    state.save_config()
}

async fn test_connection(state: &AppState, args: SaveArgs) -> Result<String, String> {
    let conn = args.input.into_connection();
    let password = match args.password.filter(|p| !p.is_empty()) {
        Some(p) => Some(p),
        None => state.password_for(&conn.id)?,
    };
    db::test_connection(&conn, password).await
}

fn parse<T: for<'de> Deserialize<'de>>(args: Value) -> Result<T, String> {
    serde_json::from_value(args).map_err(|e| format!("Bad arguments: {e}"))
}

fn to_value<T: Serialize>(v: T) -> Result<Value, String> {
    serde_json::to_value(v).map_err(|e| e.to_string())
}

pub fn dispatch(state: &AppState, rt: &Handle, method: &str, args: Value) -> Result<Value, String> {
    match method {
        "overview" => to_value(overview(state)),
        "save_connection" => to_value(save_connection(state, parse(args)?)?),
        "delete_connection" => {
            let a: IdArgs = parse(args)?;
            to_value(delete_connection(state, &a.id)?)
        }
        "set_mode" => {
            let a: ModeArgs = parse(args)?;
            to_value(set_mode(state, &a.id, a.mode)?)
        }
        "test_connection" => {
            let a: SaveArgs = parse(args)?;
            to_value(rt.block_on(test_connection(state, a))?)
        }
        "list_pending" => to_value(state.pending_list()),
        "decide" => {
            let a: DecideArgs = parse(args)?;
            to_value(state.decide(&a.id, a.approve)?)
        }
        "get_logs" => to_value(state.logs()),
        "clear_logs" => {
            state.clear_logs();
            to_value(())
        }
        "rotate_token" => {
            let t = config::rotate_token(&state.token_path)?;
            *state.token.write().unwrap() = t.clone();
            to_value(t)
        }
        _ => Err(format!("Unknown method {method}")),
    }
}
