package wallet

import (
	"context"
	"fmt"

	"github.com/google/uuid"
	"github.com/mohammad-quanit/payments/internal/wallet/walletdb"
)

// Posting is one line of a transaction: money in or money out of one account.
// Each transaction has at least two postings, one for each account involved in the transaction.
type Posting struct {
	AccountID uuid.UUID
	Direction Direction
	Amount    int64
	Currency  string
}

// NewTransaction represents a new transaction to be created in the database.
// It contains a description and a list of postings that make up the transaction.
type NewTransaction struct {
	Description string
	Postings    []Posting
}

// Transaction is aposted journal entry in the ledger together with its entries.
type Transaction struct {
	walletdb.Transaction
	Entries []Entry `json:"entries"`
}

// inTx executes the given function within a database transaction.
// handling the queries bound to that transaction.
// If the function returns an error, the transaction is rolled back. or else nil on commit.
func (s *Store) inTx(ctx context.Context, fn func(*walletdb.Queries) error) error {
	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return fmt.Errorf("wallet: failed to begin transaction: %w", err)
	}

	// Rollback is no-op once the transaction has been committed or rolled back, so it's safe to defer it here.
	// This ensures that if the function returns an error, the transaction will be rolled back.
	defer tx.Rollback(ctx)

	// Execute the function with the queries bound to the transaction.
	if err := fn(s.q.WithTx(tx)); err != nil {
		return fmt.Errorf("wallet: failed to execute transaction: %w", err)
	}

	// Commit the transaction if the function executed successfully.
	// defered constraints like our balance check, run here at commit
	if err := tx.Commit(ctx); err != nil {
		return fmt.Errorf("wallet: failed to commit transaction: %w", err)
	}

	return nil
}
