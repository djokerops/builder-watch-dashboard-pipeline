-- ============================================================================
-- CELO AGENT-HACKATHON OVERVIEW  (consolidated, self-maintaining)
-- One row per hackathon, chronological. Aligned to Builder Watchtower methodology:
--   tx     = DISTINCT on-chain tx hashes, agent wallet (sender OR recipient) UNION builder-code, deduped
--   volume = SUM(amount_usd) over DISTINCT transfers (by unique_key), wallet UNION code
--   users  = distinct external payers: inbound to an agent wallet UNION builder-code senders
-- Dev payout wallets (Real World recipient/payout) are NOT agent wallets -> excluded everywhere.
-- Each hackathon is bounded to its own active window:
--   PoS = Apr, Onchain = May, DeFAI = Jul-Aug, AaW = Aug-Sep, Open Rails = Oct-Nov 2026.
-- Rows still overlap where hackathons ran concurrently (DeFAI & AaW both active in August)
-- and so do not sum exactly to the deduped program totals.
-- DeFAI/AaW handles read live from the allowlist tables; only PoS/Onchain agent-id lists are embedded.
-- Agents on Open Rails is CODE-ONLY (live Loops API via query_8996000); its agent wallets
-- include high-volume personal addresses, so its metrics use builder codes only.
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

defai_w AS (
    SELECT DISTINCT wallet AS w
    FROM dune.celo.dataset_agentic_defai_allowlist
    WHERE wallet IS NOT NULL
      AND wallet != 0x0000000000000000000000000000000000000000
),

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
      AND block_date >= DATE '2026-04-01' AND block_date < DATE '2026-05-01'
),

pos_act AS (
    SELECT count(DISTINCT "from") AS active
    FROM celo.transactions
    WHERE "from" IN (SELECT w FROM pos_w)
      AND block_date >= DATE '2026-04-01' AND block_date < DATE '2026-05-01'
),

onc_tx AS (
    SELECT count(DISTINCT hash) AS tx
    FROM celo.transactions
    WHERE ("from" IN (SELECT w FROM onc_w) OR to IN (SELECT w FROM onc_w))
      AND block_date >= DATE '2026-05-01' AND block_date < DATE '2026-06-01'
),

onc_act AS (
    SELECT count(DISTINCT "from") AS active
    FROM celo.transactions
    WHERE "from" IN (SELECT w FROM onc_w)
      AND block_date >= DATE '2026-05-01' AND block_date < DATE '2026-06-01'
),

defai_tx AS (
    SELECT count(DISTINCT h) AS tx
    FROM (
        SELECT hash AS h
        FROM celo.transactions
        WHERE ("from" IN (SELECT w FROM defai_w) OR to IN (SELECT w FROM defai_w))
          AND block_date >= DATE '2026-07-01' AND block_date < DATE '2026-09-01'
        UNION
        SELECT hash
        FROM dune.celo.transactions_attributed
        WHERE block_date >= DATE '2026-07-01' AND block_date < DATE '2026-09-01'
          AND EXISTS (SELECT 1 FROM defai_c c WHERE contains(split(multi_code, ','), c.code))
    )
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

or_tx AS (   -- Open Rails: CODE-ONLY
    SELECT count(DISTINCT hash) AS tx
    FROM dune.celo.transactions_attributed
    WHERE block_date >= DATE '2026-10-06' AND block_date < DATE '2026-11-10'
      AND EXISTS (SELECT 1 FROM open_rails_c c WHERE contains(split(multi_code, ','), c.code))
),

-- Active agents = distinct codes with on-chain metric (builder-code hackathons)

defai_act AS (
    SELECT count(DISTINCT builder_code) AS active
    FROM dune.celo.agent_daily_code_metric
    WHERE on_allowlist AND hackathon = 'defai'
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
),

-- Aligned volume: SUM(amount_usd) over DISTINCT transfers (unique_key) --------

pos_vol AS (
    SELECT round(sum(amount_usd), 2) AS vol
    FROM (
        SELECT unique_key, max(amount_usd) AS amount_usd
        FROM tokens_celo.transfers
        WHERE ("from" IN (SELECT w FROM pos_w) OR to IN (SELECT w FROM pos_w))
          AND block_date >= DATE '2026-04-01' AND block_date < DATE '2026-05-01'
        GROUP BY unique_key
    )
),

onc_vol AS (
    SELECT round(sum(amount_usd), 2) AS vol
    FROM (
        SELECT unique_key, max(amount_usd) AS amount_usd
        FROM tokens_celo.transfers
        WHERE ("from" IN (SELECT w FROM onc_w) OR to IN (SELECT w FROM onc_w))
          AND block_date >= DATE '2026-05-01' AND block_date < DATE '2026-06-01'
        GROUP BY unique_key
    )
),

defai_vol AS (
    SELECT round(sum(amount_usd), 2) AS vol
    FROM (
        SELECT unique_key, max(amount_usd) AS amount_usd
        FROM (
            SELECT unique_key, amount_usd
            FROM tokens_celo.transfers
            WHERE ("from" IN (SELECT w FROM defai_w) OR to IN (SELECT w FROM defai_w))
              AND block_date >= DATE '2026-07-01' AND block_date < DATE '2026-09-01'
            UNION ALL
            SELECT unique_key, amount_usd
            FROM dune.celo.transfers_attributed
            WHERE block_date >= DATE '2026-07-01' AND block_date < DATE '2026-09-01'
              AND EXISTS (SELECT 1 FROM defai_c c WHERE contains(split(multi_code, ','), c.code))
        )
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

or_vol AS (   -- Open Rails: CODE-ONLY
    SELECT round(sum(amount_usd), 2) AS vol
    FROM (
        SELECT unique_key, max(amount_usd) AS amount_usd
        FROM dune.celo.transfers_attributed
        WHERE block_date >= DATE '2026-10-06' AND block_date < DATE '2026-11-10'
          AND EXISTS (SELECT 1 FROM open_rails_c c WHERE contains(split(multi_code, ','), c.code))
        GROUP BY unique_key
    )
),

-- Users: inbound payers to an agent wallet UNION builder-code senders ---------

pos_u AS (
    SELECT count(DISTINCT u) AS users
    FROM (
        SELECT "from" AS u
        FROM tokens_celo.transfers
        WHERE to IN (SELECT w FROM pos_w)
          AND block_date >= DATE '2026-04-01' AND block_date < DATE '2026-05-01'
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
          AND block_date >= DATE '2026-05-01' AND block_date < DATE '2026-06-01'
          AND "from" NOT IN (SELECT w FROM onc_w)
          AND "from" != 0x0000000000000000000000000000000000000000
    )
),

defai_u AS (
    SELECT count(DISTINCT u) AS users
    FROM (
        SELECT "from" AS u
        FROM tokens_celo.transfers
        WHERE to IN (SELECT w FROM defai_w)
          AND block_date >= DATE '2026-07-01' AND block_date < DATE '2026-09-01'
          AND "from" NOT IN (SELECT w FROM defai_w)
          AND "from" != 0x0000000000000000000000000000000000000000
        UNION
        SELECT "from"
        FROM dune.celo.transactions_attributed t
        WHERE t.block_date >= DATE '2026-07-01' AND t.block_date < DATE '2026-09-01'
          AND EXISTS (SELECT 1 FROM defai_c c WHERE contains(split(t.multi_code, ','), c.code))
    )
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

or_u AS (   -- Open Rails: CODE-ONLY
    SELECT count(DISTINCT "from") AS users
    FROM dune.celo.transactions_attributed t
    WHERE t.block_date >= DATE '2026-10-06' AND t.block_date < DATE '2026-11-10'
      AND EXISTS (SELECT 1 FROM open_rails_c c WHERE contains(split(t.multi_code, ','), c.code))
),

-- On-chain fees (USD): only measurable for builder-code hackathons -----------

defai_fees AS (
    SELECT round(sum(chain_fees_usd), 2) AS f
    FROM dune.celo.agent_daily_code_metric
    WHERE on_allowlist AND hackathon = 'defai'
      AND day >= TIMESTAMP '2026-07-01' AND day < TIMESTAMP '2026-09-01'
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
    (SELECT count(DISTINCT projecttitle) FROM dune.celo.dataset_agents_real_world_v2),
    CAST((SELECT count_if(celo_txs_mar_2026 > 0) FROM dune.celo.dataset_agents_real_world_v2) AS bigint),
    CAST((
        SELECT count(DISTINCT CASE
            WHEN githubrepositories LIKE '%github.com%'
                THEN lower(regexp_extract(githubrepositories, 'github\.com/([^/\s]+)', 1))
            ELSE lower(split_part(githubrepositories, '/', 1))
        END)
        FROM dune.celo.dataset_agents_real_world_v2
    ) AS bigint),
    CAST((SELECT sum(celo_txs_mar_2026) FROM dune.celo.dataset_agents_real_world_v2) AS bigint),
    NULL,
    NULL,
    NULL

UNION ALL
SELECT
    3,
    '3. Proof of Ship AI Track',
    'Apr 2026',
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
    'May 2026',
    (SELECT count(DISTINCT CAST(agentid AS bigint)) FROM dune.celo.dataset_agents WHERE CAST(agentid AS bigint) IN (SELECT id FROM onc_ids)),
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
    'Oct-Nov 2026',
    (SELECT count(DISTINCT code) FROM query_8996000),
    CAST((SELECT active FROM or_act) AS bigint),
    CAST((
        SELECT count(DISTINCT CASE
            WHEN repo_url LIKE '%github.com%'
                THEN lower(regexp_extract(repo_url, 'github\.com/([^/\s]+)', 1))
            ELSE lower(split_part(repo_url, '/', 1))
        END)
        FROM query_8996000 WHERE repo_url IS NOT NULL AND repo_url != ''
    ) AS bigint),
    CAST((SELECT tx FROM or_tx) AS bigint),
    (SELECT vol FROM or_vol),
    CAST((SELECT users FROM or_u) AS bigint),
    (SELECT f FROM or_fees)

ORDER BY seq
