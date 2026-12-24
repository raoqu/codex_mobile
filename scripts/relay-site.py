"""Install only this project's public virtual host in the existing Caddy directory."""
import json
import pathlib
import re
import subprocess
import sys
import urllib.request


def normalized(cfg):
    # Caddy sorts matchers, but skip_hosts has nondeterministic ordering.
    for server in cfg["apps"]["http"]["servers"].values():
        server.get("logs", {}).get("skip_hosts", []).sort()
    return cfg


def active():
    with urllib.request.urlopen("http://127.0.0.1:2019/config/", timeout=5) as r:
        return normalized(json.load(r))


# The adapter numbers groups across all sites. Compare their membership,
# permitting only consistent renumbering after the extra site is removed.
def canonical(value):
    groups = {}
    def walk(obj):
        if isinstance(obj, dict):
            return {k:(groups.setdefault(obj[k],len(groups)) if k=="group" and isinstance(obj[k],str)
                       else walk(obj[k])) for k in sorted(obj)}
        if isinstance(obj, list):
            return [walk(i) for i in obj]
        return obj
    return walk(value)


def disk():
    output = subprocess.check_output(["./caddy", "adapt", "--config", "Caddyfile"],
                                     stderr=subprocess.DEVNULL)
    return normalized(json.loads(output))


def reload():
    subprocess.run(["./caddy", "reload", "--config", "Caddyfile"],
                   check=True, stderr=subprocess.DEVNULL)


domain, action = sys.argv[1:]
if not re.fullmatch(r"[a-z0-9.-]+", domain) or action not in ("check", "enable", "disable"):
    sys.exit("Invalid site")
site = pathlib.Path("conf/codex-mobile.caddy")
body = """# Managed by codex-mobile
%s {
    bind ""
    route {
        reverse_proxy /v1/tunnel 127.0.0.1:8766
        respond 404
    }
}
""" % domain
before = active()
if disk() != before:
    sys.exit("Caddy has unapplied changes, left untouched")
if site.is_symlink() or (site.exists() and site.read_text() != body):
    sys.exit("Site file in use")
if site.exists() and action == "enable":
    print("existing")
    sys.exit(0)
if not site.exists() and action == "disable":
    sys.exit(0)
if not site.exists() and domain in str(before):
    sys.exit("Domain already in use")
if action == "check":
    print("existing" if site.exists() else "new")
    sys.exit(0)
adding = action == "enable"
if adding:
    with site.open("x") as f:
        f.write(body)
else:
    site.unlink()
applied = False
try:
    after = disk()
    old, updated = (before, after) if adding else (after, before)
    remaining = json.loads(json.dumps(updated))
    count = 0
    for server in remaining["apps"]["http"]["servers"].values():
        for route in list(server["routes"]):
            if route.get("match") == [{"host": [domain]}] and server["listen"] == [":443"]:
                server["routes"].remove(route)
                count += 1
        skipped = server.get("logs", {}).get("skip_hosts", [])
        if domain in skipped:
            skipped.remove(domain)
    if count != 1 or canonical(remaining) != canonical(old) or active() != before:
        raise RuntimeError("Unexpected changes in shared Caddy configuration")
    reload()
    applied = True
    if active() != after:
        raise RuntimeError("Caddy reload check failed")
except BaseException:
    if adding:
        site.unlink()
    else:
        site.write_text(body)
    if applied:
        reload()
    raise
print("enabled" if adding else "disabled")
