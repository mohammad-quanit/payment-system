package postgres

import (
	"context"
	"fmt"
	"time"

	"github.com/jackc/pgx/v5/pgxpool"
)

// NewPool creates a new connection pool to the PostgreSQL database at dsn,
// and checks that the db is reachable before returning the pool. If the db is unreachable, it returns an error.
func NewPool(ctx context.Context, dsn string) (*pgxpool.Pool, error) {
	cfg, err := pgxpool.ParseConfig(dsn)
	if err != nil {
		return nil, fmt.Errorf("postgres: failed to parse database config: %w", err)
	}

	// Pool Sizing: a few connections, and a hard cap well below.
	// Postgres max_connections, so many replices can share the same db.
	cfg.MaxConns = 10
	cfg.MinConns = 2

	// Recycle connectinsnow and then, so load rebalances after a failover or a scale up/down.
	// The jitters are to avoid all connections recycling at the same time, which would cause a spike in load.
	cfg.MaxConnLifetime = time.Hour
	cfg.MaxConnLifetimeJitter = 5 * time.Minute
	cfg.MaxConnIdleTime = 15 * time.Minute
	cfg.HealthCheckPeriod = 30 * time.Second
	cfg.ConnConfig.ConnectTimeout = 5 * time.Second

	pool, err := pgxpool.NewWithConfig(ctx, cfg)
	if err != nil {
		return nil, fmt.Errorf("postgres: failed to create connection pool: %w", err)
	}

	// Check that the db is reachable before returning the pool.
	pingCtx, cancel := context.WithTimeout(ctx, 5*time.Second)
	defer cancel()
	if err := pool.Ping(pingCtx); err != nil {
		pool.Close()
		return nil, fmt.Errorf("postgres: failed to ping database: %w", err)
	}

	return pool, nil
}
