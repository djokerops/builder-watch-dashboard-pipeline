"""Generate the on-chain metric SQL from the handle maps.

All metrics use the Builder Watchtower basis: agent wallet (sender OR recipient) UNION
builder-code, deduplicated -- tx by hash, volume by transfer unique_key, users by payer.
tx and users return project + team + grand ('ALL') rows via GROUPING SETS; volume is team
+ grand. Grand rows are program-wide DISTINCT totals, not a sum of the team rows.
"""
ZERO = "0x0000000000000000000000000000000000000000"

# Every handle carries its hackathon's metric window [sd, ed); the static `block_date >= start`
# floor (below) stays so block_date partition pruning still kicks in, and the per-handle
# `block_date >= sd AND block_date < ed` refines it (closed hackathons stop accruing at `ed`).


def _pwv(rows):   # (pid, team, wallet, sd, ed) -> VALUES
    return ",".join(f"({p},'{t}',0x{w},DATE '{s}',DATE '{e}')" for p, t, w, s, e in rows)


def _pcv(rows):   # (pid, team, code, sd, ed) -> VALUES
    return ",".join(f"({p},'{t}','{c}',DATE '{s}',DATE '{e}')" for p, t, c, s, e in rows)


def _team_wv(rows):   # (team, wallet, sd, ed) -> VALUES
    return ",".join(f"('{t}',0x{w},DATE '{s}',DATE '{e}')" for t, w, s, e in rows)


def _team_cv(rows):   # (team, code, sd, ed) -> VALUES
    return ",".join(f"('{t}','{c}',DATE '{s}',DATE '{e}')" for t, c, s, e in rows)


def tx_sql(h, start="2026-01-01"):
    return f"""WITH wmap(pid,team,wallet,sd,ed) AS (VALUES {_pwv(h['proj_wallet_win'])}),
cmap(pid,team,code,sd,ed) AS (VALUES {_pcv(h['proj_code_win'])}),
txu AS (
  SELECT m.pid, m.team, t.hash AS h FROM celo.transactions t JOIN wmap m ON t."from"=m.wallet WHERE t.block_date>=DATE '{start}' AND t.block_date>=m.sd AND t.block_date<m.ed
  UNION ALL
  SELECT m.pid, m.team, t.hash FROM celo.transactions t JOIN wmap m ON t.to=m.wallet WHERE t.block_date>=DATE '{start}' AND t.block_date>=m.sd AND t.block_date<m.ed
  UNION ALL
  SELECT m.pid, m.team, t.hash FROM dune.celo.transactions_attributed t JOIN cmap m ON contains(split(t.multi_code,','),m.code) WHERE t.block_date>=DATE '{start}' AND t.block_date>=m.sd AND t.block_date<m.ed
)
SELECT CAST(pid AS varchar) AS pid, COALESCE(team,'ALL') AS team, count(DISTINCT h) AS tx
FROM txu GROUP BY GROUPING SETS ((pid,team),(team),())"""


def users_sql(h, start="2026-01-01"):
    allw = ",".join("0x" + w for w in h["all_wallets"])
    return f"""WITH wmap(pid,team,wallet,sd,ed) AS (VALUES {_pwv(h['proj_wallet_win'])}),
cmap(pid,team,code,sd,ed) AS (VALUES {_pcv(h['proj_code_win'])}),
allw(wallet) AS (VALUES {allw}),
payers AS (
  SELECT m.pid, m.team, t."from" AS u FROM tokens_celo.transfers t JOIN wmap m ON t.to=m.wallet
    WHERE t.block_date>=DATE '{start}' AND t.block_date>=m.sd AND t.block_date<m.ed AND t."from" NOT IN (SELECT wallet FROM allw) AND t."from" != {ZERO}
  UNION ALL
  SELECT m.pid, m.team, t."from" FROM dune.celo.transactions_attributed t JOIN cmap m ON contains(split(t.multi_code,','),m.code)
    WHERE t.block_date>=DATE '{start}' AND t.block_date>=m.sd AND t.block_date<m.ed
)
SELECT CAST(pid AS varchar) AS pid, COALESCE(team,'ALL') AS team, count(DISTINCT u) AS users
FROM payers GROUP BY GROUPING SETS ((pid,team),(team),())"""


def volume_sql(h, start="2026-01-01"):
    """Team + grand volume (distinct transfers by unique_key). Split joins avoid a slow OR.
    Uses team_code_win_vol: codes whose volume comes from an external authoritative query
    (Open Rails -> query_8975671) are excluded here and added back in build.py."""
    return f"""WITH wmap(team,wallet,sd,ed) AS (VALUES {_team_wv(h['team_wallet_win'])}),
cmap(team,code,sd,ed) AS (VALUES {_team_cv(h['team_code_win_vol'])}),
tagged AS (
  SELECT m.team, t.unique_key AS uk, t.amount_usd AS amt FROM tokens_celo.transfers t JOIN wmap m ON t."from"=m.wallet WHERE t.block_date>=DATE '{start}' AND t.block_date>=m.sd AND t.block_date<m.ed
  UNION ALL
  SELECT m.team, t.unique_key, t.amount_usd FROM tokens_celo.transfers t JOIN wmap m ON t.to=m.wallet WHERE t.block_date>=DATE '{start}' AND t.block_date>=m.sd AND t.block_date<m.ed
  UNION ALL
  SELECT m.team, t.unique_key, t.amount_usd FROM dune.celo.transfers_attributed t JOIN cmap m ON contains(split(t.multi_code,','),m.code) WHERE t.block_date>=DATE '{start}' AND t.block_date>=m.sd AND t.block_date<m.ed
),
teamv AS (SELECT team, uk, max(amt) AS amt FROM tagged GROUP BY team, uk),
grand AS (SELECT uk, max(amt) AS amt FROM tagged GROUP BY uk)
SELECT team, round(sum(amt),2) AS vol FROM teamv GROUP BY team
UNION ALL SELECT 'ALL', round(sum(amt),2) FROM grand"""


def proj_volume_sql(h, start="2026-01-01"):
    """Per-project volume (distinct transfers by unique_key within each project).
    Excludes volume-source codes (Open Rails); those are set from query_8975671 in build.py."""
    return f"""WITH wmap(pid,wallet,sd,ed) AS (VALUES {','.join(f"({p},0x{w},DATE '{s}',DATE '{e}')" for p,_,w,s,e in h['proj_wallet_win'])}),
cmap(pid,code,sd,ed) AS (VALUES {','.join(f"({p},'{c}',DATE '{s}',DATE '{e}')" for p,_,c,s,e in h['proj_code_win_vol'])}),
tagged AS (
  SELECT m.pid, t.unique_key AS uk, t.amount_usd AS amt FROM tokens_celo.transfers t JOIN wmap m ON t."from"=m.wallet WHERE t.block_date>=DATE '{start}' AND t.block_date>=m.sd AND t.block_date<m.ed
  UNION ALL
  SELECT m.pid, t.unique_key, t.amount_usd FROM tokens_celo.transfers t JOIN wmap m ON t.to=m.wallet WHERE t.block_date>=DATE '{start}' AND t.block_date>=m.sd AND t.block_date<m.ed
  UNION ALL
  SELECT m.pid, t.unique_key, t.amount_usd FROM dune.celo.transfers_attributed t JOIN cmap m ON contains(split(t.multi_code,','),m.code) WHERE t.block_date>=DATE '{start}' AND t.block_date>=m.sd AND t.block_date<m.ed
),
dedup AS (SELECT pid, uk, max(amt) AS amt FROM tagged GROUP BY pid, uk)
SELECT CAST(pid AS varchar) AS pid, round(sum(amt),2) AS vol FROM dedup GROUP BY pid"""


def status_sql(h, start="2026-01-01"):
    """Per-team wallet recency: last tx date and tx count in the last 30 days.
    Recency is deliberately UNBOUNDED (it measures who is still active now), so it ignores the
    per-hackathon windows and just uses each team's distinct wallets."""
    pairs = sorted({(t, w) for (t, w, s, e) in h["team_wallet_win"]})
    wv = ",".join(f"('{t}',0x{w})" for t, w in pairs)
    return f"""WITH wmap(team,wallet) AS (VALUES {wv}),
tx AS (
  SELECT m.team, t.block_date AS d FROM celo.transactions t JOIN wmap m ON t."from"=m.wallet WHERE t.block_date>=DATE '{start}'
  UNION ALL
  SELECT m.team, t.block_date FROM celo.transactions t JOIN wmap m ON t.to=m.wallet WHERE t.block_date>=DATE '{start}'
)
SELECT team, CAST(max(d) AS varchar) AS last_tx,
       count_if(d >= date_add('day', -30, current_date)) AS txs_30d
FROM tx GROUP BY team"""


def code_metric_filter(h):
    """Rows of dune.celo.agent_daily_code_metric to read: allowlisted rows, plus the 'unlisted' rows of
    codes from hackathons that are not allowlisted there (code_metric_hackathon: unlisted, e.g. AOB)."""
    unl = ",".join("'" + c + "'" for c in h.get("unlisted_codes") or [])
    if not unl:
        return "on_allowlist"
    return f"(on_allowlist OR (hackathon = 'unlisted' AND builder_code IN ({unl})))"


def code_status_sql(h):
    codes = ",".join("'" + c + "'" for c in h["all_codes"])
    if not codes:
        return None
    return f"""SELECT builder_code AS code, CAST(max(day) AS varchar) AS last_day,
       coalesce(sum(CASE WHEN day >= date_add('day', -30, current_timestamp) THEN tx_count END),0) AS tx_30d
FROM dune.celo.agent_daily_code_metric WHERE {code_metric_filter(h)} AND builder_code IN ({codes}) GROUP BY 1"""


def fees_sql(h):
    codes = ",".join("'" + c + "'" for c in h["all_codes"])
    if not codes:
        return None
    return f"""SELECT builder_code AS code, round(sum(chain_fees_usd),2) AS fees
FROM dune.celo.agent_daily_code_metric WHERE {code_metric_filter(h)} AND builder_code IN ({codes}) GROUP BY 1"""
