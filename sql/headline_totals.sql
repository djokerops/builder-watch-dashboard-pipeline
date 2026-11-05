-- ============================================================================
-- CELO AGENT-HACKATHON OVERVIEW — PROGRAM HEADLINE TOTALS (deduped, self-maintaining)
--   users  = distinct external payers across all agents (builder-code hackathons via code,
--            PoS/Onchain via inbound token transfers). Dev payout wallets excluded.
--   tx     = distinct on-chain tx hashes across every agent wallet (sender OR recipient) UNION builder-code
--   volume = SUM(amount_usd) over DISTINCT transfers (unique_key), agent wallet UNION builder-code
--   total_submissions = sum of per-hackathon submission/agent counts across all hackathons (GROSS).
--   Includes the ongoing "Agents on Open Rails" hackathon via the live Loops API queries
--   (query_8996000 = projects). Fees now include Open Rails ('A.O. Open Rails' in the code metric).
-- These are program-wide distinct counts; per-hackathon rows overlap and do not sum to them.
-- ============================================================================
WITH

pos_ids (id) AS (
    VALUES 9100, 9110, 6386, 9103, 9098, 9105, 9056, 9112, 9054, 9116, 9055, 187,
           9144, 9059, 9119, 9150, 9145, 9148, 9099, 9147, 9165, 112, 9175, 131,
           9149, 126, 9177, 9146, 9093, 9179, 9111
),

onc_ids (id) AS (
    VALUES 9099, 9221, 9180, 9188, 9186, 9225, 9220, 9226, 9229, 9112, 9239, 9300,
           9209, 9182, 9223, 17, 1865, 9210, 187, 9051, 9308, 9231, 9268, 9274,
           9382, 9339, 9230, 9378, 9373, 9365, 9146, 9387, 9396, 9313, 9237, 9228,
           1853, 131, 9358, 9149, 9426
),

-- Agent wallets --------------------------------------------------------------

posonc_w AS (
    SELECT DISTINCT agentwallet AS w
    FROM dune.celo.dataset_agents
    WHERE CAST(agentid AS bigint) IN (SELECT id FROM pos_ids UNION SELECT id FROM onc_ids)
      AND agentwallet IS NOT NULL
      AND agentwallet NOT IN (
          0x0000000000000000000000000000000000000000,
          0x8004A169FB4a3325136EB29fA0ceB6D2e539a432
      )
),

-- DeFAI is CODE-ONLY (its allowlist wallets carry unrelated personal activity): no defai_w.

aaw_w AS (
    SELECT DISTINCT wallet AS w
    FROM dune.celo.dataset_agents_at_work_allowlist
    WHERE wallet IS NOT NULL
      AND wallet != 0x0000000000000000000000000000000000000000
    UNION
    SELECT DISTINCT try_cast(trim(x) AS varbinary)
    FROM dune.celo.dataset_agents_at_work_allowlist
    CROSS JOIN UNNEST(split(other_wallets, ',')) AS t (x)
    WHERE regexp_like(trim(x), '^0x[0-9a-fA-F]{40}$')
),

-- NOTE: Agents on Open Rails is counted via builder CODES only (attribution tags),
-- NOT agent wallets — its wallets include high-volume personal addresses whose
-- unrelated activity would inflate the totals. Its codes are added to all_c below.

all_w AS (
    SELECT w FROM posonc_w
    UNION
    SELECT w FROM aaw_w
),

-- Builder codes --------------------------------------------------------------

-- DeFAI is a CLOSED hackathon (ended 2026-08-10): its codes are bounded to [Jul 1, Aug 11)
-- below so they stop accruing afterwards. AaW is ongoing-ish and Open Rails is live, both unbounded.
defai_c AS (
    SELECT DISTINCT code FROM dune.celo.dataset_agentic_defai_allowlist
    WHERE code IS NOT NULL AND code != ''
),
rest_c AS (   -- AaW + Open Rails codes (for users / tx)
    SELECT DISTINCT code FROM dune.celo.dataset_agents_at_work_allowlist WHERE code IS NOT NULL AND code != ''
    UNION
    SELECT DISTINCT code FROM query_8996000 WHERE code IS NOT NULL AND code != ''
),
aaw_c AS (    -- AaW codes only (for VOLUME; Open Rails volume comes from query_8975671)
    SELECT DISTINCT code FROM dune.celo.dataset_agents_at_work_allowlist WHERE code IS NOT NULL AND code != ''
),

-- Users: inbound payers to ANY agent wallet UNION builder-code senders -------
-- (same wallet-union-code basis as tx and volume, so all three reconcile)

usr AS (
    SELECT "from" AS u                                  -- DeFAI code senders (bounded to close)
    FROM dune.celo.transactions_attributed t
    WHERE t.block_date >= DATE '2026-07-01' AND t.block_date < DATE '2026-08-11'
      AND EXISTS (SELECT 1 FROM defai_c c WHERE contains(split(t.multi_code, ','), c.code))
    UNION
    SELECT "from"                                       -- AaW + Open Rails code senders
    FROM dune.celo.transactions_attributed t
    WHERE t.block_date >= DATE '2026-01-01'
      AND EXISTS (SELECT 1 FROM rest_c c WHERE contains(split(t.multi_code, ','), c.code))
    UNION
    SELECT "from"                                       -- inbound payers to PoS/Onchain/AaW wallets
    FROM tokens_celo.transfers
    WHERE to IN (SELECT w FROM all_w)
      AND block_date >= DATE '2026-01-01'
      AND "from" NOT IN (SELECT w FROM all_w)
      AND "from" != 0x0000000000000000000000000000000000000000
),

-- Transactions: DISTINCT hash, agent wallet (from OR to) UNION builder-code ---

txu AS (
    SELECT hash AS h
    FROM celo.transactions
    WHERE ("from" IN (SELECT w FROM all_w) OR to IN (SELECT w FROM all_w))
      AND block_date >= DATE '2026-01-01'
    UNION
    SELECT hash                                         -- DeFAI code tx (bounded to close)
    FROM dune.celo.transactions_attributed t
    WHERE t.block_date >= DATE '2026-07-01' AND t.block_date < DATE '2026-08-11'
      AND EXISTS (SELECT 1 FROM defai_c c WHERE contains(split(t.multi_code, ','), c.code))
    UNION
    SELECT hash                                         -- AaW + Open Rails code tx
    FROM dune.celo.transactions_attributed t
    WHERE t.block_date >= DATE '2026-01-01'
      AND EXISTS (SELECT 1 FROM rest_c c WHERE contains(split(t.multi_code, ','), c.code))
),

-- Volume: DISTINCT transfers by unique_key -----------------------------------

vol AS (
    SELECT unique_key, max(amount_usd) AS amount_usd
    FROM (
        SELECT unique_key, amount_usd
        FROM tokens_celo.transfers
        WHERE ("from" IN (SELECT w FROM all_w) OR to IN (SELECT w FROM all_w))
          AND block_date >= DATE '2026-01-01'
        UNION ALL
        SELECT unique_key, amount_usd                   -- DeFAI code transfers (bounded to close)
        FROM dune.celo.transfers_attributed t
        WHERE t.block_date >= DATE '2026-07-01' AND t.block_date < DATE '2026-08-11'
          AND EXISTS (SELECT 1 FROM defai_c c WHERE contains(split(t.multi_code, ','), c.code))
        UNION ALL
        SELECT unique_key, amount_usd                   -- AaW code transfers (Open Rails via query_8975671)
        FROM dune.celo.transfers_attributed t
        WHERE t.block_date >= DATE '2026-01-01'
          AND EXISTS (SELECT 1 FROM aaw_c c WHERE contains(split(t.multi_code, ','), c.code))
    )
    GROUP BY unique_key
)

SELECT
    (
        (SELECT count(DISTINCT projecttitle) FROM dune.celo.dataset_agent_hackathon_v1)
      + (SELECT count(DISTINCT projecttitle) FROM dune.celo.dataset_agents_real_world_v2)
      + (SELECT count(DISTINCT CAST(agentid AS bigint)) FROM dune.celo.dataset_agents WHERE CAST(agentid AS bigint) IN (SELECT id FROM pos_ids))
      + (SELECT count(DISTINCT CAST(agentid AS bigint)) FROM dune.celo.dataset_agents WHERE CAST(agentid AS bigint) IN (SELECT id FROM onc_ids))
      + (SELECT count(DISTINCT project_slug) FROM dune.celo.dataset_synthesis_submissions)
      + (SELECT count(DISTINCT code) FROM dune.celo.dataset_agentic_defai_allowlist)
      + (SELECT count(DISTINCT code) FROM dune.celo.dataset_agents_at_work_allowlist)
      + (SELECT count(DISTINCT code) FROM query_8996000)
    ) AS total_submissions,  -- GROSS; serial teams counted once per hackathon entry (distinct teams need handle resolution)
    (SELECT count(DISTINCT u) FROM usr) AS distinct_users,
    (SELECT count(DISTINCT h) FROM txu) AS distinct_tx,
    -- generic volume (Open Rails codes excluded) + Open Rails authoritative volume
    round(coalesce((SELECT sum(amount_usd) FROM vol), 0)
        + coalesce((SELECT sum(volume_usd) FROM query_8975671), 0), 2) AS volume_usd,
    -- on-chain fees are only measurable where builder codes exist (DeFAI + AaW + Open Rails)
    (SELECT round(sum(chain_fees_usd), 2)
     FROM dune.celo.agent_daily_code_metric
     WHERE on_allowlist AND hackathon IN ('defai', 'agents_at_work', 'A.O. Open Rails')) AS total_fees_usd
