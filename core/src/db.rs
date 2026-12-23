use std::collections::HashMap;
use std::time::Duration;

use serde::Serialize;
use serde_json::Value;
use sqlx::mysql::{MySqlConnectOptions, MySqlPoolOptions, MySqlSslMode};
use sqlx::postgres::{PgConnectOptions, PgPoolOptions, PgSslMode};
use sqlx::{AssertSqlSafe, Column, ColumnIndex, Database, Decode, Executor, Row, TypeInfo};

use crate::config::{Connection, Engine, SslMode};
use crate::sqlcheck::{Checked, Kind, quote_ident, quote_literal};

const PREVIEW_ROWS: usize = 20;

#[derive(Clone)]
pub enum DbPool {
    Pg(sqlx::PgPool),
    My(sqlx::MySqlPool),
}

#[derive(Debug, Clone, Serialize, Default)]
#[serde(rename_all = "camelCase")]
pub struct QueryResult {
    pub columns: Vec<String>,
    pub rows: Vec<Vec<Value>>,
}

#[derive(Debug, Clone, Serialize, Default)]
#[serde(rename_all = "camelCase")]
pub struct DryRun {
    pub supported: bool,
    pub needs_no_transaction: bool,
    pub preview_kind: String,
    pub rows_affected: Option<u64>,
    pub columns: Vec<String>,
    pub before: Vec<Vec<Value>>,
    pub after: Option<Vec<Option<Vec<Value>>>>,
    pub truncated: bool,
    pub note: Option<String>,
}

#[derive(Debug, Clone, Serialize, Default)]
#[serde(rename_all = "camelCase")]
pub struct ExecResult {
    pub rows_affected: u64,
    pub returned: Option<QueryResult>,
}

pub fn make_pool(conn: &Connection, password: Option<String>) -> DbPool {
    match conn.engine {
        Engine::Postgres => {
            let mut opts = PgConnectOptions::new()
                .host(&conn.host)
                .port(conn.port)
                .username(&conn.user)
                .database(&conn.database)
                .application_name("db-mcp")
                .ssl_mode(match conn.ssl {
                    SslMode::Disable => PgSslMode::Disable,
                    SslMode::Prefer => PgSslMode::Prefer,
                    SslMode::Require => PgSslMode::Require,
                });
            if let Some(p) = password.as_deref() {
                opts = opts.password(p);
            }
            let pool_opts = PgPoolOptions::new()
                .max_connections(3)
                .acquire_timeout(Duration::from_secs(10));
            DbPool::Pg(pool_opts.connect_lazy_with(opts))
        }
        Engine::Mysql => {
            let mut opts = MySqlConnectOptions::new()
                .host(&conn.host)
                .port(conn.port)
                .username(&conn.user)
                .database(&conn.database)
                .ssl_mode(match conn.ssl {
                    SslMode::Disable => MySqlSslMode::Disabled,
                    SslMode::Prefer => MySqlSslMode::Preferred,
                    SslMode::Require => MySqlSslMode::Required,
                });
            if let Some(p) = password.as_deref() {
                opts = opts.password(p);
            }
            let pool_opts = MySqlPoolOptions::new()
                .max_connections(3)
                .acquire_timeout(Duration::from_secs(10));
            DbPool::My(pool_opts.connect_lazy_with(opts))
        }
    }
}

pub async fn test_connection(
    conn: &Connection,
    password: Option<String>,
) -> Result<String, String> {
    let pool = make_pool(conn, password);
    let sql = match conn.engine {
        Engine::Postgres => "SELECT version()",
        Engine::Mysql => "SELECT CONCAT('MySQL ', VERSION())",
    };
    let fut = run_read(&pool, conn.engine, sql.to_string());
    let res = tokio::time::timeout(Duration::from_secs(15), fut)
        .await
        .map_err(|_| {
            "Timed out after 15 seconds. Check the host, port and your VPN.".to_string()
        })??;
    close(pool).await;
    Ok(res
        .rows
        .first()
        .and_then(|r| r.first())
        .and_then(|v| v.as_str())
        .unwrap_or("Connected")
        .to_string())
}

pub async fn close(pool: DbPool) {
    match pool {
        DbPool::Pg(p) => p.close().await,
        DbPool::My(p) => p.close().await,
    }
}

fn read_only_begin(engine: Engine) -> &'static str {
    match engine {
        Engine::Postgres => "BEGIN READ ONLY",
        Engine::Mysql => "START TRANSACTION READ ONLY",
    }
}

pub async fn run_read(pool: &DbPool, engine: Engine, sql: String) -> Result<QueryResult, String> {
    match pool {
        DbPool::Pg(p) => read_generic(p, read_only_begin(engine), sql).await,
        DbPool::My(p) => read_generic(p, read_only_begin(engine), sql).await,
    }
}

async fn read_generic<DB>(
    pool: &sqlx::Pool<DB>,
    begin: &'static str,
    sql: String,
) -> Result<QueryResult, String>
where
    DB: Database,
    for<'c> &'c mut DB::Connection: Executor<'c, Database = DB>,
    for<'r> String: Decode<'r, DB>,
    usize: ColumnIndex<DB::Row>,
{
    let mut tx = pool.begin_with(begin).await.map_err(db_err)?;
    let rows = sqlx::raw_sql(AssertSqlSafe(sql))
        .fetch_all(&mut *tx)
        .await
        .map_err(db_err)?;
    let _ = tx.rollback().await;
    Ok(rows_to_result(&rows))
}

fn rows_to_result<R>(rows: &[R]) -> QueryResult
where
    R: Row,
    for<'r> String: Decode<'r, R::Database>,
    usize: ColumnIndex<R>,
{
    let Some(first) = rows.first() else {
        return QueryResult::default();
    };
    let cols = first.columns();
    let columns = cols.iter().map(|c| c.name().to_string()).collect();
    let types: Vec<String> = cols
        .iter()
        .map(|c| c.type_info().name().to_uppercase())
        .collect();
    let rows = rows
        .iter()
        .map(|row| {
            types
                .iter()
                .enumerate()
                .map(
                    |(i, ty)| match row.try_get_unchecked::<Option<String>, _>(i) {
                        Ok(None) => Value::Null,
                        Ok(Some(s)) => to_json(ty, s),
                        Err(_) => Value::String("<binary data>".into()),
                    },
                )
                .collect()
        })
        .collect();
    QueryResult { columns, rows }
}

fn to_json(ty: &str, s: String) -> Value {
    if ty == "BOOL" || ty == "BOOLEAN" {
        return match s.as_str() {
            "t" | "true" | "1" => Value::Bool(true),
            "f" | "false" | "0" => Value::Bool(false),
            _ => Value::String(s),
        };
    }
    let is_int = ty.contains("INT") && !ty.contains("INTERVAL") && !ty.contains("POINT");
    if is_int {
        if let Ok(n) = s.parse::<i64>() {
            return Value::from(n);
        }
        if let Ok(n) = s.parse::<u64>() {
            return Value::from(n);
        }
    }
    if (ty.starts_with("FLOAT") || ty == "DOUBLE" || ty == "REAL")
        && let Ok(n) = s.parse::<f64>()
        && let Some(num) = serde_json::Number::from_f64(n)
    {
        return Value::Number(num);
    }
    Value::String(s)
}

fn db_err(e: sqlx::Error) -> String {
    match &e {
        sqlx::Error::Database(d) => d.message().to_string(),
        sqlx::Error::PoolTimedOut => {
            "Could not connect to the database in time. Check the host and your VPN.".into()
        }
        _ => e.to_string(),
    }
}

fn is_no_tx_error(e: &sqlx::Error) -> bool {
    match e {
        sqlx::Error::Database(d) => d.code().as_deref() == Some("25001"),
        _ => false,
    }
}

fn value_text(v: &Value) -> Option<String> {
    match v {
        Value::Null => None,
        Value::String(s) => Some(s.clone()),
        Value::Bool(b) => Some(b.to_string()),
        other => Some(other.to_string()),
    }
}

pub async fn dry_run(pool: &DbPool, engine: Engine, checked: &Checked) -> Result<DryRun, String> {
    if engine == Engine::Mysql && checked.kind == Kind::OtherWrite {
        return Ok(DryRun {
            supported: false,
            preview_kind: "none".into(),
            note: Some("MySQL saves table structure changes right away and can't undo them, so this query can't be tested first. Check it carefully.".into()),
            ..Default::default()
        });
    }
    match pool {
        DbPool::Pg(p) => dry_run_generic(p, engine, checked).await,
        DbPool::My(p) => dry_run_generic(p, engine, checked).await,
    }
}

async fn dry_run_generic<DB>(
    pool: &sqlx::Pool<DB>,
    engine: Engine,
    checked: &Checked,
) -> Result<DryRun, String>
where
    DB: Database,
    for<'c> &'c mut DB::Connection: Executor<'c, Database = DB>,
    for<'r> String: Decode<'r, DB>,
    usize: ColumnIndex<DB::Row>,
    <DB as Database>::QueryResult: RowsAffected,
{
    let mut tx = pool.begin().await.map_err(db_err)?;
    let mut out = DryRun {
        supported: true,
        preview_kind: match checked.kind {
            Kind::Update => "update",
            Kind::Delete => "delete",
            Kind::Insert => "insert",
            _ => "other",
        }
        .into(),
        ..Default::default()
    };

    let mut pk: Vec<String> = vec![];
    if let Some(p) = &checked.preview {
        let where_sql = p
            .where_clause
            .as_ref()
            .map(|w| format!(" WHERE {w}"))
            .unwrap_or_default();
        let sel = format!(
            "SELECT * FROM {}{} LIMIT {}",
            p.target.from_clause,
            where_sql,
            PREVIEW_ROWS + 1
        );
        let rows = sqlx::raw_sql(AssertSqlSafe(sel))
            .fetch_all(&mut *tx)
            .await
            .map_err(db_err)?;
        let mut res = rows_to_result(&rows);
        if res.rows.len() > PREVIEW_ROWS {
            res.rows.truncate(PREVIEW_ROWS);
            out.truncated = true;
        }
        out.columns = res.columns;
        out.before = res.rows;

        if checked.kind == Kind::Update && !out.before.is_empty() {
            let pk_sql = match engine {
                Engine::Postgres => format!(
                    "SELECT a.attname::text FROM pg_index i JOIN pg_attribute a ON a.attrelid = i.indrelid AND a.attnum = ANY(i.indkey) WHERE i.indrelid = to_regclass({}) AND i.indisprimary",
                    quote_literal(engine, &p.target.full_name)
                ),
                Engine::Mysql => format!(
                    "SELECT COLUMN_NAME FROM information_schema.KEY_COLUMN_USAGE WHERE CONSTRAINT_NAME = 'PRIMARY' AND TABLE_SCHEMA = {} AND TABLE_NAME = {} ORDER BY ORDINAL_POSITION",
                    p.target
                        .schema
                        .as_ref()
                        .map(|s| quote_literal(engine, s))
                        .unwrap_or_else(|| "DATABASE()".into()),
                    quote_literal(engine, &p.target.table)
                ),
            };
            if let Ok(rows) = sqlx::raw_sql(AssertSqlSafe(pk_sql))
                .fetch_all(&mut *tx)
                .await
            {
                pk = rows_to_result(&rows)
                    .rows
                    .into_iter()
                    .filter_map(|r| r.into_iter().next().and_then(|v| value_text(&v)))
                    .collect();
            }
        }
    }

    let use_returning =
        engine == Engine::Postgres && checked.kind == Kind::Insert && !checked.has_returning;
    if use_returning || (engine == Engine::Postgres && checked.has_returning) {
        let sql = if use_returning {
            format!("{} RETURNING *", checked.sql)
        } else {
            checked.sql.clone()
        };
        match sqlx::raw_sql(AssertSqlSafe(sql)).fetch_all(&mut *tx).await {
            Ok(rows) => {
                out.rows_affected = Some(rows.len() as u64);
                if checked.kind == Kind::Insert {
                    let mut res = rows_to_result(&rows);
                    if res.rows.len() > PREVIEW_ROWS {
                        res.rows.truncate(PREVIEW_ROWS);
                        out.truncated = true;
                    }
                    out.columns = res.columns;
                    out.after = Some(res.rows.into_iter().map(Some).collect());
                }
            }
            Err(e) => return no_tx_or_err(e, out),
        }
    } else {
        match sqlx::raw_sql(AssertSqlSafe(checked.sql.clone()))
            .execute(&mut *tx)
            .await
        {
            Ok(r) => out.rows_affected = Some(r.affected()),
            Err(e) => return no_tx_or_err(e, out),
        }
    }

    if checked.kind == Kind::Update
        && !pk.is_empty()
        && !out.before.is_empty()
        && let Some(p) = &checked.preview
    {
        let idx: Option<Vec<usize>> = pk
            .iter()
            .map(|k| out.columns.iter().position(|c| c == k))
            .collect();
        if let Some(idx) = idx {
            let key_of = |row: &Vec<Value>| -> Vec<Option<String>> {
                idx.iter().map(|&i| value_text(&row[i])).collect()
            };
            let tuples: Vec<String> = out
                .before
                .iter()
                .map(|row| {
                    let vals: Vec<String> = key_of(row)
                        .into_iter()
                        .map(|v| {
                            v.map(|s| quote_literal(engine, &s))
                                .unwrap_or_else(|| "NULL".into())
                        })
                        .collect();
                    format!("({})", vals.join(", "))
                })
                .collect();
            let cols: Vec<String> = pk.iter().map(|k| quote_ident(engine, k)).collect();
            let sel = format!(
                "SELECT * FROM {} WHERE ({}) IN ({})",
                p.target.from_clause,
                cols.join(", "),
                tuples.join(", ")
            );
            if let Ok(rows) = sqlx::raw_sql(AssertSqlSafe(sel)).fetch_all(&mut *tx).await {
                let res = rows_to_result(&rows);
                let mut by_key: HashMap<Vec<Option<String>>, Vec<Value>> = HashMap::new();
                if res.columns == out.columns {
                    for r in res.rows {
                        by_key.insert(key_of(&r), r);
                    }
                    out.after = Some(
                        out.before
                            .iter()
                            .map(|b| by_key.remove(&key_of(b)))
                            .collect(),
                    );
                }
            }
        }
    }

    let _ = tx.rollback().await;
    if checked.kind == Kind::Update && out.after.is_none() && !out.before.is_empty() {
        out.note = Some(
            "This table has no primary key, so only the rows before the change are shown.".into(),
        );
    }
    if checked.kind == Kind::OtherWrite {
        out.note = Some("Ran without errors in a test transaction, then rolled back.".into());
    }
    Ok(out)
}

fn no_tx_or_err(e: sqlx::Error, mut out: DryRun) -> Result<DryRun, String> {
    if is_no_tx_error(&e) {
        out.supported = false;
        out.needs_no_transaction = true;
        out.preview_kind = "none".into();
        out.columns.clear();
        out.before.clear();
        out.note = Some("This command can't run inside a transaction, so it can't be tested first. Check it carefully.".into());
        Ok(out)
    } else {
        Err(db_err(e))
    }
}

pub async fn execute(
    pool: &DbPool,
    engine: Engine,
    checked: &Checked,
    expected_rows: Option<u64>,
    no_transaction: bool,
) -> Result<ExecResult, String> {
    let no_tx = no_transaction || (engine == Engine::Mysql && checked.kind == Kind::OtherWrite);
    match pool {
        DbPool::Pg(p) => execute_generic(p, engine, checked, expected_rows, no_tx).await,
        DbPool::My(p) => execute_generic(p, engine, checked, expected_rows, no_tx).await,
    }
}

async fn execute_generic<DB>(
    pool: &sqlx::Pool<DB>,
    engine: Engine,
    checked: &Checked,
    expected_rows: Option<u64>,
    no_tx: bool,
) -> Result<ExecResult, String>
where
    DB: Database,
    for<'c> &'c mut DB::Connection: Executor<'c, Database = DB>,
    for<'c> &'c sqlx::Pool<DB>: Executor<'c, Database = DB>,
    for<'r> String: Decode<'r, DB>,
    usize: ColumnIndex<DB::Row>,
    <DB as Database>::QueryResult: RowsAffected,
{
    let returning = engine == Engine::Postgres && checked.has_returning;
    if no_tx {
        let r = sqlx::raw_sql(AssertSqlSafe(checked.sql.clone()))
            .execute(pool)
            .await
            .map_err(db_err)?;
        return Ok(ExecResult {
            rows_affected: r.affected(),
            returned: None,
        });
    }
    let mut tx = pool.begin().await.map_err(db_err)?;
    let result = if returning {
        let rows = sqlx::raw_sql(AssertSqlSafe(checked.sql.clone()))
            .fetch_all(&mut *tx)
            .await
            .map_err(db_err)?;
        ExecResult {
            rows_affected: rows.len() as u64,
            returned: Some(rows_to_result(&rows)),
        }
    } else {
        let r = sqlx::raw_sql(AssertSqlSafe(checked.sql.clone()))
            .execute(&mut *tx)
            .await
            .map_err(db_err)?;
        ExecResult {
            rows_affected: r.affected(),
            returned: None,
        }
    };
    if let Some(expected) = expected_rows
        && expected != result.rows_affected
        && checked.kind != Kind::OtherWrite
    {
        let _ = tx.rollback().await;
        return Err(format!(
            "The data changed after the dry run: it showed {expected} rows, but now {} rows would change. Nothing was changed. Send the request again to get a fresh dry run.",
            result.rows_affected
        ));
    }
    tx.commit().await.map_err(db_err)?;
    Ok(result)
}

pub trait RowsAffected {
    fn affected(&self) -> u64;
}

impl RowsAffected for sqlx::postgres::PgQueryResult {
    fn affected(&self) -> u64 {
        self.rows_affected()
    }
}

impl RowsAffected for sqlx::mysql::MySqlQueryResult {
    fn affected(&self) -> u64 {
        self.rows_affected()
    }
}

pub fn list_tables_sql(engine: Engine) -> String {
    match engine {
        Engine::Postgres => "SELECT table_schema, table_name, table_type FROM information_schema.tables WHERE table_schema NOT IN ('pg_catalog', 'information_schema') ORDER BY table_schema, table_name".into(),
        Engine::Mysql => "SELECT TABLE_NAME AS table_name, TABLE_TYPE AS table_type FROM information_schema.tables WHERE table_schema = DATABASE() ORDER BY TABLE_NAME".into(),
    }
}

pub fn split_table_name<'a>(table: &'a str, schema: Option<&'a str>) -> (&'a str, Option<&'a str>) {
    let clean = |s: &'a str| s.trim().trim_matches(|c| c == '"' || c == '`');
    let schema = schema.map(clean).filter(|s| !s.is_empty());
    match (schema, table.rsplit_once('.')) {
        (None, Some((s, t))) => (clean(t), Some(clean(s))),
        _ => (clean(table), schema),
    }
}

pub fn describe_table_sql(engine: Engine, table: &str, schema: Option<&str>) -> String {
    let (table, schema) = split_table_name(table, schema);
    match engine {
        Engine::Postgres => format!(
            "SELECT c.column_name, c.data_type, c.is_nullable, c.column_default, \
             EXISTS (SELECT 1 FROM information_schema.table_constraints tc JOIN information_schema.key_column_usage k \
               ON tc.constraint_name = k.constraint_name AND tc.table_schema = k.table_schema \
               WHERE tc.constraint_type = 'PRIMARY KEY' AND k.table_schema = c.table_schema AND k.table_name = c.table_name AND k.column_name = c.column_name) AS is_primary_key \
             FROM information_schema.columns c WHERE c.table_name = {} AND c.table_schema = {} ORDER BY c.ordinal_position",
            quote_literal(engine, table),
            quote_literal(engine, schema.unwrap_or("public"))
        ),
        Engine::Mysql => format!(
            "SELECT COLUMN_NAME AS column_name, COLUMN_TYPE AS data_type, IS_NULLABLE AS is_nullable, COLUMN_DEFAULT AS column_default, COLUMN_KEY AS column_key \
             FROM information_schema.columns WHERE TABLE_NAME = {} AND TABLE_SCHEMA = {} ORDER BY ORDINAL_POSITION",
            quote_literal(engine, table),
            schema
                .map(|s| quote_literal(engine, s))
                .unwrap_or_else(|| "DATABASE()".into())
        ),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::config::{Connection, Mode};
    use crate::sqlcheck::check;

    #[test]
    fn splits_schema_from_table() {
        assert_eq!(
            split_table_name("etl.orders", None),
            ("orders", Some("etl"))
        );
        assert_eq!(
            split_table_name("\"etl\".\"orders\"", None),
            ("orders", Some("etl"))
        );
        assert_eq!(
            split_table_name("orders", Some("etl")),
            ("orders", Some("etl"))
        );
        assert_eq!(split_table_name("orders", None), ("orders", None));
    }

    fn conn(engine: Engine, port_var: &str) -> Option<Connection> {
        let port: u16 = std::env::var(port_var).ok()?.parse().ok()?;
        Some(Connection {
            id: "test".into(),
            name: "test".into(),
            engine,
            host: "127.0.0.1".into(),
            port,
            database: "shop".into(),
            user: if engine == Engine::Postgres {
                "postgres".into()
            } else {
                "root".into()
            },
            ssl: SslMode::Disable,
            mode: Mode::Ask,
            has_password: None,
        })
    }

    async fn status_of(pool: &DbPool, engine: Engine, id: i32) -> String {
        let r = run_read(
            pool,
            engine,
            format!("SELECT status FROM orders WHERE id = {id}"),
        )
        .await
        .unwrap();
        r.rows[0][0].as_str().unwrap().to_string()
    }

    async fn flow(engine: Engine, port_var: &str) {
        let Some(c) = conn(engine, port_var) else {
            return;
        };
        let pool = make_pool(&c, None);

        let r = run_read(
            &pool,
            engine,
            "SELECT id, customer, total, paid FROM orders ORDER BY id".into(),
        )
        .await
        .unwrap();
        assert_eq!(r.rows.len(), 3);
        assert_eq!(r.rows[0][0], Value::from(1));
        println!("{engine:?} read: {:?}", r.rows[0]);

        let blocked = run_read(&pool, engine, "UPDATE orders SET status = 'x'".into()).await;
        assert!(blocked.is_err(), "read-only transaction must block writes");
        println!("{engine:?} read-only block: {}", blocked.unwrap_err());

        let upd = check(
            engine,
            "UPDATE orders SET status = 'cancelled' WHERE status = 'pending'",
        )
        .unwrap();
        let dry = dry_run(&pool, engine, &upd).await.unwrap();
        assert_eq!(dry.rows_affected, Some(2));
        assert_eq!(dry.before.len(), 2);
        let after = dry.after.clone().expect("after rows via primary key");
        let si = dry.columns.iter().position(|c| c == "status").unwrap();
        assert_eq!(after[0].as_ref().unwrap()[si], Value::from("cancelled"));
        assert_eq!(
            status_of(&pool, engine, 1).await,
            "pending",
            "dry run must roll back"
        );

        let del = check(engine, "DELETE FROM orders WHERE id = 3").unwrap();
        let dry_del = dry_run(&pool, engine, &del).await.unwrap();
        assert_eq!(dry_del.rows_affected, Some(1));
        assert_eq!(dry_del.before.len(), 1);

        let mismatch = execute(&pool, engine, &upd, Some(5), false).await;
        assert!(mismatch.is_err());
        assert_eq!(status_of(&pool, engine, 1).await, "pending");

        let done = execute(&pool, engine, &upd, Some(2), false).await.unwrap();
        assert_eq!(done.rows_affected, 2);
        assert_eq!(status_of(&pool, engine, 1).await, "cancelled");
        execute(
            &pool,
            engine,
            &check(
                engine,
                "UPDATE orders SET status = 'pending' WHERE id IN (1, 2)",
            )
            .unwrap(),
            None,
            false,
        )
        .await
        .unwrap();

        let ddl = check(engine, "ALTER TABLE orders ADD COLUMN note_x varchar(10)").unwrap();
        let dry_ddl = dry_run(&pool, engine, &ddl).await.unwrap();
        match engine {
            Engine::Postgres => assert!(dry_ddl.supported),
            Engine::Mysql => assert!(!dry_ddl.supported),
        }
        let cols = run_read(&pool, engine, describe_table_sql(engine, "orders", None))
            .await
            .unwrap();
        assert!(
            !cols.rows.iter().any(|r| r[0] == "note_x"),
            "DDL dry run must not apply"
        );

        let ins = check(
            engine,
            "INSERT INTO orders (id, customer, status) VALUES (9, 'Zed', 'new')",
        )
        .unwrap();
        let dry_ins = dry_run(&pool, engine, &ins).await.unwrap();
        assert_eq!(dry_ins.rows_affected, Some(1));
        if engine == Engine::Postgres {
            assert_eq!(dry_ins.after.as_ref().unwrap().len(), 1);
        }

        let tables = run_read(&pool, engine, list_tables_sql(engine))
            .await
            .unwrap();
        assert!(!tables.rows.is_empty());
        close(pool).await;
    }

    #[tokio::test]
    #[ignore]
    async fn postgres_flow() {
        flow(Engine::Postgres, "DBMCP_TEST_PG_PORT").await;
    }

    #[tokio::test]
    #[ignore]
    async fn mysql_flow() {
        flow(Engine::Mysql, "DBMCP_TEST_MY_PORT").await;
    }
}
