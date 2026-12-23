use std::sync::Arc;
use std::time::Duration;

use axum::extract::{Request, State};
use axum::http::StatusCode;
use axum::http::request::Parts;
use axum::middleware::Next;
use axum::response::{IntoResponse, Response};
use rmcp::handler::server::tool::Extension;
use rmcp::handler::server::{router::tool::ToolRouter, wrapper::Parameters};
use rmcp::model::{Implementation, ServerCapabilities, ServerConfig};
use rmcp::transport::streamable_http_server::{
    StreamableHttpServerConfig, StreamableHttpService, session::local::LocalSessionManager,
};
use rmcp::{Peer, RoleServer, ServerHandler, schemars, tool, tool_handler, tool_router};
use serde::Deserialize;
use serde_json::json;
use tokio_util::sync::CancellationToken;

use crate::config::{Connection, Mode};
use crate::db;
use crate::sqlcheck::{self, Kind};
use crate::state::{AppState, LogEntry, WriteRequest, now_string};

const APPROVAL_TIMEOUT: Duration = Duration::from_secs(600);

#[derive(Clone)]
pub struct DbServer {
    state: Arc<AppState>,
    tool_router: ToolRouter<Self>,
}

#[derive(Debug, Deserialize, schemars::JsonSchema)]
pub struct DatabaseArg {
    #[schemars(description = "Database name exactly as shown by list_databases")]
    pub database: String,
}

#[derive(Debug, Deserialize, schemars::JsonSchema)]
pub struct DescribeArgs {
    #[schemars(description = "Database name exactly as shown by list_databases")]
    pub database: String,
    #[schemars(description = "Table name, for example orders or etl.orders")]
    pub table: String,
    #[schemars(
        description = "Schema name. PostgreSQL defaults to public. MySQL defaults to the connected database."
    )]
    pub schema: Option<String>,
}

#[derive(Debug, Deserialize, schemars::JsonSchema)]
pub struct ReadArgs {
    #[schemars(description = "Database name exactly as shown by list_databases")]
    pub database: String,
    #[schemars(
        description = "One read-only SQL statement (SELECT, WITH, EXPLAIN, SHOW, DESCRIBE)"
    )]
    pub sql: String,
}

#[derive(Debug, Deserialize, schemars::JsonSchema)]
pub struct WriteArgs {
    #[schemars(description = "Database name exactly as shown by list_databases")]
    pub database: String,
    #[schemars(
        description = "One SQL statement that changes data or structure (INSERT, UPDATE, DELETE, CREATE, ALTER, ...)"
    )]
    pub sql: String,
    #[schemars(
        description = "Short plain-English reason for the change. The user sees this when approving."
    )]
    pub reason: String,
}

fn agent_name(peer: &Peer<RoleServer>, parts: &Parts) -> String {
    if let Some(name) = parts
        .headers
        .get("x-dbmcp-agent")
        .and_then(|v| v.to_str().ok())
        .map(str::trim)
        .filter(|n| !n.is_empty())
    {
        return name.chars().take(60).collect();
    }
    peer.peer_info()
        .map(|p| p.client_info.name.clone())
        .filter(|n| !n.is_empty())
        .unwrap_or_else(|| "Unknown agent".into())
}

impl DbServer {
    pub fn new(state: Arc<AppState>) -> Self {
        Self {
            state,
            tool_router: Self::tool_router(),
        }
    }

    fn connection(&self, name: &str) -> Result<Connection, String> {
        self.state.find_connection(name).ok_or_else(|| {
            let names: Vec<String> = self
                .state
                .config
                .read()
                .unwrap()
                .connections
                .iter()
                .map(|c| c.name.clone())
                .collect();
            format!(
                "No database named '{name}'. Available: {}",
                if names.is_empty() {
                    "none".into()
                } else {
                    names.join(", ")
                }
            )
        })
    }

    fn log(&self, agent: &str, conn: &str, tool: &str, sql: &str, status: &str, result: &str) {
        self.state.add_log(LogEntry {
            time: now_string(),
            agent: agent.into(),
            connection: conn.into(),
            tool: tool.into(),
            sql: sql.into(),
            status: status.into(),
            result: result.into(),
        });
    }

    async fn read_internal(
        &self,
        agent: &str,
        tool: &str,
        conn: &Connection,
        sql: String,
        log_sql: &str,
    ) -> Result<String, String> {
        let pool = self.state.pool_for(conn)?;
        match db::run_read(&pool, conn.engine, sql).await {
            Ok(res) => {
                let n = res.rows.len();
                self.log(agent, &conn.name, tool, log_sql, "ok", &format!("{n} rows"));
                Ok(json!({ "columns": res.columns, "rows": res.rows, "rowCount": n }).to_string())
            }
            Err(e) => {
                self.log(agent, &conn.name, tool, log_sql, "error", &e);
                Err(e)
            }
        }
    }
}

#[tool_router]
impl DbServer {
    #[tool(
        description = "List the databases you can use, with their type and what you are allowed to do on each."
    )]
    async fn list_databases(&self) -> String {
        let cfg = self.state.config.read().unwrap();
        let list: Vec<_> = cfg
            .connections
            .iter()
            .map(|c| {
                json!({
                    "name": c.name,
                    "type": c.engine.label(),
                    "database": c.database,
                    "access": match c.mode {
                        Mode::Read => "read only: writes are blocked",
                        Mode::Ask => "read freely; writes need the user's approval through request_write",
                        Mode::Allow => "read and write; writes through request_write run without asking",
                    }
                })
            })
            .collect();
        json!({ "databases": list }).to_string()
    }

    #[tool(description = "List tables and views in a database.")]
    async fn list_tables(
        &self,
        peer: Peer<RoleServer>,
        Extension(parts): Extension<Parts>,
        Parameters(args): Parameters<DatabaseArg>,
    ) -> Result<String, String> {
        let agent = agent_name(&peer, &parts);
        let conn = self.connection(&args.database)?;
        let sql = db::list_tables_sql(conn.engine);
        self.read_internal(&agent, "list_tables", &conn, sql, "list tables")
            .await
    }

    #[tool(
        description = "Show the columns of a table: name, type, nullable, default and primary key."
    )]
    async fn describe_table(
        &self,
        peer: Peer<RoleServer>,
        Extension(parts): Extension<Parts>,
        Parameters(args): Parameters<DescribeArgs>,
    ) -> Result<String, String> {
        let agent = agent_name(&peer, &parts);
        let conn = self.connection(&args.database)?;
        let sql = db::describe_table_sql(conn.engine, &args.table, args.schema.as_deref());
        let label = format!("describe {}", args.table);
        let pool = self.state.pool_for(&conn)?;
        match db::run_read(&pool, conn.engine, sql).await {
            Ok(res) if res.rows.is_empty() => {
                let (table, schema) = db::split_table_name(&args.table, args.schema.as_deref());
                let where_ = schema
                    .map(|s| format!(" in schema '{s}'"))
                    .unwrap_or_default();
                let msg = format!(
                    "No table named '{table}'{where_}. Use list_tables to see the exact names."
                );
                self.log(&agent, &conn.name, "describe_table", &label, "error", &msg);
                Err(msg)
            }
            Ok(res) => {
                let n = res.rows.len();
                self.log(
                    &agent,
                    &conn.name,
                    "describe_table",
                    &label,
                    "ok",
                    &format!("{n} columns"),
                );
                Ok(json!({ "columns": res.columns, "rows": res.rows, "rowCount": n }).to_string())
            }
            Err(e) => {
                self.log(&agent, &conn.name, "describe_table", &label, "error", &e);
                Err(e)
            }
        }
    }

    #[tool(
        description = "Run one read-only SQL statement and get the rows back as JSON. Runs inside a read-only transaction. For changes use request_write."
    )]
    async fn run_read_query(
        &self,
        peer: Peer<RoleServer>,
        Extension(parts): Extension<Parts>,
        Parameters(args): Parameters<ReadArgs>,
    ) -> Result<String, String> {
        let agent = agent_name(&peer, &parts);
        let conn = self.connection(&args.database)?;
        let checked = match sqlcheck::check(conn.engine, &args.sql) {
            Ok(c) => c,
            Err(e) => {
                self.log(
                    &agent,
                    &conn.name,
                    "run_read_query",
                    &args.sql,
                    "blocked",
                    &e,
                );
                return Err(e);
            }
        };
        if checked.kind != Kind::Read {
            let msg = "This statement changes data. Use request_write instead, so the user can review it.".to_string();
            self.log(
                &agent,
                &conn.name,
                "run_read_query",
                &args.sql,
                "blocked",
                &msg,
            );
            return Err(msg);
        }
        self.read_internal(&agent, "run_read_query", &conn, checked.sql, &args.sql)
            .await
    }

    #[tool(
        description = "Ask to run one SQL statement that changes data or structure. The app makes a dry run, shows the user the query and what will change, and waits for the user to approve or reject. This call can take minutes while the user decides. Do not retry while it is waiting."
    )]
    async fn request_write(
        &self,
        peer: Peer<RoleServer>,
        Extension(parts): Extension<Parts>,
        ct: CancellationToken,
        Parameters(args): Parameters<WriteArgs>,
    ) -> Result<String, String> {
        let agent = agent_name(&peer, &parts);
        let conn = self.connection(&args.database)?;
        let tool = "request_write";

        if conn.mode == Mode::Read {
            let msg = format!(
                "'{}' is read only. The user has blocked all writes on it.",
                conn.name
            );
            self.log(
                &agent,
                &conn.name,
                tool,
                &args.sql,
                "blocked",
                "Connection is read only",
            );
            return Err(msg);
        }

        let checked = match sqlcheck::check(conn.engine, &args.sql) {
            Ok(c) => c,
            Err(e) => {
                self.log(&agent, &conn.name, tool, &args.sql, "blocked", &e);
                return Err(e);
            }
        };
        if checked.kind == Kind::Read {
            return Err("This statement only reads data. Use run_read_query instead.".into());
        }

        let pool = self.state.pool_for(&conn)?;

        if conn.mode == Mode::Allow {
            return match db::execute(&pool, conn.engine, &checked, None, false).await {
                Ok(r) => {
                    let summary = format!("{} rows changed", r.rows_affected);
                    self.log(&agent, &conn.name, tool, &args.sql, "ok", &summary);
                    Ok(json!({ "status": "done", "rowsAffected": r.rows_affected, "returned": r.returned }).to_string())
                }
                Err(e) => {
                    self.log(&agent, &conn.name, tool, &args.sql, "error", &e);
                    Err(e)
                }
            };
        }

        let dry = match db::dry_run(&pool, conn.engine, &checked).await {
            Ok(d) => d,
            Err(e) => {
                let msg = format!("The dry run failed, so the user was not asked: {e}");
                self.log(&agent, &conn.name, tool, &args.sql, "error", &msg);
                return Err(msg);
            }
        };

        let id = uuid::Uuid::new_v4().to_string();
        let expected = if dry.supported {
            dry.rows_affected
        } else {
            None
        };
        let no_tx = dry.needs_no_transaction;
        let rx = self.state.add_pending(WriteRequest {
            id: id.clone(),
            agent: agent.clone(),
            connection_id: conn.id.clone(),
            connection_name: conn.name.clone(),
            engine: conn.engine.label().into(),
            sql: checked.sql.clone(),
            reason: args.reason.clone(),
            dry_run: dry,
            created_at: now_string(),
        });

        let decision = tokio::select! {
            r = rx => r.ok(),
            _ = tokio::time::sleep(APPROVAL_TIMEOUT) => None,
            _ = ct.cancelled() => None,
        };
        self.state.remove_pending(&id);

        match decision {
            Some(true) => match db::execute(&pool, conn.engine, &checked, expected, no_tx).await {
                Ok(r) => {
                    let summary = format!("Approved, {} rows changed", r.rows_affected);
                    self.log(&agent, &conn.name, tool, &args.sql, "approved", &summary);
                    Ok(json!({ "status": "approved_and_done", "rowsAffected": r.rows_affected, "returned": r.returned }).to_string())
                }
                Err(e) => {
                    self.log(
                        &agent,
                        &conn.name,
                        tool,
                        &args.sql,
                        "error",
                        &format!("Approved, but failed: {e}"),
                    );
                    Err(format!("The user approved, but running it failed: {e}"))
                }
            },
            Some(false) => {
                self.log(
                    &agent,
                    &conn.name,
                    tool,
                    &args.sql,
                    "rejected",
                    "Rejected by you",
                );
                Err("The user rejected this change. Nothing was changed. Ask the user what they want before trying again.".into())
            }
            None => {
                self.log(
                    &agent,
                    &conn.name,
                    tool,
                    &args.sql,
                    "rejected",
                    "No answer, timed out or cancelled",
                );
                Err("The user did not answer in time, so nothing was changed.".into())
            }
        }
    }
}

#[tool_handler(router = self.tool_router)]
impl ServerHandler for DbServer {
    fn get_info(&self) -> ServerConfig {
        ServerConfig::new(ServerCapabilities::builder().enable_tools().build())
            .with_server_info(Implementation::new("db-mcp", env!("CARGO_PKG_VERSION")))
            .with_instructions(
            "Gives safe access to the user's databases. Start with list_databases, then list_tables and describe_table. \
             Use run_read_query for reads. Use request_write for any change: the user sees a dry run and must approve it.",
        )
    }
}

fn is_local_host(value: &str) -> bool {
    let host = value
        .trim()
        .trim_start_matches("http://")
        .trim_start_matches("https://");
    let host = host.split('/').next().unwrap_or("");
    let name = if let Some(rest) = host.strip_prefix('[') {
        rest.split(']').next().unwrap_or("")
    } else {
        host.rsplit_once(':').map(|(h, _)| h).unwrap_or(host)
    };
    matches!(name, "127.0.0.1" | "localhost" | "::1")
}

fn same_bytes(a: &[u8], b: &[u8]) -> bool {
    if a.len() != b.len() {
        return false;
    }
    a.iter().zip(b).fold(0u8, |acc, (x, y)| acc | (x ^ y)) == 0
}

async fn auth(State(state): State<Arc<AppState>>, req: Request, next: Next) -> Response {
    let headers = req.headers();
    let host_ok = headers
        .get(axum::http::header::HOST)
        .and_then(|v| v.to_str().ok())
        .map(is_local_host)
        .unwrap_or(false);
    let origin_ok = headers
        .get(axum::http::header::ORIGIN)
        .and_then(|v| v.to_str().ok())
        .map(is_local_host)
        .unwrap_or(true);
    if !host_ok || !origin_ok {
        return (StatusCode::FORBIDDEN, "Only local clients may use DB MCP.").into_response();
    }
    let expected = format!("Bearer {}", state.token.read().unwrap());
    let ok = headers
        .get(axum::http::header::AUTHORIZATION)
        .map(|v| same_bytes(v.as_bytes(), expected.as_bytes()))
        .unwrap_or(false);
    if ok {
        next.run(req).await
    } else {
        (
            StatusCode::UNAUTHORIZED,
            "Missing or wrong token. Copy the config from the DB MCP app.",
        )
            .into_response()
    }
}

pub async fn serve(state: Arc<AppState>) {
    let port = state.config.read().unwrap().port;
    let st = state.clone();
    let service: StreamableHttpService<DbServer, LocalSessionManager> = StreamableHttpService::new(
        move || Ok(DbServer::new(st.clone())),
        Default::default(),
        StreamableHttpServerConfig::default(),
    );
    let router = axum::Router::new()
        .route_service("/mcp", service)
        .layer(axum::middleware::from_fn_with_state(state.clone(), auth));

    match tokio::net::TcpListener::bind(("127.0.0.1", port)).await {
        Ok(listener) => {
            *state.server_error.write().unwrap() = None;
            state.emit("server");
            if let Err(e) = axum::serve(listener, router).await {
                *state.server_error.write().unwrap() = Some(e.to_string());
                state.emit("server");
            }
        }
        Err(e) => {
            *state.server_error.write().unwrap() =
                Some(format!("Could not start on port {port}: {e}"));
            state.emit("server");
        }
    }
}
