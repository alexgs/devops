#!/usr/bin/env python3
"""Keep a DigitalOcean DNS zone in step with enceladus/dns/<zone>.records.

  dns.py check ZONE [--ns HOST | --resolver HOST]
      Ask a nameserver for every record in the file and compare its answers
      with the file. --ns asks an authoritative server directly (default
      ns1.digitalocean.com); --resolver asks a recursive one, e.g. 1.1.1.1,
      to see what the world sees. Needs `dig`; no token.

  dns.py diff ZONE
      Compare the file with the records DigitalOcean holds for the zone.

  dns.py apply ZONE [--yes] [--delete]
      Make DigitalOcean match the file: create the zone if it's missing,
      create missing records and fix TTLs. Shows the plan first and asks
      before changing anything, unless --yes. Records on DigitalOcean that
      aren't in the file are listed but kept, unless --delete.

diff and apply need DIGITALOCEAN_DNS_TOKEN (a token with only the domain
scopes), which Task loads from enceladus/.env. It is handed to doctl in its
environment, never on a command line. DigitalOcean's own NS and SOA records
are left alone. Python standard library only.
"""

from __future__ import annotations

import argparse
import json
import os
import subprocess
import sys
from dataclasses import dataclass
from pathlib import Path

RECORDS_DIR = Path(__file__).resolve().parent.parent / "dns"
TTL = 1800
MANAGED_BY_DO = {"NS", "SOA"}
SUPPORTED = {"A", "AAAA", "CNAME", "MX", "TXT"}
HOSTNAME_TYPES = {"CNAME", "MX"}


@dataclass(frozen=True)
class Record:
    type: str
    name: str  # relative to the zone; "@" for the zone itself
    value: str  # hostnames with a trailing dot; TXT unquoted
    priority: int | None = None  # MX only

    def key(self) -> tuple:
        """Identity for comparisons: case and trailing dots don't matter
        for hostnames, and TXT is compared exactly."""
        value = self.value if self.type == "TXT" else self.value.lower().rstrip(".")
        return (self.type, self.name.lower(), value, self.priority)

    def fqdn(self, zone: str) -> str:
        return zone if self.name == "@" else f"{self.name}.{zone}"

    def show(self) -> str:
        value = f"{self.priority} {self.value}" if self.priority is not None else self.value
        return f"{self.type:<6} {self.name:<32} {value}"


# ---------------------------------------------------------------------------
# The records file


def read_records(zone: str) -> list[Record]:
    path = RECORDS_DIR / f"{zone}.records"
    if not path.is_file():
        sys.exit(f"error: no records file {path}")
    records: list[Record] = []
    for number, raw in enumerate(path.read_text().splitlines(), start=1):
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        parts = line.split(None, 2)
        if len(parts) < 3:
            sys.exit(f"error: {path.name}:{number}: expected TYPE NAME VALUE")
        rtype, name, value = parts[0].upper(), parts[1], parts[2].strip()
        if rtype not in SUPPORTED:
            sys.exit(f"error: {path.name}:{number}: unsupported type {rtype}")
        priority = None
        if rtype == "MX":
            bits = value.split()
            if len(bits) != 2 or not bits[0].isdigit():
                sys.exit(f"error: {path.name}:{number}: MX value is 'PRIORITY HOST'")
            priority, value = int(bits[0]), bits[1]
        if rtype in HOSTNAME_TYPES and not value.endswith("."):
            sys.exit(f"error: {path.name}:{number}: hostname {value!r} must end with a dot")
        records.append(Record(rtype, name, value, priority))
    keys = [r.key() for r in records]
    duplicates = {k for k in keys if keys.count(k) > 1}
    if duplicates:
        sys.exit(f"error: {path.name}: duplicate records: {sorted(duplicates)}")
    return records


# ---------------------------------------------------------------------------
# check: ask a nameserver


def dig_values(name: str, rtype: str, server: str, authoritative: bool) -> list[str]:
    cmd = ["dig", "+short", "+time=5", "+tries=2"]
    if authoritative:
        cmd.append("+norecurse")
    cmd += [f"@{server}", name, rtype]
    out = subprocess.run(cmd, capture_output=True, text=True, check=False)
    if out.returncode != 0:
        sys.exit(f"error: dig failed for {name} {rtype}: {out.stderr.strip() or out.stdout.strip()}")
    return [line for line in out.stdout.splitlines() if line.strip()]


def parse_answer(rtype: str, line: str) -> tuple:
    """A dig +short line as a Record-style key value (and priority)."""
    if rtype == "TXT":
        # Long TXT records come back as several quoted strings; join them.
        chunks, current, quoted, escaped = [], "", False, False
        for ch in line:
            if escaped:
                current += ch
                escaped = False
            elif ch == "\\":
                escaped = True
            elif ch == '"':
                if quoted:
                    chunks.append(current)
                    current = ""
                quoted = not quoted
            elif quoted:
                current += ch
        return ("".join(chunks), None)
    if rtype == "MX":
        priority, host = line.split()
        return (host.lower().rstrip("."), int(priority))
    return (line.lower().rstrip("."), None)


def cmd_check(zone: str, server: str, authoritative: bool) -> int:
    records = read_records(zone)
    groups: dict[tuple[str, str], list[Record]] = {}
    for r in records:
        groups.setdefault((r.fqdn(zone), r.type), []).append(r)

    kind = "authoritative" if authoritative else "resolver"
    print(f"Checking {len(records)} records of {zone} against {server} ({kind})")
    problems = 0
    for (fqdn, rtype), expected in groups.items():
        want = {(r.key()[2], r.priority) for r in expected}
        answers = dig_values(fqdn, rtype, server, authoritative)
        # A resolver answering a CNAME-typed query returns just the target;
        # for other types it may also list the CNAME chain, which we drop.
        got = {parse_answer(rtype, a) for a in answers}
        if want == got:
            print(f"  ok       {rtype:<6} {fqdn}")
            continue
        problems += 1
        print(f"  MISMATCH {rtype:<6} {fqdn}")
        for value, prio in sorted(want - got, key=str):
            print(f"      missing: {f'{prio} ' if prio is not None else ''}{value}")
        for value, prio in sorted(got - want, key=str):
            print(f"      extra:   {f'{prio} ' if prio is not None else ''}{value}")
    print(f"{len(groups) - problems} of {len(groups)} names match" + ("" if not problems else f"; {problems} differ"))
    return 1 if problems else 0


# ---------------------------------------------------------------------------
# diff and apply: DigitalOcean


def doctl(*args: str, check: bool = True) -> subprocess.CompletedProcess:
    token = os.environ.get("DIGITALOCEAN_DNS_TOKEN", "")
    if not token:
        sys.exit("error: DIGITALOCEAN_DNS_TOKEN is not set (see enceladus/.env.example)")
    env = dict(os.environ, DIGITALOCEAN_ACCESS_TOKEN=token)
    out = subprocess.run(["doctl", *args], capture_output=True, text=True, env=env, check=False)
    if check and out.returncode != 0:
        sys.exit(f"error: doctl {' '.join(args[:4])} failed: {out.stderr.strip() or out.stdout.strip()}")
    return out


def zone_exists(zone: str) -> bool:
    out = doctl("compute", "domain", "get", zone, "--output", "json", check=False)
    if out.returncode == 0:
        return True
    if "404" in out.stderr or "not found" in out.stderr.lower():
        return False
    sys.exit(f"error: can't look up zone {zone}: {out.stderr.strip()}")


@dataclass
class Live:
    id: int
    record: Record
    ttl: int


def live_records(zone: str) -> list[Live]:
    out = doctl("compute", "domain", "records", "list", zone, "--output", "json")
    result = []
    for item in json.loads(out.stdout or "[]"):
        rtype = item["type"].upper()
        if rtype in MANAGED_BY_DO:
            continue
        value = item.get("data", "")
        if rtype in HOSTNAME_TYPES:
            value = zone + "." if value == "@" else (value if value.endswith(".") else value + ".")
        priority = item.get("priority") if rtype == "MX" else None
        record = Record(rtype, item["name"], value, priority)
        result.append(Live(item["id"], record, item.get("ttl", 0)))
    return result


def plan(zone: str, exists: bool) -> tuple[list[Record], list[Live], list[Live]]:
    """(to create, to fix TTL, on DigitalOcean but not in the file)."""
    wanted = read_records(zone)
    live = live_records(zone) if exists else []
    live_by_key = {item.record.key(): item for item in live}
    wanted_keys = {r.key() for r in wanted}
    create = [r for r in wanted if r.key() not in live_by_key]
    ttl_fix = [live_by_key[r.key()] for r in wanted if r.key() in live_by_key and live_by_key[r.key()].ttl != TTL]
    extra = [item for item in live if item.record.key() not in wanted_keys]
    return create, ttl_fix, extra


def print_plan(zone: str, exists: bool, create, ttl_fix, extra, delete: bool) -> None:
    if not exists:
        print(f"  zone    {zone} doesn't exist on DigitalOcean yet: create it")
    for r in create:
        print(f"  create  {r.show()}")
    for item in ttl_fix:
        print(f"  ttl     {item.record.show()}   ({item.ttl} -> {TTL})")
    for item in extra:
        verb = "delete" if delete else "extra "
        print(f"  {verb}  {item.record.show()}   (not in the file{'' if delete else '; kept'})")
    changes = len(create) + len(ttl_fix) + (len(extra) if delete else 0) + (0 if exists else 1)
    if not changes and not extra:
        print("  DigitalOcean matches the file.")


def cmd_diff(zone: str) -> int:
    exists = zone_exists(zone)
    create, ttl_fix, extra = plan(zone, exists)
    print(f"{zone}: file vs DigitalOcean")
    print_plan(zone, exists, create, ttl_fix, extra, delete=False)
    return 1 if (create or ttl_fix or extra or not exists) else 0


def cmd_apply(zone: str, yes: bool, delete: bool) -> int:
    exists = zone_exists(zone)
    create, ttl_fix, extra = plan(zone, exists)
    print(f"{zone}: changes to make on DigitalOcean")
    print_plan(zone, exists, create, ttl_fix, extra, delete)
    count = len(create) + len(ttl_fix) + (len(extra) if delete else 0) + (0 if exists else 1)
    if count == 0:
        return 0
    if not yes:
        if not sys.stdin.isatty():
            sys.exit("error: not a terminal; rerun with --yes after reviewing `dns.py diff`")
        if input(f"Make these {count} change(s)? [y/N] ").strip().lower() not in ("y", "yes"):
            print("Nothing changed.")
            return 1

    if not exists:
        doctl("compute", "domain", "create", zone, "--output", "json")
        print(f"  created zone {zone}")
    for r in create:
        args = ["compute", "domain", "records", "create", zone,
                "--record-type", r.type, "--record-name", r.name,
                "--record-data", r.value, "--record-ttl", str(TTL), "--output", "json"]
        if r.priority is not None:
            args += ["--record-priority", str(r.priority)]
        doctl(*args)
        print(f"  created {r.show()}")
    for item in ttl_fix:
        doctl("compute", "domain", "records", "update", zone, "--record-id", str(item.id),
              "--record-ttl", str(TTL), "--output", "json")
        print(f"  ttl     {item.record.show()}")
    if delete:
        for item in extra:
            doctl("compute", "domain", "records", "delete", zone, str(item.id), "--force")
            print(f"  deleted {item.record.show()}")

    # Read back: the plan should now be empty.
    create, ttl_fix, extra = plan(zone, True)
    if create or ttl_fix or (extra and delete):
        print("error: DigitalOcean still differs from the file after applying:")
        print_plan(zone, True, create, ttl_fix, extra, delete)
        return 1
    print("Done: DigitalOcean matches the file." + (f" ({len(extra)} extra record(s) kept.)" if extra and not delete else ""))
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = parser.add_subparsers(dest="command", required=True)
    p_check = sub.add_parser("check", help="compare a nameserver's answers with the file")
    p_check.add_argument("zone")
    where = p_check.add_mutually_exclusive_group()
    where.add_argument("--ns", help="authoritative nameserver to ask (default ns1.digitalocean.com)")
    where.add_argument("--resolver", help="recursive resolver to ask, e.g. 1.1.1.1")
    p_diff = sub.add_parser("diff", help="compare the file with DigitalOcean")
    p_diff.add_argument("zone")
    p_apply = sub.add_parser("apply", help="make DigitalOcean match the file")
    p_apply.add_argument("zone")
    p_apply.add_argument("--yes", action="store_true", help="don't ask before changing")
    p_apply.add_argument("--delete", action="store_true", help="also delete records not in the file")
    args = parser.parse_args()

    if args.command == "check":
        if args.resolver:
            return cmd_check(args.zone, args.resolver, authoritative=False)
        return cmd_check(args.zone, args.ns or "ns1.digitalocean.com", authoritative=True)
    if args.command == "diff":
        return cmd_diff(args.zone)
    return cmd_apply(args.zone, args.yes, args.delete)


if __name__ == "__main__":
    sys.exit(main())
