-- ============================================================================
-- CELO AGENT-HACKATHON OVERVIEW  (consolidated, self-maintaining)
-- One row per hackathon, chronological. Aligned to Builder Watchtower methodology:
--   tx     = DISTINCT on-chain tx hashes, agent wallet (sender OR recipient) UNION builder-code, deduped
--   volume = SUM(amount_usd) over DISTINCT transfers (by unique_key), wallet UNION code
--   users  = distinct external payers: inbound to an agent wallet UNION builder-code senders
-- Dev payout wallets (Real World recipient/payout) are NOT agent wallets -> excluded everywhere.
-- Each hackathon is bounded to its own active window:
--   PoS = May, Onchain = 1 May - 15 Jun 2026 (submissions closed 15 Jun), DeFAI = Jul-Aug, AaW = Aug-Sep, Open Rails = 6 Oct - 9 Nov 2026 (inclusive),
--   Open for Business = 20 Nov - 7 Dec 2026.
-- Rows still overlap where hackathons ran concurrently (DeFAI & AaW both active in August)
-- and so do not sum exactly to the deduped program totals.
-- DeFAI/AaW handles read live from the allowlist tables; only PoS/Onchain agent-id lists are embedded.
-- DeFAI is CODE-ONLY (its allowlist wallets carry unrelated personal activity that doubled volume).
-- Agents on Open Rails is CODE-ONLY (live Loops API via query_8996000); its agent wallets
-- include high-volume personal addresses, so its metrics use builder codes only. Open Rails VOLUME
-- comes from query_8975671, which prices the Ripio local-currency stablecoins Dune leaves unpriced.
-- Agents Open for Business (20 Nov to 7 Dec 2026) is CODE-ONLY too (live Loops API via query_9184523 = projects,
-- dune.celo.result_agents_open_for_business_builders = registrations). It is not in dune.celo.agent_daily_code_metric,
-- so its active agents and fees are computed here. AOB volume = DISTINCT tagged transfers (gas legs excluded, as in
-- the AOB project list query_9189449), valued at amount_usd, else the token's Dune daily price if there is one, else a
-- fixed FX fallback for unpriced local stablecoins. AOB fees = gas of DISTINCT tagged transactions, in CELO or the fee
-- currency (USD fee currencies ≈ $1 if Dune has no price).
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

-- Agent wallets per hackathon ------------------------------------------------

pos_w AS (
    SELECT DISTINCT agentwallet AS w
    FROM dune.celo.dataset_agents
    WHERE CAST(agentid AS bigint) IN (SELECT id FROM pos_ids)
      AND agentwallet IS NOT NULL
      AND agentwallet NOT IN (
          0x0000000000000000000000000000000000000000,
          0x8004A169FB4a3325136EB29fA0ceB6D2e539a432
      )
),

onc_w AS (
    SELECT DISTINCT agentwallet AS w
    FROM dune.celo.dataset_agents
    WHERE CAST(agentid AS bigint) IN (SELECT id FROM onc_ids)
      AND agentwallet IS NOT NULL
      AND agentwallet NOT IN (
          0x0000000000000000000000000000000000000000,
          0x8004A169FB4a3325136EB29fA0ceB6D2e539a432
      )
),

-- DeFAI is CODE-ONLY (see tx/vol/users CTEs), so no defai_w wallet set is needed.

aaw_w AS (
    SELECT DISTINCT wallet AS w
    FROM dune.celo.dataset_agents_at_work_allowlist
    WHERE wallet IS NOT NULL
      AND wallet != 0x0000000000000000000000000000000000000000
    UNION
    SELECT DISTINCT try_cast(trim(x) AS varbinary)
    FROM dune.celo.dataset_agents_at_work_allowlist
    CROSS JOIN UNNEST(split(other_wallets, ',')) AS t (x)
    WHERE other_wallets IS NOT NULL
      AND regexp_like(trim(x), '^0x[0-9a-fA-F]{40}$')
),

-- Builder codes per hackathon ------------------------------------------------

defai_c AS (
    SELECT DISTINCT code
    FROM dune.celo.dataset_agentic_defai_allowlist
    WHERE code IS NOT NULL AND code != ''
),

aaw_c AS (
    SELECT DISTINCT code
    FROM dune.celo.dataset_agents_at_work_allowlist
    WHERE code IS NOT NULL AND code != ''
),

open_rails_c AS (
    SELECT DISTINCT code
    FROM query_8996000
    WHERE code IS NOT NULL AND code != ''
),

aob_c AS (
    SELECT DISTINCT lower(trim(code)) AS code
    FROM query_9184523
    WHERE code IS NOT NULL AND code != ''
),

-- ERC-8004 minters (distinct builder wallets) for PoS / Onchain --------------

pos_reg AS (
    SELECT count(DISTINCT bytearray_substring(topic2, 13, 20)) AS b
    FROM celo.logs
    WHERE contract_address = 0x8004A169FB4a3325136EB29fA0ceB6D2e539a432
      AND topic0 = 0xddf252ad1be2c89b69c2b068fc378daa952ba7f163c4a11628f55a4df523b3ef
      AND topic1 = 0x0000000000000000000000000000000000000000000000000000000000000000
      AND bytearray_to_bigint(bytearray_substring(topic3, 25, 8)) IN (SELECT id FROM pos_ids)
),

onc_reg AS (
    SELECT count(DISTINCT bytearray_substring(topic2, 13, 20)) AS b
    FROM celo.logs
    WHERE contract_address = 0x8004A169FB4a3325136EB29fA0ceB6D2e539a432
      AND topic0 = 0xddf252ad1be2c89b69c2b068fc378daa952ba7f163c4a11628f55a4df523b3ef
      AND topic1 = 0x0000000000000000000000000000000000000000000000000000000000000000
      AND bytearray_to_bigint(bytearray_substring(topic3, 25, 8)) IN (SELECT id FROM onc_ids)
),

-- Aligned transactions: DISTINCT hash, wallet (from OR to) UNION builder-code -

pos_tx AS (
    SELECT count(DISTINCT hash) AS tx
    FROM celo.transactions
    WHERE ("from" IN (SELECT w FROM pos_w) OR to IN (SELECT w FROM pos_w))
      AND block_date >= DATE '2026-05-01' AND block_date < DATE '2026-06-01'
),

pos_act AS (
    SELECT count(DISTINCT "from") AS active
    FROM celo.transactions
    WHERE "from" IN (SELECT w FROM pos_w)
      AND block_date >= DATE '2026-05-01' AND block_date < DATE '2026-06-01'
),

onc_tx AS (
    SELECT count(DISTINCT hash) AS tx
    FROM celo.transactions
    WHERE ("from" IN (SELECT w FROM onc_w) OR to IN (SELECT w FROM onc_w))
      AND block_date >= DATE '2026-05-01' AND block_date < DATE '2026-06-16'
),

onc_act AS (
    SELECT count(DISTINCT "from") AS active
    FROM celo.transactions
    WHERE "from" IN (SELECT w FROM onc_w)
      AND block_date >= DATE '2026-05-01' AND block_date < DATE '2026-06-16'
),

defai_tx AS (   -- DeFAI: CODE-ONLY (agent wallets carry unrelated personal activity)
    SELECT count(DISTINCT hash) AS tx
    FROM dune.celo.transactions_attributed
    WHERE block_date >= DATE '2026-07-01' AND block_date < DATE '2026-08-11'
      AND EXISTS (SELECT 1 FROM defai_c c WHERE contains(split(multi_code, ','), c.code))
),

aaw_tx AS (
    SELECT count(DISTINCT h) AS tx
    FROM (
        SELECT hash AS h
        FROM celo.transactions
        WHERE ("from" IN (SELECT w FROM aaw_w) OR to IN (SELECT w FROM aaw_w))
          AND block_date >= DATE '2026-08-01' AND block_date < DATE '2026-10-01'
        UNION
        SELECT hash
        FROM dune.celo.transactions_attributed
        WHERE block_date >= DATE '2026-08-01' AND block_date < DATE '2026-10-01'
          AND EXISTS (SELECT 1 FROM aaw_c c WHERE contains(split(multi_code, ','), c.code))
    )
),

or_tx AS (   -- Open Rails: CODE-ONLY, 6 Oct - 9 Nov (inclusive)
    SELECT count(DISTINCT hash) AS tx
    FROM dune.celo.transactions_attributed
    WHERE block_date >= DATE '2026-10-06' AND block_date <= DATE '2026-11-09'
      AND EXISTS (SELECT 1 FROM open_rails_c c WHERE contains(split(multi_code, ','), c.code))
),

-- Active agents = distinct codes with on-chain metric (builder-code hackathons)

defai_act AS (
    SELECT count(DISTINCT builder_code) AS active
    FROM dune.celo.agent_daily_code_metric
    WHERE on_allowlist AND hackathon = 'defai'
      AND day >= TIMESTAMP '2026-07-01' AND day < TIMESTAMP '2026-08-11'
),

aaw_act AS (
    SELECT count(DISTINCT builder_code) AS active
    FROM dune.celo.agent_daily_code_metric
    WHERE on_allowlist AND hackathon = 'agents_at_work'
),

or_act AS (
    SELECT count(DISTINCT builder_code) AS active
    FROM dune.celo.agent_daily_code_metric
    WHERE on_allowlist AND hackathon = 'A.O. Open Rails'
      AND day >= TIMESTAMP '2026-10-06' AND day < TIMESTAMP '2026-11-10'
),

-- Aligned volume: SUM(amount_usd) over DISTINCT transfers (unique_key) --------

pos_vol AS (
    SELECT round(sum(amount_usd), 2) AS vol
    FROM (
        SELECT unique_key, max(amount_usd) AS amount_usd
        FROM tokens_celo.transfers
        WHERE ("from" IN (SELECT w FROM pos_w) OR to IN (SELECT w FROM pos_w))
          AND block_date >= DATE '2026-05-01' AND block_date < DATE '2026-06-01'
        GROUP BY unique_key
    )
),

onc_vol AS (
    SELECT round(sum(amount_usd), 2) AS vol
    FROM (
        SELECT unique_key, max(amount_usd) AS amount_usd
        FROM tokens_celo.transfers
        WHERE ("from" IN (SELECT w FROM onc_w) OR to IN (SELECT w FROM onc_w))
          AND block_date >= DATE '2026-05-01' AND block_date < DATE '2026-06-16'
        GROUP BY unique_key
    )
),

defai_vol AS (   -- DeFAI: CODE-ONLY
    SELECT round(sum(amount_usd), 2) AS vol
    FROM (
        SELECT unique_key, max(amount_usd) AS amount_usd
        FROM dune.celo.transfers_attributed
        WHERE block_date >= DATE '2026-07-01' AND block_date < DATE '2026-08-11'
          AND EXISTS (SELECT 1 FROM defai_c c WHERE contains(split(multi_code, ','), c.code))
        GROUP BY unique_key
    )
),

aaw_vol AS (
    SELECT round(sum(amount_usd), 2) AS vol
    FROM (
        SELECT unique_key, max(amount_usd) AS amount_usd
        FROM (
            SELECT unique_key, amount_usd
            FROM tokens_celo.transfers
            WHERE ("from" IN (SELECT w FROM aaw_w) OR to IN (SELECT w FROM aaw_w))
              AND block_date >= DATE '2026-08-01' AND block_date < DATE '2026-10-01'
            UNION ALL
            SELECT unique_key, amount_usd
            FROM dune.celo.transfers_attributed
            WHERE block_date >= DATE '2026-08-01' AND block_date < DATE '2026-10-01'
              AND EXISTS (SELECT 1 FROM aaw_c c WHERE contains(split(multi_code, ','), c.code))
        )
        GROUP BY unique_key
    )
),

or_vol AS (   -- Open Rails: AUTHORITATIVE volume from query_8975671 (prices Ripio local
             -- stablecoins wARS/wBRL/cNGN/wCOP that Dune leaves unpriced; excludes gas-fee legs)
    SELECT round(sum(volume_usd), 2) AS vol
    FROM query_8975671
),

-- Users: inbound payers to an agent wallet UNION builder-code senders ---------

pos_u AS (
    SELECT count(DISTINCT u) AS users
    FROM (
        SELECT "from" AS u
        FROM tokens_celo.transfers
        WHERE to IN (SELECT w FROM pos_w)
          AND block_date >= DATE '2026-05-01' AND block_date < DATE '2026-06-01'
          AND "from" NOT IN (SELECT w FROM pos_w)
          AND "from" != 0x0000000000000000000000000000000000000000
    )
),

onc_u AS (
    SELECT count(DISTINCT u) AS users
    FROM (
        SELECT "from" AS u
        FROM tokens_celo.transfers
        WHERE to IN (SELECT w FROM onc_w)
          AND block_date >= DATE '2026-05-01' AND block_date < DATE '2026-06-16'
          AND "from" NOT IN (SELECT w FROM onc_w)
          AND "from" != 0x0000000000000000000000000000000000000000
    )
),

defai_u AS (   -- DeFAI: CODE-ONLY
    SELECT count(DISTINCT "from") AS users
    FROM dune.celo.transactions_attributed t
    WHERE t.block_date >= DATE '2026-07-01' AND t.block_date < DATE '2026-08-11'
      AND EXISTS (SELECT 1 FROM defai_c c WHERE contains(split(t.multi_code, ','), c.code))
),

aaw_u AS (
    SELECT count(DISTINCT u) AS users
    FROM (
        SELECT "from" AS u
        FROM tokens_celo.transfers
        WHERE to IN (SELECT w FROM aaw_w)
          AND block_date >= DATE '2026-08-01' AND block_date < DATE '2026-10-01'
          AND "from" NOT IN (SELECT w FROM aaw_w)
          AND "from" != 0x0000000000000000000000000000000000000000
        UNION
        SELECT "from"
        FROM dune.celo.transactions_attributed t
        WHERE t.block_date >= DATE '2026-08-01' AND t.block_date < DATE '2026-10-01'
          AND EXISTS (SELECT 1 FROM aaw_c c WHERE contains(split(t.multi_code, ','), c.code))
    )
),

or_u AS (   -- Open Rails: CODE-ONLY, 6 Oct - 9 Nov (inclusive)
    SELECT count(DISTINCT "from") AS users
    FROM dune.celo.transactions_attributed t
    WHERE t.block_date >= DATE '2026-10-06' AND t.block_date <= DATE '2026-11-09'
      AND EXISTS (SELECT 1 FROM open_rails_c c WHERE contains(split(t.multi_code, ','), c.code))
),

-- Agents Open for Business: tagged transactions in the window (CODE-ONLY) -----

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
),

-- On-chain fees (USD): only measurable for builder-code hackathons -----------

defai_fees AS (
    SELECT round(sum(chain_fees_usd), 2) AS f
    FROM dune.celo.agent_daily_code_metric
    WHERE on_allowlist AND hackathon = 'defai'
      AND day >= TIMESTAMP '2026-07-01' AND day < TIMESTAMP '2026-08-11'
),

aaw_fees AS (
    SELECT round(sum(chain_fees_usd), 2) AS f
    FROM dune.celo.agent_daily_code_metric
    WHERE on_allowlist AND hackathon = 'agents_at_work'
      AND day >= TIMESTAMP '2026-08-01' AND day < TIMESTAMP '2026-10-01'
),

or_fees AS (
    SELECT round(sum(chain_fees_usd), 2) AS f
    FROM dune.celo.agent_daily_code_metric
    WHERE on_allowlist AND hackathon = 'A.O. Open Rails'
      AND day >= TIMESTAMP '2026-10-06' AND day < TIMESTAMP '2026-11-10'
)

-- Final per-hackathon table --------------------------------------------------

SELECT
    1 AS seq,
    '1. Agents for Real World v1' AS hackathon,
    'Feb 2026' AS month,
    (SELECT count(DISTINCT projecttitle) FROM dune.celo.dataset_agent_hackathon_v1) AS registered,
    CAST((SELECT count_if(celo_txs_feb_2026 > 0) FROM dune.celo.dataset_agent_hackathon_v1) AS bigint) AS active,
    CAST((
        SELECT count(DISTINCT CASE
            WHEN githubrepositories LIKE '%github.com%'
                THEN lower(regexp_extract(githubrepositories, 'github\.com/([^/\s]+)', 1))
            ELSE lower(split_part(githubrepositories, '/', 1))
        END)
        FROM dune.celo.dataset_agent_hackathon_v1
    ) AS bigint) AS builders,
    CAST((SELECT sum(celo_txs_feb_2026) FROM dune.celo.dataset_agent_hackathon_v1) AS bigint) AS tx,
    CAST(NULL AS double) AS volume_usd,
    CAST(NULL AS bigint) AS users,
    CAST(NULL AS double) AS fees_usd

UNION ALL
SELECT
    2,
    '2. Agents for Real World v2',
    'Mar 2026',
    (SELECT count(DISTINCT projecttitle) FROM rw2),
    CAST((SELECT count_if(celo_txs_mar_2026 > 0) FROM rw2) AS bigint),
    CAST((
        SELECT count(DISTINCT CASE
            WHEN githubrepositories LIKE '%github.com%'
                THEN lower(regexp_extract(githubrepositories, 'github\.com/([^/\s]+)', 1))
            ELSE lower(split_part(githubrepositories, '/', 1))
        END)
        FROM rw2
    ) AS bigint),
    CAST((SELECT sum(celo_txs_mar_2026) FROM rw2) AS bigint),
    NULL,
    NULL,
    NULL

UNION ALL
SELECT
    3,
    '3. Proof of Ship AI Track',
    'May 2026',
    (SELECT count(DISTINCT CAST(agentid AS bigint)) FROM dune.celo.dataset_agents WHERE CAST(agentid AS bigint) IN (SELECT id FROM pos_ids)),
    CAST((SELECT active FROM pos_act) AS bigint),
    CAST((SELECT b FROM pos_reg) AS bigint),
    CAST((SELECT tx FROM pos_tx) AS bigint),
    (SELECT vol FROM pos_vol),
    CAST((SELECT users FROM pos_u) AS bigint),
    CAST(NULL AS double)

UNION ALL
SELECT
    4,
    '4. AI Hackathon (Onchain)',
    'May-Jun 2026',
    (SELECT count(*) FROM dune.celo.dataset_onchain_hackathon_submissions WHERE is_test = false AND duplicate_of IS NULL),
    CAST((SELECT active FROM onc_act) AS bigint),
    CAST((SELECT b FROM onc_reg) AS bigint),
    CAST((SELECT tx FROM onc_tx) AS bigint),
    (SELECT vol FROM onc_vol),
    CAST((SELECT users FROM onc_u) AS bigint),
    CAST(NULL AS double)

UNION ALL
SELECT
    5,
    '5. Synthesis Agentic',
    'Jul 2026',
    (SELECT count(DISTINCT project_slug) FROM dune.celo.dataset_synthesis_submissions),
    CAST(NULL AS bigint),
    CAST((
        SELECT count(DISTINCT CASE
            WHEN repo_url LIKE '%github.com%'
                THEN lower(regexp_extract(repo_url, 'github\.com/([^/\s]+)', 1))
            ELSE lower(split_part(repo_url, '/', 1))
        END)
        FROM dune.celo.dataset_synthesis_submissions
    ) AS bigint),
    NULL,
    NULL,
    NULL,
    NULL

UNION ALL
SELECT
    6,
    '6. Agentic Payments & DeFAI',
    'Jul-Aug 2026',
    (SELECT count(DISTINCT code) FROM dune.celo.dataset_agentic_defai_allowlist),
    CAST((SELECT active FROM defai_act) AS bigint),
    CAST((
        SELECT count(DISTINCT CASE
            WHEN github_repo LIKE '%github.com%'
                THEN lower(regexp_extract(github_repo, 'github\.com/([^/\s]+)', 1))
            ELSE lower(split_part(github_repo, '/', 1))
        END)
        FROM dune.celo.dataset_agentic_defai_allowlist
    ) AS bigint),
    CAST((SELECT tx FROM defai_tx) AS bigint),
    (SELECT vol FROM defai_vol),
    CAST((SELECT users FROM defai_u) AS bigint),
    (SELECT f FROM defai_fees)

UNION ALL
SELECT
    7,
    '7. Agents at Work',
    'Aug-Sep 2026',
    (SELECT count(DISTINCT code) FROM dune.celo.dataset_agents_at_work_allowlist),
    CAST((SELECT active FROM aaw_act) AS bigint),
    CAST((
        SELECT count(DISTINCT CASE
            WHEN github_repo LIKE '%github.com%'
                THEN lower(regexp_extract(github_repo, 'github\.com/([^/\s]+)', 1))
            ELSE lower(split_part(github_repo, '/', 1))
        END)
        FROM dune.celo.dataset_agents_at_work_allowlist
    ) AS bigint),
    CAST((SELECT tx FROM aaw_tx) AS bigint),
    (SELECT vol FROM aaw_vol),
    CAST((SELECT users FROM aaw_u) AS bigint),
    (SELECT f FROM aaw_fees)

UNION ALL
SELECT
    8,
    '8. Agents on Open Rails',
    'Oct-Nov 2026',   -- 6 Oct - 9 Nov
    (SELECT count(DISTINCT code) FROM query_8996000),
    CAST((SELECT active FROM or_act) AS bigint),
    CAST((SELECT count(DISTINCT builder_id) FROM query_8996029) AS bigint),
    CAST((SELECT tx FROM or_tx) AS bigint),
    (SELECT vol FROM or_vol),
    CAST((SELECT users FROM or_u) AS bigint),
    (SELECT f FROM or_fees)

UNION ALL
SELECT
    9,
    '9. Agents Open for Business',
    'Nov-Dec 2026',
    (SELECT count(*) FROM aob_c),
    CAST((SELECT active FROM aob_agg) AS bigint),
    CAST((SELECT count(DISTINCT builder_id) FROM dune.celo.result_agents_open_for_business_builders) AS bigint),
    CAST((SELECT tx FROM aob_agg) AS bigint),
    (SELECT vol FROM aob_vol),
    CAST((SELECT users FROM aob_agg) AS bigint),
    (SELECT f FROM aob_agg)

ORDER BY seq