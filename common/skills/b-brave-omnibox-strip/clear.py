"""Remove Brave address-bar matches for a user-described target."""

from __future__ import annotations

import argparse
import os
import re
import shutil
import sqlite3
import sys
from datetime import datetime
from urllib.parse import parse_qs, unquote, urlparse

PROFILE_ROOT = os.path.join(
    os.environ.get("LOCALAPPDATA", ""),
    "BraveSoftware",
    "Brave-Browser",
    "User Data",
)
BACKUP_ROOT = r"B:\dotfiles\.tmp\brave-omnibox"
INCIDENTAL_HOSTS = {
    "mail.google.com",
    "outlook.live.com",
    "outlook.office.com",
    "accounts.google.com",
}
URL_IN_TEXT = re.compile(r"https?://[^\s]+", re.I)
HOSTISH = re.compile(
    r"^(?:www\.)?(?:[a-z0-9-]+\.)+[a-z]{2,}$",
    re.I,
)


def host_of(url: str) -> str:
    try:
        return urlparse(url or "").netloc.lower().removeprefix("www.")
    except Exception:
        return ""


def host_is(host: str, base: str) -> bool:
    return bool(host) and (host == base or host.endswith("." + base))


def search_q(url: str) -> str:
    try:
        qs = parse_qs(urlparse(url or "").query)
        for key in ("q", "query", "search", "search_query"):
            if qs.get(key):
                return unquote(qs[key][0])
    except Exception:
        return ""
    return ""


def parse_query(raw: str) -> dict:
    raw = (raw or "").strip()
    hosts = set()
    phrases = set()
    if raw:
        phrases.add(raw.lower())
    for match in URL_IN_TEXT.findall(raw):
        h = host_of(match)
        if h:
            hosts.add(h)
        phrases.add(match.lower())
    for token in re.split(r"\s+", raw):
        cleaned = token.strip(".,;:\"'()[]").lower()
        if not cleaned:
            continue
        if HOSTISH.match(cleaned):
            hosts.add(cleaned.removeprefix("www."))
        elif len(cleaned) >= 3:
            phrases.add(cleaned)
    return {"raw": raw, "hosts": sorted(hosts), "phrases": sorted(phrases)}


def incidental(url: str, spec: dict) -> bool:
    host = host_of(url)
    if not any(host_is(host, h) for h in INCIDENTAL_HOSTS):
        return False
    return not any(host_is(host, h) for h in spec["hosts"])


def blob_matches(spec: dict, *parts: str) -> bool:
    blob = " ".join(p or "" for p in parts).lower()
    if not blob:
        return False
    host = host_of(next((p for p in parts if p and "://" in p), "") or "")
    if any(host_is(host, h) for h in spec["hosts"]):
        return True
    q = search_q(next((p for p in parts if p and "://" in p), "") or "")
    hay = blob + " " + q.lower()
    return any(p in hay for p in spec["phrases"])


def matches_url(spec: dict, url: str, title: str = "") -> bool:
    if incidental(url, spec):
        return False
    return blob_matches(spec, url, title)


def open_db(path: str) -> sqlite3.Connection:
    con = sqlite3.connect(path, timeout=30)
    con.execute("PRAGMA busy_timeout=30000")
    return con


def profile_dir(name: str) -> str:
    return os.path.join(PROFILE_ROOT, name)


def copy_for_read(src: str, tmp: str) -> str:
    os.makedirs(tmp, exist_ok=True)
    dst = os.path.join(tmp, os.path.basename(src))
    shutil.copy2(src, dst)
    wal = src + "-wal"
    if os.path.exists(wal):
        shutil.copy2(wal, dst + "-wal")
    return dst


def collect_history(con: sqlite3.Connection, spec: dict) -> list[int]:
    ids = []
    for row in con.execute("SELECT id, url, title FROM urls"):
        if matches_url(spec, row[1], row[2] or ""):
            ids.append(row[0])
    for url_id, term, normalized in con.execute(
        "SELECT url_id, term, normalized_term FROM keyword_search_terms"
    ):
        if blob_matches(spec, term, normalized):
            ids.append(url_id)
    return sorted(set(ids))


def collect_shortcuts(con: sqlite3.Connection, spec: dict) -> list[int]:
    ids = []
    for row in con.execute(
        "SELECT id, text, url, contents, description FROM omni_box_shortcuts"
    ):
        if incidental(row[2], spec):
            continue
        if blob_matches(spec, row[1], row[2], row[3], row[4]):
            ids.append(row[0])
    return ids


def collect_nap(con: sqlite3.Connection, spec: dict) -> list:
    ids = []
    for row in con.execute(
        "SELECT id, user_text, url FROM network_action_predictor"
    ):
        if incidental(row[2], spec):
            continue
        if blob_matches(spec, row[1], row[2]):
            ids.append(row[0])
    return ids


def collect_top_sites(con: sqlite3.Connection, spec: dict) -> list[str]:
    urls = []
    for row in con.execute("SELECT url, title FROM top_sites"):
        if matches_url(spec, row[0], row[1] or ""):
            urls.append(row[0])
    return urls


def print_rows(label: str, rows: list, limit: int = 20) -> None:
    print(f"{label}: {len(rows)}")
    for row in rows[:limit]:
        print(f"  - {row}")
    if len(rows) > limit:
        print(f"  ... {len(rows) - limit} more")


def inspect(profile: str, spec: dict, tmp: str) -> dict:
    base = profile_dir(profile)
    out = {"history": [], "shortcuts": [], "nap": [], "top_sites": []}

    hist = copy_for_read(os.path.join(base, "History"), tmp)
    con = open_db(hist)
    con.row_factory = sqlite3.Row
    url_ids = collect_history(con, spec)
    samples = [
        f"{r['title'] or ''} | {r['url']}"
        for r in con.execute("SELECT id, url, title FROM urls")
        if r["id"] in set(url_ids)
    ]
    out["history"] = samples
    con.close()

    short_path = os.path.join(base, "Shortcuts")
    if os.path.exists(short_path):
        con = open_db(copy_for_read(short_path, tmp))
        ids = collect_shortcuts(con, spec)
        samples = [
            f"{r[1]!r} -> {r[2]}"
            for r in con.execute(
                "SELECT id, text, url FROM omni_box_shortcuts"
            )
            if r[0] in set(ids)
        ]
        out["shortcuts"] = samples
        con.close()

    nap_path = os.path.join(base, "Network Action Predictor")
    if os.path.exists(nap_path):
        con = open_db(copy_for_read(nap_path, tmp))
        ids = collect_nap(con, spec)
        samples = [
            f"{r[1]!r} -> {r[2] or ''}"
            for r in con.execute(
                "SELECT id, user_text, url FROM network_action_predictor"
            )
            if r[0] in set(ids)
        ]
        out["nap"] = samples
        con.close()

    top_path = os.path.join(base, "Top Sites")
    if os.path.exists(top_path):
        con = open_db(copy_for_read(top_path, tmp))
        out["top_sites"] = collect_top_sites(con, spec)
        con.close()

    return out


def backup(profile: str, dest: str) -> None:
    os.makedirs(dest, exist_ok=True)
    base = profile_dir(profile)
    for name in (
        "History",
        "History-wal",
        "History-journal",
        "Shortcuts",
        "Shortcuts-wal",
        "Shortcuts-journal",
        "Network Action Predictor",
        "Network Action Predictor-wal",
        "Network Action Predictor-journal",
        "Top Sites",
        "Top Sites-wal",
        "Top Sites-journal",
    ):
        src = os.path.join(base, name)
        if os.path.exists(src):
            shutil.copy2(src, os.path.join(dest, name))


def delete_history(path: str, spec: dict) -> int:
    con = open_db(path)
    ids = collect_history(con, spec)
    if not ids:
        con.close()
        return 0
    q = ",".join("?" * len(ids))
    visits = [
        r[0] for r in con.execute(f"SELECT id FROM visits WHERE url IN ({q})", ids)
    ]
    if visits:
        v = ",".join("?" * len(visits))
        con.execute(f"DELETE FROM content_annotations WHERE visit_id IN ({v})", visits)
        con.execute(f"DELETE FROM context_annotations WHERE visit_id IN ({v})", visits)
        con.execute(f"DELETE FROM clusters_and_visits WHERE visit_id IN ({v})", visits)
        con.execute(
            f"DELETE FROM cluster_visit_duplicates WHERE visit_id IN ({v}) OR duplicate_visit_id IN ({v})",
            visits + visits,
        )
        con.execute(f"DELETE FROM visits WHERE id IN ({v})", visits)
    con.execute(f"DELETE FROM keyword_search_terms WHERE url_id IN ({q})", ids)
    segs = [
        r[0]
        for r in con.execute(f"SELECT id FROM segments WHERE url_id IN ({q})", ids)
    ]
    if segs:
        s = ",".join("?" * len(segs))
        con.execute(f"DELETE FROM segment_usage WHERE segment_id IN ({s})", segs)
        con.execute(f"DELETE FROM segments WHERE id IN ({s})", segs)
    con.execute(f"DELETE FROM visited_links WHERE link_url_id IN ({q})", ids)
    con.execute(f"DELETE FROM urls WHERE id IN ({q})", ids)
    con.commit()
    con.execute("VACUUM")
    con.close()
    return len(ids)


def delete_shortcuts(path: str, spec: dict) -> int:
    con = open_db(path)
    ids = collect_shortcuts(con, spec)
    if ids:
        q = ",".join("?" * len(ids))
        con.execute(f"DELETE FROM omni_box_shortcuts WHERE id IN ({q})", ids)
        con.commit()
        con.execute("VACUUM")
    con.close()
    return len(ids)


def delete_nap(path: str, spec: dict) -> int:
    con = open_db(path)
    ids = collect_nap(con, spec)
    if ids:
        q = ",".join("?" * len(ids))
        con.execute(
            f"DELETE FROM network_action_predictor WHERE id IN ({q})", ids
        )
        con.commit()
        con.execute("VACUUM")
    con.close()
    return len(ids)


def delete_top_sites(path: str, spec: dict) -> int:
    con = open_db(path)
    urls = collect_top_sites(con, spec)
    if urls:
        q = ",".join("?" * len(urls))
        con.execute(f"DELETE FROM top_sites WHERE url IN ({q})", urls)
        con.commit()
        con.execute("VACUUM")
    con.close()
    return len(urls)


def apply(profile: str, spec: dict, dest: str) -> dict:
    backup(profile, dest)
    base = profile_dir(profile)
    counts = {
        "history": delete_history(os.path.join(base, "History"), spec),
        "shortcuts": 0,
        "nap": 0,
        "top_sites": 0,
    }
    short_path = os.path.join(base, "Shortcuts")
    if os.path.exists(short_path):
        counts["shortcuts"] = delete_shortcuts(short_path, spec)
    nap_path = os.path.join(base, "Network Action Predictor")
    if os.path.exists(nap_path):
        counts["nap"] = delete_nap(nap_path, spec)
    top_path = os.path.join(base, "Top Sites")
    if os.path.exists(top_path):
        counts["top_sites"] = delete_top_sites(top_path, spec)
    return counts


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("query", nargs="+")
    parser.add_argument("--profile", default="Default")
    parser.add_argument("--dry-run", action="store_true")
    args = parser.parse_args()
    spec = parse_query(" ".join(args.query))
    if not spec["raw"]:
        print("query is empty", file=sys.stderr)
        return 2
    base = profile_dir(args.profile)
    if not os.path.isdir(base):
        print(f"profile not found: {base}", file=sys.stderr)
        return 2
    stamp = datetime.now().strftime("%Y%m%d-%H%M%S")
    tmp = os.path.join(BACKUP_ROOT, f"inspect-{stamp}")
    print(f"query: {spec['raw']}")
    print(f"hosts: {', '.join(spec['hosts']) or '(none)'}")
    print(f"phrases: {', '.join(spec['phrases']) or '(none)'}")
    found = inspect(args.profile, spec, tmp)
    print_rows("History", found["history"])
    print_rows("Shortcuts", found["shortcuts"])
    print_rows("Network Action Predictor", found["nap"])
    print_rows("Top Sites", found["top_sites"])
    total = sum(len(v) for v in found.values())
    if args.dry_run:
        print(f"dry-run total={total}")
        return 0
    if total == 0:
        print("nothing to delete")
        return 0
    dest = os.path.join(BACKUP_ROOT, f"backup-{stamp}")
    counts = apply(args.profile, spec, dest)
    print(
        "deleted "
        + " ".join(f"{k}={v}" for k, v in counts.items())
        + f" backup={dest}"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
