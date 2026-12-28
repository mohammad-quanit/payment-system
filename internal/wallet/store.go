package wallet

import (
	"context"
	"errors"
	"fmt"
	"math"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"
	"github.com/mohammad-quanit/payments/internal/wallet/walletdb"
)

// Type aliases for the types defined in the walletdb package.
type (
	Account        = walletdb.Account
	AccountBalance = walletdb.AccountBalance
	Entry          = walletdb.Entry
	NewAccount     = walletdb.CreateAccountParams
	Direction      = walletdb.EntryDirection
)

const (
	Debit  = walletdb.EntryDirectionDebit
	Credit = walletdb.EntryDirectionCredit
)

var ErrAccountNotFound = errors.New("wallet: account not found")

// Store is wallet's data access layer or repository.
// It wraps the walletdb.Queries struct and provides methods for interacting with the database.
type Store struct {
	// Add fields for your store here, such as a database connection or other dependencies.
	pool *pgxpool.Pool
	q    *walletdb.Queries
}

// NewStore creates a new Store instance with the given database connection pool to run queries against the database.
func NewStore(pool *pgxpool.Pool) *Store {
	return &Store{
		pool: pool,
		q:    walletdb.New(pool),
	}
}

// CreateAccount creates a new account in the database using the provided NewAccount parameters.
func (s *Store) CreateAccount(ctx context.Context, a NewAccount) (Account, error) {
	acc, err := s.q.CreateAccount(ctx, a)
	if err != nil {
		return Account{}, fmt.Errorf("wallet: failed to create account: %w", err)
	}
	return acc, nil
}

// Account retrieves an account from the database by its ID.
// If the account is not found, it returns ErrAccountNotFound.
func (s *Store) Account(ctx context.Context, id uuid.UUID) (Account, error) {
	acc, err := s.q.GetAccount(ctx, id)
	if errors.Is(err, pgx.ErrNoRows) {
		return Account{}, ErrAccountNotFound
	}
	if err != nil {
		return Account{}, fmt.Errorf("wallet: failed to get account: %w", err)
	}
	return acc, nil
}

// Balance retrieves the balance of an account from the account_balances view.
// Amounts are minor units (e.g., cents) of currency, and the currency is the same as the account's currency.
func (s *Store) Balance(ctx context.Context, id uuid.UUID) (AccountBalance, error) {
	balance, err := s.q.GetAccountBalance(ctx, id)
	if errors.Is(err, pgx.ErrNoRows) {
		return AccountBalance{}, fmt.Errorf("wallet: account balance not found: %w", err)
	}
	if err != nil {
		return AccountBalance{}, fmt.Errorf("wallet: failed to get account balance: %w", err)
	}
	return balance, nil
}

// Entries retrieves all entries for a given account ID from the database.
// PAss 0 as before for the first page of entries, then id of last entry from previous page for the next page of entries.
func (s *Store) Entries(ctx context.Context, accountID uuid.UUID, before int64, limit int32) ([]Entry, error) {
	if before <= 0 {
		before = math.MaxInt64 // max int64, so we get the newest entries first.
	}

	entries, err := s.q.ListEntriesByAccount(ctx, walletdb.ListEntriesByAccountParams{
		AccountID: accountID,
		BeforeID:  before,
		PageSize:  limit,
	})
	if err != nil {
		return nil, fmt.Errorf("wallet: failed to list entries: %w", err)
	}
	return entries, nil
}
