#!/usr/bin/env python3
"""Read-only probe of the Codex app-server account / rate-limit surface.

Spawns `codex app-server` over stdio, sends `initialize`, `account/read`
and `account/rateLimits/read`, prints an allow-listed, redacted summary and exits.

Never calls model endpoints, `account/rateLimitResetCredit/consume`, login/logout
or any config write. Identity fields are replaced by a short salted hash so two
reads can be compared without exposing the account.

Usage:
  python3 tools/probe_app_server.py [--codex PATH] [--samples N --interval SEC] [--jsonl OUT]
"""
from __future__ import annotations

import argparse
import datetime as dt
import hashlib
import json
import os
import select
import subprocess
import sys
import time

DEFAULT_CODEX = "/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin/codex"
# Keep probe hashes comparable with earlier samples; this is separate from the app's install salt.
SALT = b"qws-local-probe"


def short_hash(value):
    if not value:
        return None
    return hashlib.sha256(SALT + str(value).encode()).hexdigest()[:10]


def fmt_ts(ts):
    if ts is None:
        return None
    return dt.datetime.fromtimestamp(ts).astimezone().isoformat(timespec="seconds")


class AppServer:
    def __init__(self, codex: str):
        self.proc = subprocess.Popen(
            [codex, "app-server"],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            bufsize=1,
        )
        self.next_id = 1
        self.notifications = []

    def send(self, obj):
        self.proc.stdin.write(json.dumps(obj) + "\n")
        self.proc.stdin.flush()

    def request(self, method, params=None, timeout=20.0):
        rid = self.next_id
        self.next_id += 1
        msg = {"id": rid, "method": method}
        if params is not None:
            msg["params"] = params
        self.send(msg)
        deadline = time.time() + timeout
        while time.time() < deadline:
            r, _, _ = select.select([self.proc.stdout], [], [], max(0.0, deadline - time.time()))
            if not r:
                break
            line = self.proc.stdout.readline()
            if not line:
                break
            try:
                obj = json.loads(line)
            except json.JSONDecodeError:
                continue
            if obj.get("id") == rid and ("result" in obj or "error" in obj):
                return obj
            if "method" in obj and "id" not in obj:
                self.notifications.append(obj.get("method"))
            elif "method" in obj and "id" in obj:
                # Server-initiated request: decline anything we did not ask for.
                self.send({"id": obj["id"], "error": {"code": -32601, "message": "not supported by probe"}})
        return {"error": {"code": "timeout", "message": f"{method} timed out"}}

    def close(self):
        try:
            self.proc.stdin.close()
        except Exception:
            pass
        try:
            self.proc.terminate()
            self.proc.wait(timeout=5)
        except Exception:
            self.proc.kill()


def summarize_window(w):
    if w is None:
        return None
    return {
        "usedPercent": w.get("usedPercent"),
        "windowDurationMins": w.get("windowDurationMins"),
        "resetsAt": w.get("resetsAt"),
        "resetsAtLocal": fmt_ts(w.get("resetsAt")),
    }


def summarize_snapshot(s):
    if s is None:
        return None
    credits = s.get("credits") or {}
    return {
        "limitId": s.get("limitId"),
        "limitName": s.get("limitName"),
        "planType": s.get("planType"),
        "primary": summarize_window(s.get("primary")),
        "secondary": summarize_window(s.get("secondary")),
        "rateLimitReachedType": s.get("rateLimitReachedType"),
        "spendControlReached": s.get("spendControlReached"),
        "credits": {"hasCredits": credits.get("hasCredits"), "unlimited": credits.get("unlimited")} if credits else None,
        "individualLimitPresent": s.get("individualLimit") is not None,
    }


def summarize(account_resp, limits_resp, read_at):
    out = {"readAt": read_at, "readAtLocal": fmt_ts(read_at)}
    if "error" in account_resp:
        out["accountError"] = {"code": account_resp["error"].get("code"), "message": account_resp["error"].get("message")}
    else:
        res = account_resp.get("result") or {}
        acct = res.get("account") or {}
        out["account"] = {
            "type": acct.get("type"),
            "planType": acct.get("planType"),
            "hasWorkspaceName": bool(acct.get("workspaceName")),
            "requiresOpenaiAuth": res.get("requiresOpenaiAuth"),
            "userIdHash": short_hash(res.get("userId")),
        }
    if "error" in limits_resp:
        out["rateLimitsError"] = {"code": limits_resp["error"].get("code"), "message": limits_resp["error"].get("message")}
    else:
        res = limits_resp.get("result") or {}
        by_id = res.get("rateLimitsByLimitId") or {}
        rc = res.get("rateLimitResetCredits") or {}
        out["rateLimits"] = {
            "accountIdHash": short_hash(res.get("accountId")),
            "ordinaryUsageAllowed": res.get("ordinaryUsageAllowed"),
            "resetCreditsAvailableCount": rc.get("availableCount") if rc else None,
            "default": summarize_snapshot(res.get("rateLimits")),
            "byLimitId": {k: summarize_snapshot(v) for k, v in by_id.items()},
            "hasUpsell": res.get("rateLimitUpsell") is not None,
        }
    return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--codex", default=os.environ.get("QWS_CODEX", DEFAULT_CODEX))
    ap.add_argument("--samples", type=int, default=1)
    ap.add_argument("--interval", type=float, default=60.0)
    ap.add_argument("--jsonl", default=None, help="append each summary as one JSON line")
    args = ap.parse_args()

    server = AppServer(args.codex)
    try:
        init = server.request("initialize", {"clientInfo": {"name": "smoo_probe", "title": "smoo quota probe", "version": "0.0.1"}})
        if "error" in init:
            print(json.dumps({"initializeError": init["error"]}, ensure_ascii=False, indent=1))
            err = server.proc.stderr.read() if server.proc.poll() is not None else ""
            if err:
                print(err[-2000:], file=sys.stderr)
            return 2
        server.send({"method": "initialized"})
        for i in range(args.samples):
            if i:
                time.sleep(args.interval)
            account = server.request("account/read", {"refreshToken": False})
            limits = server.request("account/rateLimits/read", {"excludeResetCreditDetails": True})
            summary = summarize(account, limits, int(time.time()))
            print(json.dumps(summary, ensure_ascii=False, indent=1), flush=True)
            if args.jsonl:
                with open(args.jsonl, "a") as fh:
                    fh.write(json.dumps(summary, ensure_ascii=False) + "\n")
        if server.notifications:
            print(json.dumps({"notificationsSeen": sorted(set(server.notifications))}), flush=True)
    finally:
        server.close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
