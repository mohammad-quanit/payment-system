BEGIN;

-- debit or credit: the two sides of a every transaction
CREATE TYPE entry_direction as ENUM ('debit', 'credit');

CREATE TABLE accounts (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    -- the user from auth service; NULL for system accounts
    owner_id UUID,
    name TEXT NOT NULL CHECK (name <> ''),
    currency TEXT NOT NULL CHECK (currency ~ '^[A-Z]{3}$'),
    normal_balance entry_direction NOT NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    UNIQUE (id, currency) -- prevent multiple currencies per account
);

-- index for faster owner wallet lookups by owner
CREATE index idx_accounts_owner_id ON accounts (owner_id);

-- The journal of all transactions, one row per transaction, with a description and timestamp
CREATE TABLE transactions (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    description TEXT NOT NULL CHECK (description <> ''),
    created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- One line per transaction, with the account affected, the amount, and whether it is a debit or credit
CREATE TABLE entries (
    id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    transaction_id UUID NOT NULL REFERENCES transactions(id),
    account_id UUID NOT NULL REFERENCES accounts(id),
    direction entry_direction NOT NULL,
    amount bigint NOT NULL CHECK (amount > 0),
    currency TEXT NOT NULL CHECK (currency ~ '^[A-Z]{3}$'),
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    -- ensure an entries currency match its account's currency
    FOREIGN KEY (account_id, currency) REFERENCES accounts(id, currency)
);

-- index for faster lookups of entries by transaction and account
CREATE INDEX idx_entries_transaction_id ON entries (transaction_id);

CREATE INDEX idx_entries_account_id ON entries (account_id);

-- ensure every transaction is balanced, meaning total debits equals total credits
CREATE FUNCTION check_transaction_balanced() RETURNS TRIGGER LANGUAGE plpgsql AS $$ DECLARE tx_id UUID;

BEGIN IF TG_TABLE_NAME = 'transactions' THEN tx_id := NEW.id;

ELSE tx_id := NEW.transaction_id;

END IF;

IF NOT EXISTS(
    SELECT
        1
    from
        entries
    WHERE
        transaction_id = tx_id
) THEN RAISE EXCEPTION 'Transaction % has no entries',
tx_id USING ERRCODE = 'check_violation';

END IF;

IF EXISTS(
    SELECT
        1
    FROM
        entries
    WHERE
        transaction_id = tx_id
    GROUP BY
        currency
    HAVING
        SUM(
            CASE
                WHEN direction = 'debit' THEN amount
                ELSE - amount
            END
        ) <> 0
) THEN RAISE EXCEPTION 'Transaction % has unbalanced entries',
tx_id USING ERRCODE = 'check_violation';

END IF;

RETURN NULL;

END;

$$;

CREATE CONSTRAINT TRIGGER transactions_balanced
AFTER
INSERT
    ON transactions DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION check_transaction_balanced();

CREATE CONSTRAINT TRIGGER entries_balanced
AFTER
INSERT
    ON entries DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION check_transaction_balanced();

-- the ledger is append only, mistakes are corrected by reversing transactions, not by updating or deleting entries
CREATE FUNCTION forbid_ledger_modifications() RETURNS TRIGGER LANGUAGE plpgsql AS $$ BEGIN RAISE EXCEPTION '% is append-only, modifications are not allowed. Post a reversing transaction instead.',
TG_TABLE_NAME USING ERRCODE = 'restrict_violation';

END;

$$;

CREATE TRIGGER transactions_append_only BEFORE
UPDATE
    OR DELETE ON transactions FOR EACH ROW EXECUTE FUNCTION forbid_ledger_modifications();

CREATE TRIGGER entries_append_only BEFORE
UPDATE
    OR DELETE ON entries FOR EACH ROW EXECUTE FUNCTION forbid_ledger_modifications();

-- Balances are derived from entries, never stored directly. This view shows the current balance of each account, by summing all entries for that account.
CREATE VIEW account_balances AS
SELECT
    a.id AS account_id,
    a.name,
    a.currency,
    coalesce(
        SUM(
            CASE
                WHEN e.direction = a.normal_balance THEN e.amount
                ELSE - e.amount
            END
        ),
        0
    ) :: bigint AS balance
FROM
    accounts a
    LEFT JOIN entries e ON a.id = e.account_id
GROUP BY
    a.id,
    a.name,
    a.currency;

COMMIT;