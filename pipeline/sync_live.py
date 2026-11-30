"""Append new submissions of live-feed hackathons to the committed seed (run by the daily CI).

Every hackathon in config/hackathons.yml with `auto_sync: true` (a Loops live feed via `source_query`)
is re-read and only projects whose code is not yet in data/projects.json are added, matched to
existing teams exactly as `python -m pipeline.add_hackathon <id> --sync` does. Team ids already in
the seed never change. The workflow commits data/ back to the repo when anything was added.

  python -m pipeline.sync_live
"""
from . import handles as H
from . import add_hackathon


def main():
    cfg = H.load_config()
    live = [hk["id"] for hk in cfg["hackathons"] if hk.get("auto_sync") and hk.get("source_query")]
    if not live:
        print("no auto_sync hackathons")
        return
    for hid in live:
        print(f"syncing {hid} ...", flush=True)
        add_hackathon.main(hid, sync=True)


if __name__ == "__main__":
    main()
