#!/usr/bin/env python3
"""Read-only probe: can we tell, without reading conversation content, which recent threads ended
because the usage limit was hit?

Calls `thread/list` (local state DB only) and, for each thread, `thread/turns/list` with
`limit: 1` and `itemsView: "notLoaded"` (status + error only, no items). Prints only hashed ids,
timestamps, provider/source kinds, turn status and the error *code*. Titles, previews, cwd and
messages are discarded immediately and never printed or written.

Usage: python3 tools/probe_threads.py [--codex PATH] [--limit 20]
"""
from __future__ import annotations

import argparse
import collections
import datetime as dt
import json
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from probe_app_server import DEFAULT_CODEX, AppServer, short_hash  # noqa: E402


def ts(v):
    if v is None:
        return None
    if isinstance(v, (int, float)):
        return dt.datetime.fromtimestamp(v).astimezone().isoformat(timespec="minutes")
    return str(v)[:16]


def error_code(err):
    if not err:
        return None
    info = err.get("codexErrorInfo")
    if isinstance(info, str):
        return info
    if isinstance(info, dict):
        return next(iter(info.keys()), "object")
    return "message_only"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--codex", default=os.environ.get("QWS_CODEX", DEFAULT_CODEX))
    ap.add_argument("--limit", type=int, default=20)
    args = ap.parse_args()

    server = AppServer(args.codex)
    try:
        init = server.request("initialize", {"clientInfo": {"name": "smoo_probe", "title": "smoo thread probe", "version": "0.0.1"}})
        if "error" in init:
            print(json.dumps({"initializeError": init["error"]}))
            return 2
        server.send({"method": "initialized"})
        listed = server.request("thread/list", {"limit": args.limit, "useStateDbOnly": True}, timeout=30)
        if "error" in listed:
            print(json.dumps({"threadListError": {"code": listed["error"].get("code"), "message": str(listed["error"].get("message"))[:200]}}))
            return 3
        threads = (listed.get("result") or {}).get("data") or []
        print(f"threads returned: {len(threads)}")
        counts = collections.Counter()
        for t in threads:
            tid = t.get("id")
            status = (t.get("status") or {}).get("type")
            row = {
                "thread": short_hash(tid),
                "updatedAt": ts(t.get("updatedAt")),
                "provider": t.get("modelProvider"),
                "source": t.get("source") if isinstance(t.get("source"), str) else type(t.get("source")).__name__,
                "threadStatus": status,
            }
            turns = server.request("thread/turns/list", {"threadId": tid, "limit": 1, "itemsView": "notLoaded"}, timeout=30)
            if "error" in turns:
                row["turnsError"] = str(turns["error"].get("message"))[:80]
            else:
                data = (turns.get("result") or {}).get("data") or []
                if data:
                    last = data[0]
                    row["lastTurnStatus"] = last.get("status")
                    row["lastTurnError"] = error_code(last.get("error"))
                    row["lastTurnItems"] = len(last.get("items") or [])
                    row["lastTurnAt"] = ts(last.get("completedAt") or last.get("startedAt"))
                    counts[(last.get("status"), row["lastTurnError"])] += 1
                else:
                    row["lastTurnStatus"] = None
            print(json.dumps(row, ensure_ascii=False))
        print("summary (lastTurnStatus, errorCode) -> count:")
        for k, v in counts.most_common():
            print(f"  {k}: {v}")
    finally:
        server.close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
