"""Load a new hackathon's submissions into the committed seed, keeping team_ids stable.

Usage:  python -m pipeline.add_hackathon <hackathon_id>          (id must already exist in config/hackathons.yml)
        python -m pipeline.add_hackathon <hackathon_id> --sync   (hackathon already loaded: append only projects
                                                                   not yet in the seed. Live feeds dedupe by code,
                                                                   backfill builder_ids, and replace placeholder names
                                                                   (name == code) once Loops has a published name;
                                                                   erc8004 dedupes by agent wallet, so adding agent_ids
                                                                   to the config and syncing picks them up;
                                                                   project_submission dedupes by project name)

It pulls the hackathon's rows from its Dune source table, turns each into a project, matches
it to an existing team (shared code / wallet, then a shared Loops builder_id, then repo, else
normalised name), and only mints a NEW team_id for genuinely new teams. Appends to
data/projects.json and updates data/team_registry.json. Review the diff before committing.
"""
import os, re, json, sys
from . import handles as H
from .dune_client import run_sql

HERE = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DATA = os.path.join(HERE, "data")
EX_SUFFIX = {"0000000000000000000000000000000000000000", "8004a169fb4a3325136eb29fa0ceb6d2e539a432"}


def norm(s):
    return re.sub(r"[^a-z0-9]+", "", (s or "").lower())


def repo_key(u):
    """github.com/owner/repo (or gitlab) -> 'owner/repo', else None. Used to match returning builders."""
    m = re.search(r"(?:github|gitlab)\.com[:/]+([^/\s]+)/([^/\s#?]+)", (u or "").lower())
    return f"{m.group(1)}/{re.sub(r'.git$', '', m.group(2))}" if m else None


def wnorm(w):
    m = re.search(r"([0-9a-f]{40})", (w or "").lower())
    w = m.group(1) if m else ""
    return "" if w in EX_SUFFIX else w


def _fetch_rows(hk):
    # Live-feed hackathons (e.g. Open Rails): rows come from a private saved query, not a dataset
    # table. code_only -> never carry wallets (agent wallets are personal/whale addresses).
    if hk.get("source_query"):
        c = hk["columns"]
        cols = [f"{c['code']} AS code",
                f"{c.get('project', 'project_name')} AS project",
                f"{c.get('github', 'repo_url')} AS github"]
        if c.get("builder_ids"):
            cols.append(f"{c['builder_ids']} AS builder_ids")
        rows = run_sql(f"SELECT {', '.join(cols)} FROM query_{hk['source_query']}")
        out = []
        for r in rows:
            code = (r.get("code") or "").strip()
            if not code:
                continue
            # Unnamed submissions fall back to their (unique) code as identity, so they don't
            # all collapse onto one team via norm("") == "".
            name = (r.get("project") or "").strip() or code
            bids = [b.strip() for b in str(r.get("builder_ids") or "").split(",") if b.strip()]
            out.append({"project": name, "team_name": name, "github": r.get("github") or "",
                        "code": code, "wallets": [], "builder_ids": bids})
        return out
    t = hk["type"]
    if t == "project_submission":
        c = hk["columns"]
        rows = run_sql(f"SELECT {c['project']} AS project, {c['github']} AS github FROM {hk['table']}")
        return [{"project": r["project"], "team_name": r["project"], "github": r.get("github") or "",
                 "code": "", "wallets": []} for r in rows if r.get("project")]
    if t == "erc8004":
        ids = ",".join(str(i) for i in hk["agent_ids"])
        rows = run_sql(f"SELECT agentname, agentwallet FROM {hk['registry_table']} "
                       f"WHERE CAST(agentid AS bigint) IN ({ids})")
        out = []
        for r in rows:
            w = wnorm(str(r.get("agentwallet") or ""))
            out.append({"project": r.get("agentname") or "", "team_name": r.get("agentname") or "",
                        "github": "", "code": "", "wallets": [w] if w else []})
        return out
    if t == "builder_code":
        c = hk["columns"]
        cols = [f"{c['code']} AS code", f"{c['wallet']} AS wallet", f"{c['team']} AS team",
                f"{c.get('github', 'NULL')} AS github"]
        if "other_wallets" in c:
            cols.append(f"{c['other_wallets']} AS other_wallets")
        if "project" in c:
            cols.append(f"{c['project']} AS project")
        rows = run_sql(f"SELECT {', '.join(cols)} FROM {hk['table']}")
        out = []
        for r in rows:
            ws = [wnorm(str(r.get("wallet") or ""))]
            for x in re.split(r"[,\s]+", str(r.get("other_wallets") or "")):
                ws.append(wnorm(x))
            out.append({"project": r.get("project") or r.get("team") or "",
                        "team_name": r.get("team") or "", "github": r.get("github") or "",
                        "code": (r.get("code") or "").strip(), "wallets": [w for w in ws if w]})
        return out
    raise SystemExit(f"unknown hackathon type: {t}")


def _extra_rows(hk):
    """Projects missing from a hackathon's source table but confirmed elsewhere (e.g. announced
    winners), listed under `extra_projects` in the config. `team_id` pins the team explicitly."""
    out = []
    for e in hk.get("extra_projects") or []:
        out.append({"project": e["project"], "team_name": e["project"], "github": e.get("github") or "",
                    "code": "", "wallets": [wnorm(w) for w in e.get("wallets") or [] if wnorm(w)],
                    "team_id": e.get("team_id")})
    return out


def main(hid, sync=False):
    cfg = H.load_config()
    hk = next((x for x in cfg["hackathons"] if x["id"] == hid), None)
    if not hk:
        raise SystemExit(f"'{hid}' not found in config/hackathons.yml -- add the block first.")

    projects = H.load_projects()
    reg = json.load(open(os.path.join(DATA, "team_registry.json")))
    existing = [p for p in projects if p["hackathon_id"] == hid]
    if existing and not sync:
        print(f"warning: projects for '{hid}' already present; this will append duplicates. Aborting. "
              f"(Use --sync for a live-feed hackathon to add only new codes.)")
        return
    fetched = _fetch_rows(hk) + _extra_rows(hk)
    renamed = 0
    if sync and hk.get("source_query"):
        # backfill builder_ids on rows loaded earlier, then keep only codes not yet in the seed
        by_code_row = {r["code"]: r for r in fetched}
        for p in existing:
            r = by_code_row.get(p.get("code"))
            if not r:
                continue
            p["builder_ids"] = r.get("builder_ids") or []
            # a project loaded before it was published carries its code as a placeholder name;
            # take the real name once Loops has one (on the project, its team and the registry)
            if p["project_name"] == p["code"] and r["project"] != r["code"]:
                p["project_name"] = r["project"]
                info = reg.get(p["team_id"]) or {}
                if info.get("name") == p["code"]:
                    info["name"] = r["project"]
                renamed += 1
        have = {p.get("code") for p in existing}
        fetched = [r for r in fetched if r["code"] not in have]
    elif sync:
        have_w = {w for p in existing for w in p.get("wallets") or []}
        have_n = {norm(p["project_name"]) for p in existing}
        fetched = [r for r in fetched
                   if not (set(r["wallets"]) & have_w) and norm(r["project"]) not in have_n]

    # lookup: handle -> existing team_id, name -> existing team_id
    by_code, by_wallet, by_name = {}, {}, {}
    for tid, info in reg.items():
        for c in info.get("codes", []):
            by_code[c] = tid
        for w in info.get("wallets", []):
            by_wallet[w] = tid
        by_name.setdefault(norm(info["name"]), tid)

    # repo -> existing team_id, from prior project github/repo URLs (returning-builder signal)
    by_repo = {}
    for p in projects:
        rk = repo_key(p.get("github") or (p.get("meta") or {}).get("url"))
        if rk:
            by_repo.setdefault(rk, p["team_id"])

    # Loops builder_id -> existing team_id (the id is stable across Loops hackathons, e.g. a builder
    # from Agents on Open Rails who joins Agents Open for Business). Earliest project wins.
    by_builder = {}
    for p in projects:
        for b in p.get("builder_ids") or []:
            by_builder.setdefault(b, p["team_id"])

    def next_id():
        n = max((int(t[1:]) for t in reg), default=0) + 1
        return f"T{n:03d}"

    added_rows, new_teams = [], 0
    for r in fetched:
        tid = r.get("team_id")
        if not tid and r["code"] and r["code"] in by_code:
            tid = by_code[r["code"]]
        if not tid:
            for w in r["wallets"]:
                if w in by_wallet:
                    tid = by_wallet[w]; break
        if not tid:
            for b in r.get("builder_ids") or []:
                if b in by_builder:
                    tid = by_builder[b]; break
        rk = repo_key(r["github"])
        if not tid and rk and rk in by_repo:
            tid = by_repo[rk]
        if not tid and norm(r["team_name"]) in by_name:
            tid = by_name[norm(r["team_name"])]
        if not tid:
            tid = next_id(); new_teams += 1
            reg[tid] = {"name": r["team_name"], "codes": [], "wallets": []}
            by_name[norm(r["team_name"])] = tid
        if rk:
            by_repo.setdefault(rk, tid)
        for b in r.get("builder_ids") or []:
            by_builder.setdefault(b, tid)
        # update registry handles
        if r["code"] and r["code"] not in reg[tid]["codes"]:
            reg[tid]["codes"].append(r["code"]); by_code[r["code"]] = tid
        for w in r["wallets"]:
            if w not in reg[tid]["wallets"]:
                reg[tid]["wallets"].append(w); by_wallet[w] = tid
        added_rows.append({
            "team_id": tid, "hackathon_id": hid, "project_name": r["project"],
            "team_name": reg[tid]["name"], "use_case": "", "github": r["github"],
            "code": r["code"], "wallets": r["wallets"], "builder_ids": r.get("builder_ids") or [],
            "src_tx": None,
            "meta": {"team": reg[tid]["name"], "total_hackathons": "", "use_case": "", "tracks": "",
                     "status": "", "score": "", "tx_count": "", "dev_commits_mar": "", "dev_prs_mar": "",
                     "milestones_done": "", "milestones_total": "", "url": r["github"],
                     "description": "", "uc_source": ""},
        })

    projects.extend(added_rows)
    if renamed:
        # keep every row's team_name in step with a renamed registry entry
        for p in projects:
            info = reg.get(p["team_id"]) or {}
            n, tn = info.get("name"), p.get("team_name")
            if n and tn != n and (not tn or tn in info.get("codes", [])):
                p["team_name"] = n
                if isinstance(p.get("meta"), dict):
                    p["meta"]["team"] = n
    json.dump(projects, open(os.path.join(DATA, "projects.json"), "w"), indent=1)
    json.dump(reg, open(os.path.join(DATA, "team_registry.json"), "w"), indent=1)
    print(f"added {len(added_rows)} projects for '{hid}' ({new_teams} new teams); "
          f"{renamed} placeholder names replaced. "
          f"Review use_case fields (left blank) and commit data/.")


if __name__ == "__main__":
    args = [a for a in sys.argv[1:] if a != "--sync"]
    if len(args) != 1:
        raise SystemExit("usage: python -m pipeline.add_hackathon <hackathon_id> [--sync]")
    main(args[0], sync="--sync" in sys.argv[1:])
