-- Ledger schema & trigger validation suite for 000001_init_ledger.up.sql
-- Runs inside a single transaction that rolls back at the end, leaving the DB clean.
--
-- Run ALL cases (quiet mode):
--   docker exec -i payments-postgres psql -U payments -d wallet -q -v ON_ERROR_STOP=1 < db/wallet/tests/000001_init_ledger.test.sql
--
-- Run a SINGLE case by number (1..11) or name:
--   docker exec -i payments-postgres psql -U payments -d wallet -q -v ON_ERROR_STOP=1 -v case=4 < db/wallet/tests/000001_init_ledger.test.sql
--   docker exec -i payments-postgres psql -U payments -d wallet -q -v ON_ERROR_STOP=1 -v case=unbalanced < db/wallet/tests/000001_init_ledger.test.sql

BEGIN;

\if :{?case}
  SET LOCAL ledger_test.target = :'case';
\else
  SET LOCAL ledger_test.target = 'all';
\endif

DO $$
DECLARE
    target        TEXT := COALESCE(NULLIF(current_setting('ledger_test.target', true), ''), 'all');
    ran           INT  := 0;

    bank_acct     UUID := '00000000-0000-0000-0000-000000000001';
    fees_acct     UUID := '00000000-0000-0000-0000-000000000002';
    alice_usd     UUID := '11111111-1111-1111-1111-111111111111';
    alice_eur     UUID := '11111111-1111-1111-1111-111111111112';
    bob_usd       UUID := '22222222-2222-2222-2222-222222222222';
    alice_owner   UUID := 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa';
    bob_owner     UUID := 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb';

    tx_deposit    UUID := 'aaaaaaaa-0000-0000-0000-000000000001';
    tx_transfer   UUID := 'aaaaaaaa-0000-0000-0000-000000000002';
    tx_reversal   UUID := 'aaaaaaaa-0000-0000-0000-000000000003';
    tx_bad_unbal  UUID := 'eeeeeeee-0000-0000-0000-000000000001';
    tx_bad_empty  UUID := 'eeeeeeee-0000-0000-0000-000000000002';
    tx_bad_curr   UUID := 'eeeeeeee-0000-0000-0000-000000000003';
    tx_bad_amt    UUID := 'eeeeeeee-0000-0000-0000-000000000004';

    bal           BIGINT;
    entry_id      BIGINT;
BEGIN
    ---------------------------------------------------------------------------
    -- Shared fixture: system and user accounts
    ---------------------------------------------------------------------------
    INSERT INTO accounts (id, owner_id, name, currency, normal_balance) VALUES
        (bank_acct, NULL,        'Bank Settlement (USD)', 'USD', 'debit'),
        (fees_acct, NULL,        'Platform Fees (USD)',   'USD', 'credit'),
        (alice_usd, alice_owner, 'Alice USD Wallet',      'USD', 'credit'),
        (alice_eur, alice_owner, 'Alice EUR Wallet',      'EUR', 'credit'),
        (bob_usd,   bob_owner,   'Bob USD Wallet',        'USD', 'credit');

    ---------------------------------------------------------------------------
    -- Case 1 (initial_balance): Accounts start at 0 balance
    ---------------------------------------------------------------------------
    IF target IN ('all', '1', 'initial_balance') THEN
        ran := ran + 1;

        SELECT balance INTO bal FROM account_balances WHERE account_id = alice_usd;
        IF bal <> 0 THEN
            RAISE EXCEPTION 'Expected initial Alice USD balance 0, got %', bal;
        END IF;
        RAISE NOTICE 'PASS [1/11 initial_balance]: Accounts created with 0 initial balance';
    END IF;

    ---------------------------------------------------------------------------
    -- Case 2 (deposit): Balanced deposit ($100.00 into Alice USD)
    ---------------------------------------------------------------------------
    IF target IN ('all', '2', 'deposit') THEN
        ran := ran + 1;
        SET CONSTRAINTS ALL DEFERRED;

        INSERT INTO transactions (id, description)
        VALUES (tx_deposit, 'Alice deposits $100.00 via bank');

        INSERT INTO entries (transaction_id, account_id, direction, amount, currency) VALUES
            (tx_deposit, bank_acct, 'debit',  10000, 'USD'),
            (tx_deposit, alice_usd, 'credit', 10000, 'USD');

        SET CONSTRAINTS ALL IMMEDIATE;

        SELECT balance INTO bal FROM account_balances WHERE account_id = bank_acct;
        IF bal <> 10000 THEN
            RAISE EXCEPTION 'Expected Bank balance 10000, got %', bal;
        END IF;

        SELECT balance INTO bal FROM account_balances WHERE account_id = alice_usd;
        IF bal <> 10000 THEN
            RAISE EXCEPTION 'Expected Alice USD balance 10000, got %', bal;
        END IF;
        RAISE NOTICE 'PASS [2/11 deposit]: Balanced deposit updated debit & credit accounts';
    END IF;

    ---------------------------------------------------------------------------
    -- Case 3 (transfer): Multi-entry transfer (Alice -> Bob $25.00 + $1.00 fee)
    ---------------------------------------------------------------------------
    IF target IN ('all', '3', 'transfer') THEN
        ran := ran + 1;

        IF NOT EXISTS (SELECT 1 FROM transactions WHERE id = tx_deposit) THEN
            SET CONSTRAINTS ALL DEFERRED;
            INSERT INTO transactions (id, description) VALUES (tx_deposit, 'Seed deposit');
            INSERT INTO entries (transaction_id, account_id, direction, amount, currency) VALUES
                (tx_deposit, bank_acct, 'debit',  10000, 'USD'),
                (tx_deposit, alice_usd, 'credit', 10000, 'USD');
            SET CONSTRAINTS ALL IMMEDIATE;
        END IF;

        SET CONSTRAINTS ALL DEFERRED;

        INSERT INTO transactions (id, description)
        VALUES (tx_transfer, 'Alice pays Bob $25.00 ($1.00 fee)');

        INSERT INTO entries (transaction_id, account_id, direction, amount, currency) VALUES
            (tx_transfer, alice_usd, 'debit',  2600, 'USD'),
            (tx_transfer, bob_usd,   'credit', 2500, 'USD'),
            (tx_transfer, fees_acct, 'credit',  100, 'USD');

        SET CONSTRAINTS ALL IMMEDIATE;

        SELECT balance INTO bal FROM account_balances WHERE account_id = alice_usd;
        IF bal <> 7400 THEN RAISE EXCEPTION 'Expected Alice USD 7400, got %', bal; END IF;

        SELECT balance INTO bal FROM account_balances WHERE account_id = bob_usd;
        IF bal <> 2500 THEN RAISE EXCEPTION 'Expected Bob USD 2500, got %', bal; END IF;

        SELECT balance INTO bal FROM account_balances WHERE account_id = fees_acct;
        IF bal <> 100 THEN RAISE EXCEPTION 'Expected Platform Fees 100, got %', bal; END IF;

        SELECT balance INTO bal FROM account_balances WHERE account_id = alice_eur;
        IF bal <> 0 THEN RAISE EXCEPTION 'Expected Alice EUR 0, got %', bal; END IF;
        RAISE NOTICE 'PASS [3/11 transfer]: Multi-entry transfer balances verified (Alice=7400, Bob=2500, Fees=100)';
    END IF;

    ---------------------------------------------------------------------------
    -- Case 4 (unbalanced): Unbalanced transaction must be rejected
    ---------------------------------------------------------------------------
    IF target IN ('all', '4', 'unbalanced') THEN
        ran := ran + 1;

        BEGIN
            SET CONSTRAINTS ALL DEFERRED;

            INSERT INTO transactions (id, description)
            VALUES (tx_bad_unbal, 'Unbalanced transfer');

            INSERT INTO entries (transaction_id, account_id, direction, amount, currency) VALUES
                (tx_bad_unbal, alice_usd, 'debit',  500, 'USD'),
                (tx_bad_unbal, bob_usd,   'credit', 400, 'USD');

            SET CONSTRAINTS ALL IMMEDIATE;
            RAISE EXCEPTION 'Expected unbalanced transaction to fail';
        EXCEPTION
            WHEN check_violation THEN
                IF SQLERRM NOT LIKE '%unbalanced entries%' THEN
                    RAISE EXCEPTION 'Unexpected check_violation: %', SQLERRM;
                END IF;
        END;
        RAISE NOTICE 'PASS [4/11 unbalanced]: Unbalanced transaction rejected';
    END IF;

    ---------------------------------------------------------------------------
    -- Case 5 (empty_tx): Transaction with no entries must be rejected
    ---------------------------------------------------------------------------
    IF target IN ('all', '5', 'empty_tx') THEN
        ran := ran + 1;

        BEGIN
            SET CONSTRAINTS ALL DEFERRED;

            INSERT INTO transactions (id, description)
            VALUES (tx_bad_empty, 'Empty transaction');

            SET CONSTRAINTS ALL IMMEDIATE;
            RAISE EXCEPTION 'Expected empty transaction to fail';
        EXCEPTION
            WHEN check_violation THEN
                IF SQLERRM NOT LIKE '%has no entries%' THEN
                    RAISE EXCEPTION 'Unexpected check_violation: %', SQLERRM;
                END IF;
        END;
        RAISE NOTICE 'PASS [5/11 empty_tx]: Transaction with no entries rejected';
    END IF;

    ---------------------------------------------------------------------------
    -- Case 6 (currency_mismatch): Entry currency mismatch must be rejected
    ---------------------------------------------------------------------------
    IF target IN ('all', '6', 'currency_mismatch') THEN
        ran := ran + 1;

        BEGIN
            SET CONSTRAINTS ALL DEFERRED;

            INSERT INTO transactions (id, description)
            VALUES (tx_bad_curr, 'Currency mismatch');

            INSERT INTO entries (transaction_id, account_id, direction, amount, currency) VALUES
                (tx_bad_curr, alice_usd, 'debit',  500, 'USD'),
                (tx_bad_curr, alice_eur, 'credit', 500, 'USD');

            RAISE EXCEPTION 'Expected currency mismatch to fail';
        EXCEPTION
            WHEN foreign_key_violation THEN
                NULL; -- Expected
        END;
        RAISE NOTICE 'PASS [6/11 currency_mismatch]: Currency mismatch rejected by composite FK';
    END IF;

    ---------------------------------------------------------------------------
    -- Case 7 (append_only_entries): UPDATE and DELETE on entries blocked
    ---------------------------------------------------------------------------
    IF target IN ('all', '7', 'append_only_entries') THEN
        ran := ran + 1;

        IF NOT EXISTS (SELECT 1 FROM transactions WHERE id = tx_deposit) THEN
            SET CONSTRAINTS ALL DEFERRED;
            INSERT INTO transactions (id, description) VALUES (tx_deposit, 'Seed deposit');
            INSERT INTO entries (transaction_id, account_id, direction, amount, currency) VALUES
                (tx_deposit, bank_acct, 'debit',  10000, 'USD'),
                (tx_deposit, alice_usd, 'credit', 10000, 'USD');
            SET CONSTRAINTS ALL IMMEDIATE;
        END IF;

        SELECT id INTO entry_id FROM entries WHERE transaction_id = tx_deposit LIMIT 1;

        BEGIN
            UPDATE entries SET amount = 999999 WHERE id = entry_id;
            RAISE EXCEPTION 'Expected UPDATE on entries to fail';
        EXCEPTION
            WHEN restrict_violation THEN
                NULL; -- Expected
        END;

        BEGIN
            DELETE FROM entries WHERE id = entry_id;
            RAISE EXCEPTION 'Expected DELETE on entries to fail';
        EXCEPTION
            WHEN restrict_violation THEN
                NULL; -- Expected
        END;
        RAISE NOTICE 'PASS [7/11 append_only_entries]: UPDATE & DELETE on entries blocked';
    END IF;

    ---------------------------------------------------------------------------
    -- Case 8 (append_only_transactions): UPDATE and DELETE on transactions blocked
    ---------------------------------------------------------------------------
    IF target IN ('all', '8', 'append_only_transactions') THEN
        ran := ran + 1;

        IF NOT EXISTS (SELECT 1 FROM transactions WHERE id = tx_deposit) THEN
            SET CONSTRAINTS ALL DEFERRED;
            INSERT INTO transactions (id, description) VALUES (tx_deposit, 'Seed deposit');
            INSERT INTO entries (transaction_id, account_id, direction, amount, currency) VALUES
                (tx_deposit, bank_acct, 'debit',  10000, 'USD'),
                (tx_deposit, alice_usd, 'credit', 10000, 'USD');
            SET CONSTRAINTS ALL IMMEDIATE;
        END IF;

        BEGIN
            UPDATE transactions SET description = 'Tampered' WHERE id = tx_deposit;
            RAISE EXCEPTION 'Expected UPDATE on transactions to fail';
        EXCEPTION
            WHEN restrict_violation THEN
                NULL; -- Expected
        END;

        BEGIN
            DELETE FROM transactions WHERE id = tx_deposit;
            RAISE EXCEPTION 'Expected DELETE on transactions to fail';
        EXCEPTION
            WHEN restrict_violation THEN
                NULL; -- Expected
        END;
        RAISE NOTICE 'PASS [8/11 append_only_transactions]: UPDATE & DELETE on transactions blocked';
    END IF;

    ---------------------------------------------------------------------------
    -- Case 9 (invalid_amount): Zero and negative amounts must be rejected
    ---------------------------------------------------------------------------
    IF target IN ('all', '9', 'invalid_amount') THEN
        ran := ran + 1;

        BEGIN
            SET CONSTRAINTS ALL DEFERRED;
            INSERT INTO transactions (id, description) VALUES (tx_bad_amt, 'Zero amount');
            INSERT INTO entries (transaction_id, account_id, direction, amount, currency)
            VALUES (tx_bad_amt, alice_usd, 'credit', 0, 'USD');
            RAISE EXCEPTION 'Expected zero amount to fail';
        EXCEPTION
            WHEN check_violation THEN
                NULL; -- Expected
        END;

        BEGIN
            SET CONSTRAINTS ALL DEFERRED;
            INSERT INTO transactions (id, description) VALUES (tx_bad_amt, 'Negative amount');
            INSERT INTO entries (transaction_id, account_id, direction, amount, currency)
            VALUES (tx_bad_amt, alice_usd, 'credit', -100, 'USD');
            RAISE EXCEPTION 'Expected negative amount to fail';
        EXCEPTION
            WHEN check_violation THEN
                NULL; -- Expected
        END;
        RAISE NOTICE 'PASS [9/11 invalid_amount]: Zero & negative entry amounts rejected';
    END IF;

    ---------------------------------------------------------------------------
    -- Case 10 (invalid_account): Invalid currency format & empty name rejected
    ---------------------------------------------------------------------------
    IF target IN ('all', '10', 'invalid_account') THEN
        ran := ran + 1;

        BEGIN
            INSERT INTO accounts (name, currency, normal_balance)
            VALUES ('Lowercase Currency', 'usd', 'credit');
            RAISE EXCEPTION 'Expected lowercase currency to fail';
        EXCEPTION
            WHEN check_violation THEN
                NULL; -- Expected
        END;

        BEGIN
            INSERT INTO accounts (name, currency, normal_balance)
            VALUES ('', 'USD', 'credit');
            RAISE EXCEPTION 'Expected empty account name to fail';
        EXCEPTION
            WHEN check_violation THEN
                NULL; -- Expected
        END;
        RAISE NOTICE 'PASS [10/11 invalid_account]: Invalid currency format & empty name rejected';
    END IF;

    ---------------------------------------------------------------------------
    -- Case 11 (reversal): Reversing transaction restores prior balances
    ---------------------------------------------------------------------------
    IF target IN ('all', '11', 'reversal') THEN
        ran := ran + 1;

        IF NOT EXISTS (SELECT 1 FROM transactions WHERE id = tx_deposit) THEN
            SET CONSTRAINTS ALL DEFERRED;
            INSERT INTO transactions (id, description) VALUES (tx_deposit, 'Seed deposit');
            INSERT INTO entries (transaction_id, account_id, direction, amount, currency) VALUES
                (tx_deposit, bank_acct, 'debit',  10000, 'USD'),
                (tx_deposit, alice_usd, 'credit', 10000, 'USD');
            SET CONSTRAINTS ALL IMMEDIATE;
        END IF;

        IF NOT EXISTS (SELECT 1 FROM transactions WHERE id = tx_transfer) THEN
            SET CONSTRAINTS ALL DEFERRED;
            INSERT INTO transactions (id, description) VALUES (tx_transfer, 'Seed transfer');
            INSERT INTO entries (transaction_id, account_id, direction, amount, currency) VALUES
                (tx_transfer, alice_usd, 'debit',  2600, 'USD'),
                (tx_transfer, bob_usd,   'credit', 2500, 'USD'),
                (tx_transfer, fees_acct, 'credit',  100, 'USD');
            SET CONSTRAINTS ALL IMMEDIATE;
        END IF;

        SET CONSTRAINTS ALL DEFERRED;

        INSERT INTO transactions (id, description)
        VALUES (tx_reversal, 'Reversal of Alice -> Bob transfer');

        INSERT INTO entries (transaction_id, account_id, direction, amount, currency) VALUES
            (tx_reversal, alice_usd, 'credit', 2600, 'USD'),
            (tx_reversal, bob_usd,   'debit',  2500, 'USD'),
            (tx_reversal, fees_acct, 'debit',   100, 'USD');

        SET CONSTRAINTS ALL IMMEDIATE;

        SELECT balance INTO bal FROM account_balances WHERE account_id = alice_usd;
        IF bal <> 10000 THEN RAISE EXCEPTION 'Expected Alice USD restored to 10000, got %', bal; END IF;

        SELECT balance INTO bal FROM account_balances WHERE account_id = bob_usd;
        IF bal <> 0 THEN RAISE EXCEPTION 'Expected Bob USD restored to 0, got %', bal; END IF;

        SELECT balance INTO bal FROM account_balances WHERE account_id = fees_acct;
        IF bal <> 0 THEN RAISE EXCEPTION 'Expected Platform Fees restored to 0, got %', bal; END IF;
        RAISE NOTICE 'PASS [11/11 reversal]: Reversing transaction restored exact balances';
    END IF;

    IF ran = 0 THEN
        RAISE EXCEPTION 'Unknown test case "%". Use: all, 1..11, or a case name.', target;
    END IF;
END;
$$;

ROLLBACK;
