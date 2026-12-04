"""Map the AI Hackathon (Onchain) submission list (data/onchain_submissions_2026-06.csv) to ERC-8004 agents
and to existing team_ids. Prints the mapping; --write rewrites the onchain rows in data/projects.json.

Agent ids per submission = ids quoted in the submission + ids matched by registry name / agent wallet
(MATCHED below, verified by hand on 2026-12-04). Sepolia-only ids (338, 351) are dropped: on mainnet those
ids belong to unrelated agents.
"""
import csv, json, os, re, sys
sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
from pipeline.dune_client import run_sql
from pipeline.add_hackathon import norm, repo_key, wnorm

HERE = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DATA = os.path.join(HERE, "data")

# submission n -> extra mainnet agent ids found by registry name / agent wallet (not quoted in the submission)
MATCHED = {9: [9188], 51: [9186], 12: [9225], 13: [9196], 20: [9239], 22: [9222], 23: [9300], 25: [9209],
           28: [9223], 41: [9231], 42: [9268], 49: [9230], 55: [9146], 67: [9228], 52: [9393], 62: [9395]}
SEPOLIA_ONLY_IDS = {338, 351}


def load():
    subs = [r for r in csv.DictReader(open(os.path.join(DATA, "onchain_submissions_2026-06.csv")))
            if r["is_test"] != "true" and not r["duplicate_of"]]
    for r in subs:
        n = int(r["n"])
        ids = [int(x) for x in r["agent_ids"].split(",") if x.strip()] + MATCHED.get(n, [])
        r["ids"] = sorted({i for i in ids if i not in SEPOLIA_ONLY_IDS})
    all_ids = sorted({i for r in subs for i in r["ids"]})
    reg = {int(x["agentid"]): x for x in run_sql(
        f"SELECT agentid, agentname, agentwallet FROM dune.celo.dataset_agents WHERE agentid IN ({','.join(map(str, all_ids))})")}
    return subs, reg


def main(write=False):
    subs, reg = load()
    projects = json.load(open(os.path.join(DATA, "projects.json")))
    old = [p for p in projects if p["hackathon_id"] == "onchain"]
    teams = json.load(open(os.path.join(DATA, "team_registry.json")))
    by_wallet = {w: t for t, i in teams.items() for w in i.get("wallets", [])}
    by_repo = {}
    for p in projects:
        rk = repo_key(p.get("github") or (p.get("meta") or {}).get("url"))
        if rk:
            by_repo.setdefault(rk, p["team_id"])
    by_name = {}
    for t, i in teams.items():
        by_name.setdefault(norm(i["name"]), t)

    rows, used_old = [], set()
    for r in subs:
        wallets = []
        for i in r["ids"]:
            w = wnorm(str((reg.get(i) or {}).get("agentwallet") or ""))
            if w and w not in wallets:
                wallets.append(w)
        # the existing onchain row for this project (by wallet, else name / agent_<id> placeholder)
        prev = None
        for p in old:
            if set(p["wallets"]) & set(wallets) or norm(p["project_name"]) in (norm(r["project_name"]),) \
               or p["project_name"] in [f"agent_{i}" for i in r["ids"]]:
                prev = p
                break
        if prev:
            used_old.add(id(prev))
            for w in prev["wallets"]:
                if w not in wallets:
                    wallets.append(w)
        tid = prev["team_id"] if prev else None
        how = "existing onchain row" if prev else ""
        if not tid:
            for w in wallets:
                if w in by_wallet:
                    tid, how = by_wallet[w], "wallet"; break
        rk = repo_key(r["github_repo"])
        if not tid and rk in by_repo:
            tid, how = by_repo[rk], "repo"
        if not tid and norm(r["team"] or r["project_name"]) in by_name and (r["team"] or "").lower() not in ("solo", ""):
            tid, how = by_name[norm(r["team"])], "team name"
        if not tid and norm(r["project_name"]) in by_name:
            tid, how = by_name[norm(r["project_name"])], "project name"
        rows.append((r, tid, how, wallets, prev))

    dropped = [p for p in old if id(p) not in used_old]
    for r, tid, how, wallets, prev in rows:
        print(f"{r['n']:>3} {r['project_name'][:28]:28} ids={r['ids']} team={tid or 'NEW'} ({how}) "
              f"wallets={len(wallets)} prev={prev['project_name'] if prev else '-'}")
    print("\nold onchain rows with no submission:", [(p["team_id"], p["project_name"]) for p in dropped])
    if not write:
        return

    def next_id():
        return f"T{max(int(t[1:]) for t in teams) + 1:03d}"

    new_rows = []
    for r, tid, how, wallets, prev in rows:
        name = r["project_name"]
        if not tid:
            tid = next_id()
            teams[tid] = {"name": name, "codes": [], "wallets": []}
        for w in wallets:
            if w not in teams[tid]["wallets"]:
                teams[tid]["wallets"].append(w)
        meta = dict(prev["meta"]) if prev else {
            "team": teams[tid]["name"], "total_hackathons": "", "use_case": "", "tracks": "", "status": "",
            "score": "", "tx_count": "", "dev_commits_mar": "", "dev_prs_mar": "", "milestones_done": "",
            "milestones_total": "", "url": "", "description": "", "uc_source": ""}
        meta["url"] = r["github_repo"]
        meta["tracks"] = r["tracks"]
        new_rows.append({
            "team_id": tid, "hackathon_id": "onchain", "project_name": name,
            "team_name": teams[tid]["name"], "use_case": prev["use_case"] if prev else "",
            "github": r["github_repo"], "code": "", "wallets": wallets, "builder_ids": [],
            "src_tx": None, "meta": meta, "agent_ids": r["ids"], "submission_n": int(r["n"]),
        })
    out = []
    inserted = False
    for p in projects:
        if p["hackathon_id"] == "onchain":
            if not inserted:
                out.extend(new_rows); inserted = True
            continue
        out.append(p)
    json.dump(out, open(os.path.join(DATA, "projects.json"), "w"), indent=1)
    json.dump(teams, open(os.path.join(DATA, "team_registry.json"), "w"), indent=1)
    print(f"wrote {len(new_rows)} onchain rows (was {len(old)})")


if __name__ == "__main__":
    main(write="--write" in sys.argv)
