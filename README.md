<p align="center">
  <img src="docs/icon.png" width="128" alt="DB MCP icon">
</p>

<h1 align="center">DB MCP</h1>

<p align="center">
  <b>Let AI agents use your databases without ever seeing the password.</b><br>
  A native macOS app that turns your PostgreSQL and MySQL connections into a local MCP server.<br>
  Reads just work. Every write shows you a dry run and waits for your OK.
</p>

<p align="center">
  <a href="https://dbmcp.vercel.app"><b>Website</b></a> &nbsp;·&nbsp; <a href="../../releases/latest"><b>Download</b></a>
</p>

<p align="center">
  <img alt="macOS 26+" src="https://img.shields.io/badge/macOS-26%2B-000?logo=apple">
  <img alt="Swift" src="https://img.shields.io/badge/SwiftUI-Liquid%20Glass-F05138?logo=swift&logoColor=white">
  <img alt="Rust" src="https://img.shields.io/badge/core-Rust-B7410E?logo=rust">
  <img alt="MCP" src="https://img.shields.io/badge/MCP-streamable%20HTTP-6E56CF">
  <img alt="License: MIT" src="https://img.shields.io/badge/license-MIT-blue">
</p>

<p align="center">
  <img src="docs/screenshots/approval.png" alt="An agent asks to change data. DB MCP shows the dry run and waits for approval.">
</p>

## Why

Giving an agent a `DATABASE_URL` means it holds your password, can run anything, and you find out afterwards.
DB MCP sits in between:

- **Agents never see credentials.** Passwords live in the macOS Keychain. Agents only get a local token.
- **Reads are free, writes need you.** Each write is run in a transaction, rolled back, and shown to you as a diff.
- **You stay in control per database.** Read only, Ask before writes, or Allow writes.
- **Everything is logged.** See what every agent did, when, and what happened.

Works with Grok Build, Claude Code, Cursor, and any agent that speaks MCP over HTTP.

## Screenshots

| Database | Activity |
| --- | --- |
| ![Database](docs/screenshots/database.png) | ![Activity](docs/screenshots/activity.png) |
| **Connect an agent** | **Dark mode** |
| ![Connect](docs/screenshots/connect.png) | ![Dark mode](docs/screenshots/database-dark.png) |

## How a write works

```mermaid
sequenceDiagram
    participant A as Agent
    participant M as DB MCP
    participant U as You
    participant D as Database
    A->>M: request_write(sql, reason)
    M->>M: Parse SQL, block unsafe statements
    M->>D: BEGIN, run it, read the changed rows, ROLLBACK
    M->>U: Show query, reason and before/after diff
    U->>M: Approve (or Reject)
    M->>D: Run for real, check the row count matches the dry run
    M->>A: Result
```

If the number of changed rows differs from the dry run, the change is rolled back and the agent is told why.

## Features

- **PostgreSQL and MySQL**, with SSL options.
- **Three modes per database**: Read only, Ask before writes (recommended), Allow writes.
- **Dry run preview**: UPDATE shows a before → after diff by primary key, DELETE shows the rows that go away, INSERT on PostgreSQL shows the new rows, and PostgreSQL DDL is test-run in a transaction.
- **Safe reads**: every read runs in a `READ ONLY` transaction.
- **Native macOS app**: SwiftUI with Liquid Glass, menu bar item with the waiting count, Dock badge, notifications, light and dark mode.
- **Activity log** with search, filters and per-request details.
- **One-click setup** for Grok Build, Claude Code and Cursor.

## Install

1. Download `DB-MCP-x.y.z.dmg` from [Releases](../../releases) and drag **DB MCP** into Applications.
2. Open it. The first time, right-click the app and choose **Open**, because it isn't notarized.
3. Click **Add Database** and fill in your connection. The password goes to your Keychain.
4. Open **Connect Agent**, pick your agent and copy the config.

Requires macOS 26 or later on Apple silicon.

## Connect your agent

The server listens on `http://127.0.0.1:7420/mcp` and only accepts local requests with your token.

**Grok Build, Cursor, or any MCP client** (`mcp.json`):

```json
{
  "mcpServers": {
    "databases": {
      "url": "http://127.0.0.1:7420/mcp",
      "headers": {
        "Authorization": "Bearer <your token>",
        "X-DBMCP-Agent": "Grok Build"
      }
    }
  }
}
```

**Claude Code**:

```sh
claude mcp add --transport http databases http://127.0.0.1:7420/mcp \
  --header "Authorization: Bearer <your token>" \
  --header "X-DBMCP-Agent: Claude Code"
```

`X-DBMCP-Agent` is optional. It sets the name shown in approvals and the activity log.

### Tools

| Tool | What it does |
| --- | --- |
| `list_databases` | Names, types and what the agent may do on each |
| `list_tables` | Tables and views in a database |
| `describe_table` | Columns, types, defaults and primary keys (`orders` or `schema.orders`) |
| `run_read_query` | One read-only statement, rows come back as JSON |
| `request_write` | Dry run, then waits for your approval (or runs directly in Allow mode) |

## Security

- The server binds to `127.0.0.1` only and rejects requests whose `Host` or `Origin` is not local, which stops DNS rebinding from web pages.
- Requests need a bearer token, compared in constant time. You can make a new token at any time.
- Database passwords are stored in the macOS Keychain. The token, config and activity log are private files (`0600`) in `~/Library/Application Support/com.narahman.dbmcp`.
- Exactly one statement per call. Transaction control, `SELECT … INTO`, and data-changing CTEs are blocked or treated as writes.
- Functions with side effects outside the transaction are blocked, for example `dblink_exec`, `pg_terminate_backend`, `lo_export`, `pg_read_file`, `set_config`, MySQL `load_file` and `sleep`.
- New approval requests never steal keyboard focus, and Approve unlocks after a short delay, so a stray ⌘↩ can't approve a change.

**Best practice:** connect with a database user that only has the rights you are happy to give. The app is a second line of defense, not a replacement for database permissions.

Things to know: a dry run executes the real statement before rolling back, so triggers that call outside systems will still fire. The agent name is self-reported and is only a label.

## Build from source

Requirements: Xcode 26+ (Swift 6.2+), Rust (stable), macOS 26.

```sh
git clone https://github.com/nsourov/db-mcp.git
cd db-mcp
./mac/build.sh      # builds build/DB MCP.app
./mac/package.sh    # builds the app and build/DB-MCP-x.y.z.dmg
```

The build signs with a local identity named `DB MCP Local Signing` if you have one, otherwise ad-hoc.
A stable identity stops macOS from asking for Keychain access again after every rebuild.

### Project layout

```
core/                 Rust library: MCP server, SQL checks, dry runs, config, keychain
  src/mcp.rs          MCP tools and HTTP server (rmcp + axum)
  src/sqlcheck.rs     SQL parsing and safety rules (sqlparser)
  src/db.rs           PostgreSQL / MySQL access, dry run and execute (sqlx)
  src/state.rs        App state, pending approvals, activity log
  src/api.rs          Commands the app calls
  src/ffi.rs          C bridge used by Swift
mac/                  SwiftUI app
  Sources/CDbMcp      C header for the Rust library
  Sources/DBMCP       App, Core, Models and Views
  build.sh            Build the .app
  package.sh          Build the .dmg
design/               Icon sources (SVG)
docs/screenshots/     README images
```

### Tests

```sh
cd core
cargo test --lib
# Live database tests (need PostgreSQL and MySQL with a `shop` database):
DBMCP_TEST_PG_PORT=5432 DBMCP_TEST_MY_PORT=3306 cargo test --lib -- --ignored
```

### Handy launch options

```sh
open "build/DB MCP.app" --args -dataDir /tmp/demo -screen activity -appearance dark
```

`-dataDir` uses a separate config folder, `-screen` opens `approvals`, `activity`, `connect` or `db0`, `db1`…, and `-appearance` forces `light` or `dark`.

## License

[MIT](LICENSE)
