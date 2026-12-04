-- ============================================================================
-- CELO AGENT-HACKATHON OVERVIEW — PROGRAM HEADLINE TOTALS (deduped, self-maintaining)
--   users  = distinct external payers across all agents (builder-code hackathons via code,
--            PoS/Onchain via inbound token transfers). Dev payout wallets excluded.
--   tx     = distinct on-chain tx hashes across every agent wallet (sender OR recipient) UNION builder-code
--   volume = SUM(amount_usd) over DISTINCT transfers (unique_key), agent wallet UNION builder-code
--   total_submissions = sum of per-hackathon submission/agent counts across all hackathons (GROSS).
--   total_prizes_usd  = SUM(prize_usd) from the winners query (query_8920848); prizes with a NULL amount count as $0.
--   Includes "Agents on Open Rails" via the live Loops API queries (query_8996000 = projects), bounded to its
--   window 6 Oct - 9 Nov 2026 (inclusive) for users, tx and fees; its volume (query_8975671) uses the same window.
--   Includes the ongoing "Agents Open for Business" (AOB) hackathon, CODE-ONLY, via the live Loops API (query_9184523 =
--   projects), bounded to its window 20 Nov - 7 Dec 2026 (inclusive) for users, tx, volume and fees. Its users / tx come
--   from aob_t; its volume and fees are computed in the aob_* CTEs exactly as in the per-hackathon query (query_8912995),
--   since AOB is not in dune.celo.agent_daily_code_metric.
-- These are program-wide distinct counts; per-hackathon rows overlap and do not sum to them.
-- ============================================================================
WITH

pos_ids (id) AS (
    VALUES 9100, 9110, 6386, 9103, 9098, 9105, 9056, 9112, 9054, 9116, 9055, 187,
           9144, 9059, 9119, 9150, 9145, 9148, 9099, 9147, 9165, 112, 9175, 131,
           9149, 126, 9177, 9146, 9093, 9179, 9111
),

onc_ids (id) AS (   -- agents of the 64 submitted projects (dune.celo.dataset_onchain_hackathon_submissions), 2026-12-04
    VALUES 17, 187, 1853, 1865, 6386, 9051, 9059, 9099, 9103, 9112, 9146, 9180,
           9182, 9186, 9188, 9196, 9197, 9209, 9210, 9214, 9219, 9220, 9221, 9222,
           9223, 9225, 9226, 9228, 9229, 9230, 9231, 9232, 9233, 9234, 9235, 9236,
           9237, 9238, 9239, 9268, 9274, 9275, 9300, 9308, 9313, 9339, 9351, 9352,
           9373, 9378, 9387, 9393, 9395, 9396
),

-- Agents for Real World v2 submissions + announced winners missing from the submissions table
-- (no tx data on record for them, so they add to registered / builders only)
rw2 AS (
    SELECT projecttitle, githubrepositories, celo_txs_mar_2026 FROM dune.celo.dataset_agents_real_world_v2
    UNION ALL
    SELECT * FROM (VALUES ('Toppa', 'toppa.cc', CAST(NULL AS bigint)),
                          ('AgentHands', 'app-agenthands.vercel.app', CAST(NULL AS bigint)))
        AS x (projecttitle, githubrepositories, celo_txs_mar_2026)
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
-- below so they stop accruing afterwards. Open Rails (ended 2026-11-09) is bounded to [Oct 6, Nov 10) the same way.
-- AOB (ends 2026-12-07) is bounded to [Nov 20, Dec 8) in aob_t. AaW codes are unbounded.
defai_c AS (
    SELECT DISTINCT code FROM dune.celo.dataset_agentic_defai_allowlist
    WHERE code IS NOT NULL AND code != ''
),
aob_c AS (    -- Agents Open for Business codes
    SELECT DISTINCT lower(trim(code)) AS code FROM query_9184523 WHERE code IS NOT NULL AND code != ''
),
or_c AS (     -- Open Rails codes (bounded to its window below)
    SELECT DISTINCT code FROM query_8996000 WHERE code IS NOT NULL AND code != ''
),
rest_c AS (   -- AaW codes (for users / tx; AOB users / tx come from aob_t)
    SELECT DISTINCT code FROM dune.celo.dataset_agents_at_work_allowlist WHERE code IS NOT NULL AND code != ''
),
aaw_c AS (    -- AaW codes only (for VOLUME; Open Rails volume comes from query_8975671)
    SELECT DISTINCT code FROM dune.celo.dataset_agents_at_work_allowlist WHERE code IS NOT NULL AND code != ''
),

-- AOB tagged transactions in its window (used for users / tx below and for fees / volume) ---

aob_t AS (
    SELECT DISTINCT t.hash, t."from" AS sender, lower(trim(x.c)) AS code, t.block_date,
           coalesce(fa.token, t.fee_currency) AS fee_token,   -- null = gas paid in CELO
           cast(t.gas_used AS double) * cast(t.gas_price AS double) / 1e18 AS fee_units
    FROM dune.celo.transactions_attributed t
    CROSS JOIN UNNEST(split(t.multi_code, ',')) AS x (c)
    LEFT JOIN (VALUES   -- fee-currency adapter -> underlying stablecoin
        (0x0e2a3e05bc9a16f5292a6170456a710cb89c6f72, 0x48065fbbe25f71c9282ddf5e1cd6d6a887483d5e),   -- USD₮
        (0x2f25deb3848c207fc8e0c34035b3ba7fc157602b, 0xceba9300f2b948710d2653dd7b07f33a8b32118c),   -- USDC
        (0x0357ee22278c922e1d36cfe6b899269b161880c4, 0xd2ab3c9a02dbbab236bfec45d1d755df4267f771)    -- USA₮
    ) AS fa (adapter, token) ON fa.adapter = t.fee_currency
    WHERE t.block_date >= DATE '2026-11-20' AND t.block_date <= DATE '2026-12-07'
      AND t.multi_code IS NOT NULL
      AND lower(trim(x.c)) IN (SELECT code FROM aob_c)
),

-- Users: inbound payers to ANY agent wallet UNION builder-code senders -------
-- (same wallet-union-code basis as tx and volume, so all three reconcile)

usr AS (
    SELECT "from" AS u                                  -- DeFAI code senders (bounded to close)
    FROM dune.celo.transactions_attributed t
    WHERE t.block_date >= DATE '2026-07-01' AND t.block_date < DATE '2026-08-11'
      AND EXISTS (SELECT 1 FROM defai_c c WHERE contains(split(t.multi_code, ','), c.code))
    UNION
    SELECT "from"                                       -- Open Rails code senders (bounded to its window)
    FROM dune.celo.transactions_attributed t
    WHERE t.block_date >= DATE '2026-10-06' AND t.block_date <= DATE '2026-11-09'
      AND EXISTS (SELECT 1 FROM or_c c WHERE contains(split(t.multi_code, ','), c.code))
    UNION
    SELECT "from"                                       -- AaW code senders
    FROM dune.celo.transactions_attributed t
    WHERE t.block_date >= DATE '2026-01-01'
      AND EXISTS (SELECT 1 FROM rest_c c WHERE contains(split(t.multi_code, ','), c.code))
    UNION
    SELECT sender FROM aob_t                            -- AOB code senders (bounded to its window)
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
    SELECT hash                                         -- Open Rails code tx (bounded to its window)
    FROM dune.celo.transactions_attributed t
    WHERE t.block_date >= DATE '2026-10-06' AND t.block_date <= DATE '2026-11-09'
      AND EXISTS (SELECT 1 FROM or_c c WHERE contains(split(t.multi_code, ','), c.code))
    UNION
    SELECT hash                                         -- AaW code tx
    FROM dune.celo.transactions_attributed t
    WHERE t.block_date >= DATE '2026-01-01'
      AND EXISTS (SELECT 1 FROM rest_c c WHERE contains(split(t.multi_code, ','), c.code))
    UNION
    SELECT hash FROM aob_t                              -- AOB code tx (bounded to its window)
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
),

-- Agents Open for Business: fees and priced volume (same logic as query_8912995) ---

aob_px AS (   -- Dune daily prices over the AOB window (gas tokens + unpriced transfers)
    SELECT contract_address, cast(timestamp AS date) AS day, avg(price) AS price
    FROM prices.day
    WHERE blockchain = 'celo' AND timestamp >= TIMESTAMP '2026-11-20' AND timestamp < TIMESTAMP '2026-12-08'
    GROUP BY 1, 2
),

aob_agg AS (
    SELECT count(DISTINCT code)   AS active,
           count(DISTINCT hash)   AS tx,
           count(DISTINCT sender) AS users,
           round(sum(fee_usd), 2) AS f
    FROM (
        SELECT a.code, a.hash, a.sender,
               CASE WHEN row_number() OVER (PARTITION BY a.hash ORDER BY a.code) = 1   -- gas once per tx
                    THEN a.fee_units * coalesce(p.price, CASE WHEN a.fee_token IS NOT NULL THEN 1.0 END) END AS fee_usd
        FROM aob_t a
        LEFT JOIN aob_px p ON p.contract_address = coalesce(a.fee_token, 0x471ece3750da237f93b8e339c536989b8978a438)   -- CELO
                          AND p.day = a.block_date
    )
),

aob_vol AS (
    SELECT round(sum(coalesce(v.amount_usd, v.amount * p.price, v.amount / f.fx_per_usd)), 2) AS vol
    FROM (
        SELECT tr.unique_key, max(tr.block_date) AS block_date, max(tr.contract_address) AS contract_address,
               max(tr.amount) AS amount, max(tr.amount_usd) AS amount_usd
        FROM dune.celo.transfers_attributed tr
        CROSS JOIN UNNEST(split(tr.multi_code, ',')) AS x (c)
        LEFT JOIN (SELECT DISTINCT hash, fee_token FROM aob_t WHERE fee_token IS NOT NULL) gas
               ON gas.hash = tr.tx_hash AND gas.fee_token = tr.contract_address
        WHERE tr.block_date >= DATE '2026-11-20' AND tr.block_date <= DATE '2026-12-07'
          AND tr.multi_code IS NOT NULL
          AND lower(trim(x.c)) IN (SELECT code FROM aob_c)
          AND tr."from" <> 0x000000000000000000000000000000000ce106a5
          AND tr."to"   <> 0x000000000000000000000000000000000ce106a5
          AND tr."to"   <> 0x4200000000000000000000000000000000000011
          AND tr."to"   <> 0xcd437749e43a154c07f3553504c68fbfd56b8778   -- FeeHandler
          AND NOT (gas.hash IS NOT NULL
                   AND 0x0000000000000000000000000000000000000000 IN (tr."from", tr."to"))   -- gas legs
        GROUP BY tr.unique_key
    ) v
    LEFT JOIN aob_px p ON p.contract_address = v.contract_address AND p.day = v.block_date
    LEFT JOIN (VALUES   -- fallback FX: local currency per USD (USD tokens ≈ $1 if unpriced)
        (0x0dc4f92879b7670e5f4e4e6e3c801d229129d90d, 1450.0),   -- wARS
        (0xd76f5faf6888e24d9f04bf92a0c8b921fe4390e0, 5.10),     -- wBRL
        (0x61d450a098b6a7f69fc4b98ce68198fe59768651, 940.0),    -- wCLP
        (0x8a1d45e102e886510e891d2ec656a708991e2d76, 3182.0),   -- wCOP
        (0x337e7456b420bd3481e7fa61fa9850343d610d34, 18.5),     -- wMXN
        (0x4f34c8b3b5fb6d98da888f0fea543d4d9c9f2ebe, 3.75),     -- wPEN
        (0x18bc5bcc660cf2b9ce3cd51a404afe1a0cbd3c22, 18081.0),  -- IDRX
        (0xcfeafcdd06d3a0e3bf1596f8afa1cac1dc19ed60, 1545.5),   -- aPESO
        (0xceba9300f2b948710d2653dd7b07f33a8b32118c, 1.0),      -- USDC
        (0x48065fbbe25f71c9282ddf5e1cd6d6a887483d5e, 1.0),      -- USD₮
        (0xd2ab3c9a02dbbab236bfec45d1d755df4267f771, 1.0),      -- USA₮
        (0xdee98402a302e4d707fb9bf2bac66faeec31e8df, 1.0)       -- Aave aCelUSDT (tracks USD₮)
    ) AS f (contract_address, fx_per_usd) ON f.contract_address = v.contract_address
)

SELECT
    (
        (SELECT count(DISTINCT projecttitle) FROM dune.celo.dataset_agent_hackathon_v1)
      + (SELECT count(DISTINCT projecttitle) FROM rw2)
      + (SELECT count(DISTINCT CAST(agentid AS bigint)) FROM dune.celo.dataset_agents WHERE CAST(agentid AS bigint) IN (SELECT id FROM pos_ids))
      + (SELECT count(*) FROM dune.celo.dataset_onchain_hackathon_submissions WHERE is_test = false AND duplicate_of IS NULL)
      + (SELECT count(DISTINCT project_slug) FROM dune.celo.dataset_synthesis_submissions)
      + (SELECT count(DISTINCT code) FROM dune.celo.dataset_agentic_defai_allowlist)
      + (SELECT count(DISTINCT code) FROM dune.celo.dataset_agents_at_work_allowlist)
      + (SELECT count(DISTINCT code) FROM query_8996000)
      + (SELECT count(*) FROM aob_c)
    ) AS total_submissions,  -- GROSS; serial teams counted once per hackathon entry (distinct teams need handle resolution)
    (SELECT count(DISTINCT u) FROM usr) AS distinct_users,
    (SELECT count(DISTINCT h) FROM txu) AS distinct_tx,
    -- generic volume (Open Rails / AOB codes excluded) + Open Rails authoritative volume + AOB priced volume
    round(coalesce((SELECT sum(volume_usd) FROM query_8975671), 0)
        + coalesce((SELECT sum(amount_usd) FROM vol), 0)
        + coalesce((SELECT vol FROM aob_vol), 0), 2) AS volume_usd,
    -- on-chain fees are only measurable where builder codes exist (DeFAI + AaW + Open Rails + AOB)
    -- (Open Rails fees bounded to its window, 6 Oct - 9 Nov)
    round((SELECT sum(chain_fees_usd)
           FROM dune.celo.agent_daily_code_metric
           WHERE on_allowlist
             AND (hackathon IN ('defai', 'agents_at_work')
                  OR (hackathon = 'A.O. Open Rails'
                      AND day >= TIMESTAMP '2026-10-06' AND day < TIMESTAMP '2026-11-10')))
        + coalesce((SELECT f FROM aob_agg), 0), 2) AS total_fees_usd,
    -- prize money paid out across all hackathons (winners query; prizes with a NULL amount count as $0)
    (SELECT coalesce(sum(prize_usd), 0) FROM query_8920848) AS total_prizes_usd