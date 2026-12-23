use sqlparser::ast::{FromTable, ObjectName, Statement, TableFactor, TableWithJoins};
use sqlparser::dialect::{MySqlDialect, PostgreSqlDialect};
use sqlparser::parser::Parser;

use crate::config::Engine;

#[derive(Debug, Clone, PartialEq)]
pub enum Kind {
    Read,
    Insert,
    Update,
    Delete,
    OtherWrite,
}

#[derive(Debug, Clone)]
pub struct TableRef {
    pub from_clause: String,
    pub schema: Option<String>,
    pub table: String,
    pub full_name: String,
}

#[derive(Debug, Clone)]
pub struct Checked {
    pub sql: String,
    pub kind: Kind,
    pub has_returning: bool,
    pub preview: Option<Preview>,
}

#[derive(Debug, Clone)]
pub struct Preview {
    pub target: TableRef,
    pub where_clause: Option<String>,
}

pub fn check(engine: Engine, sql: &str) -> Result<Checked, String> {
    let trimmed = sql.trim().trim_end_matches(';').trim().to_string();
    if trimmed.is_empty() {
        return Err("The query is empty.".into());
    }
    let parsed = match engine {
        Engine::Postgres => Parser::parse_sql(&PostgreSqlDialect {}, &trimmed),
        Engine::Mysql => Parser::parse_sql(&MySqlDialect {}, &trimmed),
    }
    .map_err(|e| format!("Could not parse the SQL: {e}. Send one plain statement."))?;

    if parsed.len() != 1 {
        return Err(format!(
            "Send exactly one SQL statement per call. This query has {}.",
            parsed.len()
        ));
    }
    let stmt = &parsed[0];

    if is_transaction_control(stmt) {
        return Err("Transaction commands (BEGIN, COMMIT, ROLLBACK, SET TRANSACTION, SAVEPOINT) are not allowed. The app manages transactions.".into());
    }

    if let Some(name) = dangerous_function(engine, &trimmed) {
        return Err(format!(
            "The function {name}() is not allowed. It can change things outside the safe transaction."
        ));
    }
    if let Statement::Query(q) = stmt
        && query_has_into(q)
    {
        return Err("SELECT ... INTO is not allowed. It writes a table, file or variable.".into());
    }

    let mut kind = classify(stmt, &trimmed);
    if kind == Kind::Read
        && let Statement::Query(q) = stmt
        && query_has_write_cte(q)
    {
        kind = Kind::OtherWrite;
    }
    let mut has_returning = false;
    let mut preview = None;

    match stmt {
        Statement::Update(u) => {
            has_returning = u.returning.is_some();
            if u.from.is_none()
                && u.order_by.is_empty()
                && u.limit.is_none()
                && let Some(target) = simple_table(&u.table)
            {
                preview = Some(Preview {
                    target,
                    where_clause: u.selection.as_ref().map(|e| e.to_string()),
                });
            }
        }
        Statement::Delete(d) => {
            has_returning = d.returning.is_some();
            let froms = match &d.from {
                FromTable::WithFromKeyword(v) | FromTable::WithoutKeyword(v) => v,
            };
            if d.tables.is_empty()
                && d.using.is_none()
                && d.order_by.is_empty()
                && d.limit.is_none()
                && froms.len() == 1
                && let Some(target) = simple_table(&froms[0])
            {
                preview = Some(Preview {
                    target,
                    where_clause: d.selection.as_ref().map(|e| e.to_string()),
                });
            }
        }
        Statement::Insert(i) => {
            has_returning = i.returning.is_some();
        }
        _ => {}
    }

    Ok(Checked {
        sql: trimmed,
        kind,
        has_returning,
        preview,
    })
}

fn classify(stmt: &Statement, sql: &str) -> Kind {
    match stmt {
        Statement::Query(_) => Kind::Read,
        Statement::Insert(_) => Kind::Insert,
        Statement::Update(_) => Kind::Update,
        Statement::Delete(_) => Kind::Delete,
        Statement::Explain { statement, .. } => {
            let inner = classify(statement, "");
            let upper = sql.to_uppercase();
            if inner != Kind::Read && upper.contains("ANALYZE") {
                Kind::OtherWrite
            } else {
                Kind::Read
            }
        }
        Statement::ExplainTable { .. } => Kind::Read,
        _ => {
            let upper = sql.trim_start().to_uppercase();
            if upper.starts_with("SHOW ")
                || upper.starts_with("DESCRIBE ")
                || upper.starts_with("DESC ")
            {
                Kind::Read
            } else {
                Kind::OtherWrite
            }
        }
    }
}

const PG_BLOCKED: &[&str] = &[
    "dblink",
    "dblink_exec",
    "dblink_connect",
    "dblink_connect_u",
    "dblink_send_query",
    "dblink_open",
    "pg_terminate_backend",
    "pg_cancel_backend",
    "pg_reload_conf",
    "pg_rotate_logfile",
    "pg_promote",
    "pg_read_file",
    "pg_read_binary_file",
    "pg_ls_dir",
    "pg_stat_file",
    "pg_file_write",
    "pg_file_unlink",
    "pg_file_rename",
    "lo_import",
    "lo_export",
    "lo_unlink",
    "lo_from_bytea",
    "lo_put",
    "set_config",
    "pg_advisory_lock",
    "pg_advisory_xact_lock",
    "pg_try_advisory_lock",
    "pg_sleep",
    "pg_sleep_for",
    "pg_sleep_until",
    "pg_switch_wal",
    "pg_create_restore_point",
    "pg_logical_emit_message",
    "pg_notify",
    "query_to_xml",
    "query_to_xml_and_xmlschema",
    "table_to_xml",
    "cursor_to_xml",
];

const MY_BLOCKED: &[&str] = &[
    "load_file",
    "sleep",
    "benchmark",
    "get_lock",
    "release_lock",
    "release_all_locks",
    "sys_exec",
    "sys_eval",
];

fn strip_literals(sql: &str) -> String {
    let mut out = String::with_capacity(sql.len());
    let mut chars = sql.chars().peekable();
    while let Some(c) = chars.next() {
        match c {
            '\'' | '"' | '`' => {
                let quote = c;
                while let Some(n) = chars.next() {
                    if n == '\\' && quote == '\'' {
                        chars.next();
                    } else if n == quote {
                        if chars.peek() == Some(&quote) {
                            chars.next();
                        } else {
                            break;
                        }
                    }
                }
                out.push(' ');
            }
            '$' if chars.peek() == Some(&'$') => {
                chars.next();
                let mut prev = ' ';
                for n in chars.by_ref() {
                    if prev == '$' && n == '$' {
                        break;
                    }
                    prev = n;
                }
                out.push(' ');
            }
            _ => out.push(c),
        }
    }
    out
}

fn dangerous_function(engine: Engine, sql: &str) -> Option<String> {
    let blocked = match engine {
        Engine::Postgres => PG_BLOCKED,
        Engine::Mysql => MY_BLOCKED,
    };
    let clean = strip_literals(sql).to_lowercase();
    let bytes = clean.as_bytes();
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i].is_ascii_alphabetic() || bytes[i] == b'_' {
            let start = i;
            while i < bytes.len() && (bytes[i].is_ascii_alphanumeric() || bytes[i] == b'_') {
                i += 1;
            }
            let word = &clean[start..i];
            let mut j = i;
            while j < bytes.len() && bytes[j].is_ascii_whitespace() {
                j += 1;
            }
            if j < bytes.len() && bytes[j] == b'(' && blocked.contains(&word) {
                return Some(word.to_string());
            }
        } else {
            i += 1;
        }
    }
    None
}

fn query_has_into(q: &sqlparser::ast::Query) -> bool {
    use sqlparser::ast::SetExpr;
    fn body_has_into(b: &SetExpr) -> bool {
        match b {
            SetExpr::Select(s) => s.into.is_some(),
            SetExpr::Query(q) => query_has_into(q),
            SetExpr::SetOperation { left, right, .. } => {
                body_has_into(left) || body_has_into(right)
            }
            _ => false,
        }
    }
    body_has_into(&q.body)
        || q.to_string().to_uppercase().contains(" INTO OUTFILE ")
        || q.to_string().to_uppercase().contains(" INTO DUMPFILE ")
}

fn query_has_write_cte(q: &sqlparser::ast::Query) -> bool {
    use sqlparser::ast::SetExpr;
    fn body_writes(b: &SetExpr) -> bool {
        match b {
            SetExpr::Insert(_) | SetExpr::Update(_) | SetExpr::Delete(_) | SetExpr::Merge(_) => {
                true
            }
            SetExpr::Query(q) => query_has_write_cte(q),
            SetExpr::SetOperation { left, right, .. } => body_writes(left) || body_writes(right),
            _ => false,
        }
    }
    body_writes(&q.body)
        || q.with
            .as_ref()
            .map(|w| w.cte_tables.iter().any(|c| query_has_write_cte(&c.query)))
            .unwrap_or(false)
}

fn is_transaction_control(stmt: &Statement) -> bool {
    matches!(
        stmt,
        Statement::StartTransaction { .. }
            | Statement::Commit { .. }
            | Statement::Rollback { .. }
            | Statement::Savepoint { .. }
            | Statement::ReleaseSavepoint { .. }
    ) || {
        let s = stmt.to_string().to_uppercase();
        s.starts_with("SET TRANSACTION")
            || s.starts_with("SET SESSION CHARACTERISTICS")
            || s.starts_with("SET AUTOCOMMIT")
            || s.starts_with("SET @@AUTOCOMMIT")
            || s.starts_with("LOCK TABLES")
            || s.starts_with("UNLOCK TABLES")
    }
}

fn simple_table(twj: &TableWithJoins) -> Option<TableRef> {
    if !twj.joins.is_empty() {
        return None;
    }
    match &twj.relation {
        TableFactor::Table { name, args, .. } if args.is_none() => {
            let (schema, table) = split_name(name)?;
            Some(TableRef {
                from_clause: twj.to_string(),
                schema,
                table,
                full_name: name.to_string(),
            })
        }
        _ => None,
    }
}

fn split_name(name: &ObjectName) -> Option<(Option<String>, String)> {
    let parts: Vec<String> = name
        .0
        .iter()
        .map(|p| p.as_ident().map(|i| i.value.clone()))
        .collect::<Option<Vec<_>>>()?;
    match parts.len() {
        1 => Some((None, parts[0].clone())),
        2 => Some((Some(parts[0].clone()), parts[1].clone())),
        _ => None,
    }
}

pub fn quote_literal(engine: Engine, value: &str) -> String {
    match engine {
        Engine::Postgres => format!("'{}'", value.replace('\'', "''")),
        Engine::Mysql => format!("'{}'", value.replace('\\', "\\\\").replace('\'', "''")),
    }
}

pub fn quote_ident(engine: Engine, ident: &str) -> String {
    match engine {
        Engine::Postgres => format!("\"{}\"", ident.replace('"', "\"\"")),
        Engine::Mysql => format!("`{}`", ident.replace('`', "``")),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn rejects_multiple_statements() {
        assert!(check(Engine::Postgres, "SELECT 1; DELETE FROM t").is_err());
    }

    #[test]
    fn rejects_commit() {
        assert!(check(Engine::Postgres, "COMMIT").is_err());
        assert!(check(Engine::Mysql, "SET autocommit = 1").is_err());
    }

    #[test]
    fn classifies() {
        assert_eq!(
            check(Engine::Postgres, "select * from t").unwrap().kind,
            Kind::Read
        );
        assert_eq!(
            check(Engine::Mysql, "SHOW TABLES").unwrap().kind,
            Kind::Read
        );
        assert_eq!(
            check(Engine::Postgres, "EXPLAIN SELECT 1").unwrap().kind,
            Kind::Read
        );
        assert_eq!(
            check(Engine::Postgres, "EXPLAIN ANALYZE DELETE FROM t")
                .unwrap()
                .kind,
            Kind::OtherWrite
        );
        assert_eq!(
            check(Engine::Postgres, "CREATE TABLE x (id int)")
                .unwrap()
                .kind,
            Kind::OtherWrite
        );
        assert_eq!(
            check(Engine::Mysql, "insert into t values (1)")
                .unwrap()
                .kind,
            Kind::Insert
        );
    }

    #[test]
    fn builds_update_preview() {
        let c = check(
            Engine::Postgres,
            "UPDATE public.orders o SET status = 'x' WHERE o.id > 5;",
        )
        .unwrap();
        assert_eq!(c.kind, Kind::Update);
        let p = c.preview.unwrap();
        assert_eq!(p.target.schema.as_deref(), Some("public"));
        assert_eq!(p.target.table, "orders");
        assert_eq!(p.target.from_clause, "public.orders o");
        assert_eq!(p.where_clause.as_deref(), Some("o.id > 5"));
    }

    #[test]
    fn blocks_side_effect_functions() {
        assert!(
            check(
                Engine::Postgres,
                "SELECT dblink_exec('dbname=x', 'DELETE FROM t')"
            )
            .is_err()
        );
        assert!(check(Engine::Postgres, "select PG_TERMINATE_BACKEND (123)").is_err());
        assert!(check(Engine::Mysql, "SELECT LOAD_FILE('/etc/passwd')").is_err());
        assert!(check(Engine::Postgres, "SELECT 'dblink_exec(' AS note").is_ok());
        assert!(check(Engine::Postgres, "SELECT sleep_minutes FROM shifts").is_ok());
    }

    #[test]
    fn blocks_select_into() {
        assert!(check(Engine::Postgres, "SELECT * INTO new_t FROM t").is_err());
        assert!(check(Engine::Mysql, "SELECT * FROM t INTO OUTFILE '/tmp/x'").is_err());
    }

    #[test]
    fn write_cte_is_not_a_read() {
        let c = check(
            Engine::Postgres,
            "WITH d AS (DELETE FROM t RETURNING *) SELECT * FROM d",
        )
        .unwrap();
        assert_eq!(c.kind, Kind::OtherWrite);
    }

    #[test]
    fn builds_delete_preview() {
        let c = check(
            Engine::Mysql,
            "DELETE FROM sessions WHERE expires_at < NOW()",
        )
        .unwrap();
        assert_eq!(c.kind, Kind::Delete);
        assert_eq!(c.preview.unwrap().target.table, "sessions");
    }
}
