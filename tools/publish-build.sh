#!/bin/sh
# Publishes a Windows package to the test PCs' agents (tools/laptop-agent.ps1), on the machine
# they fetch from: publish-build.sh <package zip> <what changed> [shading]
# The last has the test do that part alone (laptop-test.ps1 -Only).
set -eu
here=$(cd "$(dirname "$0")" && pwd)
case ${3:-} in
'' | shading) ;;
*) echo "no such part of the test: $3" >&2; exit 1 ;;
esac
live=${Z3D_LIVE:-$HOME/z3d-live}
id=$(date +%Y%m%d-%H%M%S)
mkdir -p "$live/builds/$id" "$live/logs"
cp "$1" "$live/builds/$id/app.zip"
sed "s/\[string\]\$Only = ''/[string]\$Only = '${3:-}'/" "$here/laptop-test.ps1" > "$live/builds/$id/laptop-test.ps1"
cp "$here/laptop-agent.ps1" "$live/builds/$id/"
cp "$here/laptop-agent.ps1" "$live/"
python3 -I - "$live" "$id" "$2" <<'P'
import hashlib, json, os, sys
live, build, what = sys.argv[1:]
def digest(name):
    with open(f"{live}/builds/{build}/{name}", "rb") as file:
        return hashlib.file_digest(file, "sha256").hexdigest()
packs = []
for name in sorted(os.listdir(f"{live}/packs")) if os.path.isdir(f"{live}/packs") else []:
    if name.endswith(".zip"):
        packs.append({"name": name, "size": os.path.getsize(f"{live}/packs/{name}"), "sha256": digest(f"../../packs/{name}")})
facts = {"id": build, "what": what, "zip_sha256": digest("app.zip"), "test_sha256": digest("laptop-test.ps1"), "agent_sha256": digest("laptop-agent.ps1"), "packs": packs}
with open(f"{live}/current.json.new", "w") as file:
    json.dump(facts, file)
# At once, so an agent never reads half of it.
os.replace(f"{live}/current.json.new", f"{live}/current.json")
P
echo "$id"
