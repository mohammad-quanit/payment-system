# Payments

Payments is a Go-based wallet and double-entry ledger project. It provides PostgreSQL ledger primitives, Go data-access code, and local infrastructure for building payment services.

The repository is still in development:

- the wallet HTTP process is runnable and exposes a health endpoint;
- account, balance, and entry operations are implemented in the Go repository layer;
- Redis and NATS are included in local infrastructure but are not yet integrated into the HTTP service;
- HTTP endpoints for wallet operations are not implemented yet.

## Architecture

```text
Client
  |
  | HTTP (planned for wallet operations)
  v
cmd/wallet
  |
  v
internal/wallet
  |  - store operations
  |  - transaction transaction boundaries
  v
SQLC-generated walletdb package
  |
  v
PostgreSQL wallet database
```

Local infrastructure from `docker-compose.yml`:

| Service | Purpose | Port |
|---|---|---|
| PostgreSQL | Ledger and service databases | `5432` |
| Redis | Cache and temporary data, not yet used by the application | `6379` |
| NATS | Event messaging, not yet used by the application | `4222`, `8222` |

PostgreSQL is initialized with `deploy/postgres/01-create-databases.sql`, which creates:

- `wallet`
- `auth`
- `transfer`

## Ledger model

The ledger uses double-entry accounting. A transaction contains multiple entries; for each currency, the debits and credits must have the same total.

### Accounts

An account is identified by a UUID and may belong to a user or be a system account:

- `owner_id`: optional UUID from the authentication service
- `name`: human-readable account name
- `currency`: uppercase three-letter currency code
- `normal_balance`: `debit` or `credit`

Each account has a default balance of zero. Account balances are not stored directly. They are calculated from ledger entries.

### Transactions

A transaction has:

- a UUID
- a description
- a creation timestamp

It represents a group of entries that must be balanced before the database transaction commits.

### Entries

An entry is one line of a transaction:

- a sequential `bigint` identity
- a transaction UUID
- an account UUID
- a direction: `debit` or `credit`
- a positive amount in integer minor units
- a currency code
- a creation timestamp

Amounts are stored as integers to avoid floating-point rounding. For example, if the application uses cents, `10000` means `100.00` USD.

### Balance calculation

The `account_balances` view calculates balances from entries:

- an entry in the account's `normal_balance` direction increases the balance;
- an entry in the opposite direction decreases the balance;
- an account with no entries has a balance of zero.

The database migration also defers balance validation until transaction commit. A transaction must contain entries and must balance by currency. Creating a transaction is not enough by itself.

### Append-only behavior

Transactions and entries are append-only. Updating or deleting them is rejected by database triggers. Corrections should be posted as reversing or compensating transactions.

## Requirements

- macOS, Linux, or Windows
- Docker with Docker Compose
- Go `1.25.6` or a compatible Go toolchain
- GNU Make
- `golang-migrate` CLI
- `sqlc` CLI, if SQL queries or models need to be regenerated

Install the migration tool on macOS:

```bash
brew install golang-migrate
```

Alternatively:

```bash
go install -tags postgres github.com/golang-migrate/migrate/v4/cmd/migrate@latest
```

Ensure the Go binary directory is in `PATH`:

```bash
export PATH="$(go env GOPATH)/bin:$PATH"
```

## Quick start

Start PostgreSQL, Redis, and NATS:

```bash
docker compose up -d
```

On a fresh PostgreSQL volume, Docker creates the `wallet`, `auth`, and `transfer` databases. Apply the wallet migrations:

```bash
make migrate-up
```

Start the Go wallet server:

```bash
make serve
```

Or run it directly:

```bash
go run ./cmd/wallet/main.go
```

Check the health endpoint:

```bash
curl http://localhost:8081/healthz
```

Expected response:

```json
{"status": "ok"}
```

## Docker services

List running services:

```bash
docker compose ps
```

View PostgreSQL logs:

```bash
docker compose logs -f postgres
```

Open the wallet database with `psql`:

```bash
docker exec -it payments-postgres psql -U payments -d wallet
```

Useful PostgreSQL commands inside `psql`:

```text
\l     list databases
\dt    list tables
\d     describe objects
\q     quit
```

List databases without entering `psql`:

```bash
docker exec -it payments-postgres psql -U payments -d payments -c "\l"
```

Stop the local services:

```bash
docker compose down
```

Stop services and delete the PostgreSQL data volume:

```bash
docker compose down -v
```

Deleting the volume removes all database state and causes database initialization scripts to run again during the next fresh startup.

## Database migrations

The Makefile defaults to the wallet service and database:

```text
SERVICE=wallet
DB_URL=postgres://payments:payments@localhost:5432/wallet?sslmode=disable
```

Available commands:

```bash
make migrate-up              # apply all pending wallet migrations
make migrate-down            # roll back one wallet migration
make migrate-version         # display the current migration version
make migrate-new name=<name> # create a sequential migration pair
```

Create a new migration pair:

```bash
make migrate-new name=add_reversal_metadata
```

This creates files similar to:

```text
db/wallet/migrations/000002_add_reversal_metadata.up.sql
db/wallet/migrations/000002_add_reversal_metadata.down.sql
```

The `.up.sql` file applies a change. The `.down.sql` file reverses it. Never modify a migration after it has been applied to an environment; create a new migration instead.

The migration CLI can also be used directly:

```bash
migrate \
  -path db/wallet/migrations \
  -database "postgresql://payments:payments@localhost:5432/wallet?sslmode=disable" up
```

To roll back one migration:

```bash
migrate \
  -path db/wallet/migrations \
  -database "postgresql://payments:payments@localhost:5432/wallet?sslmode=disable" down 1
```

## SQLC-generated database code

SQL queries are stored in:

```text
db/wallet/queries/accounts.sql
db/wallet/queries/ledger.sql
```

The generated Go package is in `internal/wallet/walletdb`. The SQLC configuration is in `sqlc.yml`.

Generate code after changing queries or schema:

```bash
sqlc generate
```

## Go packages

### `internal/platform/postgres`

Creates a PostgreSQL connection pool, parses a DSN, verifies connectivity, and configures pool limits and connection lifetime settings.

The pool uses:

- at most 10 connections;
- at least 2 connections;
- a one-hour maximum connection lifetime with jitter;
- a 15-minute idle timeout;
- a 30-second health-check period;
- a five-second connection timeout.

### `internal/wallet`

Contains the wallet repository and ledger operations:

- `CreateAccount`
- `Account`
- `Balance`
- `Entries`
- deferred database transactions

The store uses `pgx/v5` and SQLC-generated queries.

### `cmd/wallet`

Starts an HTTP server on port `8081`, exposes `GET /healthz`, and handles `SIGINT` and `SIGTERM` for graceful shutdown. Shutdown waits up to 10 seconds for in-flight HTTP requests.

## Running ledger tests

The ledger SQL tests run inside a transaction and roll back at the end, leaving fixtures and test changes out of the database.

Run all tests:

```bash
docker exec -i payments-postgres psql \
  -U payments -d wallet \
  -q -v ON_ERROR_STOP=1 \
  < db/wallet/tests/000001_init_ledger.test.sql
```

Run a test by number:

```bash
docker exec -i payments-postgres psql \
  -U payments -d wallet \
  -q -v ON_ERROR_STOP=1 \
  -v case=4 \
  < db/wallet/tests/000001_init_ledger.test.sql
```

Run a test by name:

```bash
docker exec -i payments-postgres psql \
  -U payments -d wallet \
  -q -v ON_ERROR_STOP=1 \
  -v case=unbalanced \
  < db/wallet/tests/000001_init_ledger.test.sql
```

The test suite covers initial balances, deposits, transfers, unbalanced entries, empty transactions, currency mismatch, invalid amounts, append-only protections, and reversal behavior.

## Configuration

The current compose setup uses these local development credentials:

```text
PostgreSQL user:     payments
PostgreSQL password: payments
Initial database:    payments
Wallet database:     wallet
```

These credentials are suitable for local development only. Use environment-specific secrets and TLS for a deployed environment.

The HTTP server currently reads no environment variables. Its address and shutdown settings are configured in `cmd/wallet/main.go`:

- listen address: `:8081`
- read-header timeout: 5 seconds
- idle timeout: 30 seconds
- graceful-shutdown timeout: 10 seconds

## Project structure

```text
.
├── cmd/wallet/                 Wallet HTTP entry point
├── db/wallet/
│   ├── migrations/             SQL migration files
│   ├── queries/                SQLC query definitions
│   └── tests/                  PostgreSQL ledger test script
├── deploy/postgres/            PostgreSQL container initialization SQL
├── internal/
│   ├── platform/postgres/      PostgreSQL pool setup
│   └── wallet/                 Wallet repository and SQLC output
├── docker-compose.yml          Local infrastructure
├── Makefile                    Development and migration commands
├── sqlc.yml                    SQLC configuration
├── go.mod                     Go dependencies
└── go.sum
```

## Current limitations

- Redis and NATS do not yet participate in application behavior.
- The wallet HTTP service exposes only `/healthz`; account and payment endpoints are not yet wired.
- Database DSN, credentials, and server configuration are not yet environment-configurable.
- The project does not yet include Docker packaging for the Go application.
- Kubernetes manifests and deployment configuration are not included.
- API authentication and authorization are not implemented.
- Production observability, metrics, tracing, and structured request logging need to be added.

## Contributing

Run the local database, apply migrations, start the Go service, and run the ledger SQL tests before submitting changes.

For database changes:

1. Create a numbered SQL migration with `make migrate-new name=<description>`.
2. Make the `up` migration and its `down` migration match.
3. Update SQLC queries when the database contract changes.
4. Run `sqlc generate`.
5. Add or update ledger SQL tests.
6. Apply and roll back the migration locally to verify both paths.
