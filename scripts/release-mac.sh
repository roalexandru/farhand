#!/usr/bin/env bash
# Signed, notarized Mac release + Sparkle appcast entry.
# Needs (docs/setup.md): DEVELOPMENT_TEAM, a "Developer ID Application" certificate in
# the login keychain, a notarytool keychain profile named "farhand-notary", and the
# Sparkle EdDSA key in the keychain (generate_keys). Nothing secret lives in the repo.
#
#   VERSION=0.1.0 DEVELOPMENT_TEAM=... ./scripts/release-mac.sh
#
# Output: the notarized ZIP (Sparkle updates), a signed + notarized DMG (website download),
# a signed appcast.xml (previous items + this release, with the EdDSA feed signature
# embedded by sign_update; hosts require it, SURequireSignedFeed) and releases.json (the
# version list the website shows; previous entries + this release).
#   ./scripts/release-mac.sh --preflight   # only the checks that need no signing
#   ./scripts/release-mac.sh --self-test   # unit tests for the check helpers (no network)
#   ./scripts/release-mac.sh --check-packages <SourcePackages dir>   # pins + checksums only
#
# Optional env:
#   BUILD              CFBundleVersion. Default: git commit count of HEAD (monotonic on main).
#   PREVIOUS_APPCAST   Path or URL of the currently published appcast. Default: SUFeedURL.
#                      The new BUILD must be greater than every sparkle:version in it (F-13).
#   ALLOW_DIRTY=1      Allow a release from a working tree with uncommitted changes.
#   ALLOW_NO_PREVIOUS_APPCAST=1  Continue when the previous appcast can't be fetched.
#   PUBLISH=1          Upload ZIP, DMG, releases.json and (last) appcast.xml to the R2 bucket
#                      with wrangler, then check the live URLs. Without it, print the commands.
#   NEW_RELEASES_LIST=1  Accept HTTP 404 for downloads/releases.json (the first DMG release).
#   FIRST_RELEASE=1    Accept HTTP 404 from the feed as "nothing published yet". Without it a
#                      404 is an error: after launch it means the Worker lost its UPDATES
#                      bucket binding, and treating it as a first release would silently skip
#                      the monotonic-build check (F-13).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"

BUNDLE_ID="ai.pmnotes.farhand.mac"
FEED_URL="https://farhand.pmnotes.ai/appcast.xml"
# Must match SPARKLE_PUBLIC_KEY in apple/project.yml and generate_keys -p.
DEFAULT_SPARKLE_PUBLIC_KEY="AmoOsnm4SSn0jAvPLnAaVLliXQfZLSyeC/Qy7+YFEQ8="
SPARKLE_PUBLIC_KEY="${SPARKLE_PUBLIC_KEY:-$DEFAULT_SPARKLE_PUBLIC_KEY}"
# SHA-256 of the prebuilt binary artifacts, as declared by each package's manifest at the
# pinned revision (SwiftPM verifies the download against the manifest; we pin the manifest
# value here so a re-tagged or swapped release can't slip through). Update together with
# apple/Package.resolved and apple/Packages/FarhandCore/Package.swift (F-14).
WEBRTC_XCFRAMEWORK_SHA256="dd26ba28fb9c8dbc82f4be3085e8d112a4e2a4e654e1786a9977a748c24c4912"
SPARKLE_XCFRAMEWORK_SHA256="4c2e48a3e50ebcc2c88a58a4c7264a1a99c3c31857ce754357afb9cdb323022a"

die() { echo "release-mac: error: $*" >&2; exit 1; }
step() { printf '\n==> %s\n' "$*"; }

# ---------------------------------------------------------------------------
# Check helpers. Pure functions over files/strings so --self-test can cover them.
# ---------------------------------------------------------------------------

is_semver() { [[ "$1" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; }
is_build_number() { [[ "$1" =~ ^[1-9][0-9]{0,9}$ ]]; }

# Highest sparkle:version (CFBundleVersion) in an appcast, either as the enclosure
# attribute or the <sparkle:version> element. Prints nothing when there is none.
max_appcast_build() { # appcast-file
  { grep -oE 'sparkle:version="[0-9]+"|<sparkle:version>[0-9]+</sparkle:version>' "$1" || true; } \
    | grep -oE '[0-9]+' | sort -n | tail -1
}

# Fails if any sparkle:version in an appcast is not a plain build number. max_appcast_build
# only reads integers, so an item with "99999.1" would slip past the monotonic check while
# Sparkle still ranks it newest; such a feed was tampered with and must not be re-signed.
check_appcast_versions() { # appcast-file
  local v
  while IFS= read -r v; do
    is_build_number "$v" || { echo "appcast has a non-integer sparkle:version: '$v'" >&2; return 1; }
  done < <({ grep -oE 'sparkle:version="[^"]*"|<sparkle:version>[^<]*</sparkle:version>' "$1" || true; } \
            | sed -E 's/^sparkle:version="(.*)"$/\1/; s/^<sparkle:version>(.*)<\/sparkle:version>$/\1/')
}

# Releases are cut from main as it is on the remote: branch "main", and HEAD equal to
# origin/main (fetch first). A clean checkout of someone's pull request must not pass.
check_main_head() { # repo-dir
  local branch head remote
  branch=$(git -C "$1" symbolic-ref --quiet --short HEAD) || { echo "HEAD is detached; check out main" >&2; return 1; }
  [ "$branch" = main ] || { echo "on branch '$branch'; releases are cut from main" >&2; return 1; }
  head=$(git -C "$1" rev-parse HEAD) || return 1
  remote=$(git -C "$1" rev-parse --verify --quiet refs/remotes/origin/main) || { echo "no origin/main to compare with" >&2; return 1; }
  [ "$head" = "$remote" ] || { echo "HEAD ($head) is not origin/main ($remote); push or pull first" >&2; return 1; }
}

# Fails unless build > every build already published in the appcast (Sparkle orders by
# CFBundleVersion; an equal or lower number loops or allows rollback, F-13).
check_build_increases() { # build appcast-file
  local prev
  prev=$(max_appcast_build "$2")
  [ -z "$prev" ] && return 0
  [ "$1" -gt "$prev" ] || { echo "build $1 is not greater than published build $prev" >&2; return 1; }
}

# Checks `codesign -dv --verbose=4` output: Developer ID leaf, expected team, hardened runtime.
check_codesign_details() { # details-text team-id
  grep -qx "TeamIdentifier=$2" <<<"$1" || { echo "TeamIdentifier is not $2" >&2; return 1; }
  # The flags sit on the CodeDirectory line, e.g. "CodeDirectory v=20500 size=640 flags=0x10000(runtime) ...".
  grep -qE '^CodeDirectory .* flags=0x[0-9a-f]+\([^)]*runtime[^)]*\)' <<<"$1" || { echo "hardened runtime flag missing" >&2; return 1; }
  grep -q '^Authority=Developer ID Application: ' <<<"$1" || { echo "not signed with a Developer ID Application certificate" >&2; return 1; }
}

# Release builds must not carry get-task-allow (debuggable; notarization rejects it anyway).
check_entitlements() { # entitlements-xml-text
  if grep -A1 'com.apple.security.get-task-allow' <<<"$1" | grep -q '<true/>'; then
    echo "entitlements contain get-task-allow" >&2; return 1
  fi
}

plist_value() { /usr/libexec/PlistBuddy -c "Print :$2" "$1" 2>/dev/null; } # plist key

# Fails unless the plist's key equals the expected value.
check_plist_value() { # plist key expected
  local got
  got=$(plist_value "$1" "$2") || { echo "$2 missing in $1" >&2; return 1; }
  [ "$got" = "$3" ] || { echo "$2 is '$got', expected '$3'" >&2; return 1; }
}

# Writes a new appcast: the previous feed's items (signature comments dropped, since the
# feed is re-signed) with the new <item> first. Fails on unparsable input, duplicate
# builds, or a missing channel.
compose_appcast() { # previous-appcast-or-empty item-xml-file out
  python3 -I - "$1" "$2" "$3" <<'PY'
import sys, xml.etree.ElementTree as ET
SP = "http://www.andymatuschak.org/xml-namespaces/sparkle"
ET.register_namespace("sparkle", SP)
ET.register_namespace("dc", "http://purl.org/dc/elements/1.1/")
prev, item_path, out = sys.argv[1:4]
item = ET.fromstring(open(item_path).read())
if item.tag != "item": sys.exit("new item must be an <item>")
if prev and open(prev).read().strip():
    root = ET.parse(prev).getroot()
    channel = root.find("channel")
    if channel is None: sys.exit("previous appcast has no <channel>")
else:
    root = ET.Element("rss", {"version": "2.0"})
    channel = ET.SubElement(root, "channel")
    ET.SubElement(channel, "title").text = "Farhand"
def build(i):
    e = i.find("enclosure")
    v = e.get("{%s}version" % SP) if e is not None else None
    return v or (i.findtext("{%s}version" % SP) or "")
new_build = build(item)
if not new_build: sys.exit("new item has no sparkle:version")
if any(build(i) == new_build for i in channel.findall("item")): sys.exit("build %s already in the appcast" % new_build)
items = channel.findall("item")
pos = list(channel).index(items[0]) if items else len(channel)
channel.insert(pos, item)
ET.indent(root)
ET.ElementTree(root).write(out, encoding="utf-8", xml_declaration=True)
PY
}

# Prints "identity revision" per pin of a Package.resolved (v2/v3 JSON).
resolved_pins() { # Package.resolved
  local n i
  n=$(plutil -extract pins raw -o - "$1") || return 1
  for ((i = 0; i < n; i++)); do
    printf '%s %s\n' "$(plutil -extract "pins.$i.identity" raw -o - "$1")" \
      "$(plutil -extract "pins.$i.state.revision" raw -o - "$1")"
  done
}

# Checks every checked-out package sits at its pinned revision and that the binary
# artifact checksums declared by WebRTC and Sparkle are the ones recorded above.
check_source_packages() { # Package.resolved source-packages-dir
  local id rev head dir
  while read -r id rev; do
    dir=$(find "$2/checkouts" -maxdepth 1 -iname "$id" -type d | head -1)
    [ -n "$dir" ] || { echo "package $id not checked out in $2" >&2; return 1; }
    head=$(git -C "$dir" rev-parse HEAD) || return 1
    [ "$head" = "$rev" ] || { echo "$id is at $head, pinned $rev" >&2; return 1; }
  done < <(resolved_pins "$1")
  grep -q "checksum: \"$WEBRTC_XCFRAMEWORK_SHA256\"" "$2/checkouts/WebRTC/Package.swift" \
    || { echo "WebRTC xcframework checksum differs from the recorded one" >&2; return 1; }
  grep -q "let checksum = \"$SPARKLE_XCFRAMEWORK_SHA256\"" "$2/checkouts/Sparkle/Package.swift" \
    || { echo "Sparkle xcframework checksum differs from the recorded one" >&2; return 1; }
}

# Copies the committed app-level pins into the generated (gitignored) project (F-14).
install_resolved() {
  local dest="$ROOT/apple/Farhand.xcodeproj/project.xcworkspace/xcshareddata/swiftpm"
  mkdir -p "$dest"
  cp "$ROOT/apple/Package.resolved" "$dest/Package.resolved"
}

# Decides what an HTTP status from the feed means. 200: use the body. 404: an empty
# feed, but only when FIRST_RELEASE=1 (otherwise the bucket binding is probably missing).
# Anything else: fail.
feed_status_ok() { # http-code dest
  case "$1" in
    200) ;;
    404)
      if [ "${FIRST_RELEASE:-}" = 1 ]; then
        : > "$2"; echo "no published appcast (FIRST_RELEASE=1)"
      else
        echo "the feed returned HTTP 404. If nothing was ever published, set FIRST_RELEASE=1." >&2
        echo "Otherwise the Worker isn't serving the UPDATES bucket (is r2_buckets commented out in worker/wrangler.jsonc?)." >&2
        return 1
      fi ;;
    *) echo "fetching the feed returned HTTP $1" >&2; return 1 ;;
  esac
}

# Downloads (or copies) the previous appcast into $2 (see feed_status_ok for 404).
fetch_previous_appcast() { # path-or-url dest
  case "$1" in
    http://*|https://*)
      local code
      code=$(curl -sS -o "$2" -w '%{http_code}' --max-time 30 "$1") || return 1
      feed_status_ok "$code" "$2" ;;
    *) cp "$1" "$2" ;;
  esac
}

# Writes releases.json: this release first, then the previous list's entries. Rejects a
# duplicate version or build (the DMG and ZIP are named by version, so reusing one would
# overwrite a published file).
compose_releases() { # previous-json-or-empty out version build date dmg dmg-bytes dmg-sha256 zip min-macos
  python3 - "$@" <<'PY'
import json, sys
prev, out, version, build, date, dmg, size, sha, zipname, minos = sys.argv[1:11]
releases = []
if prev:
    try:
        releases = json.load(open(prev))["releases"]
    except Exception as e:
        sys.exit("previous releases.json is not valid: %s" % e)
    if not isinstance(releases, list): sys.exit("previous releases.json has no releases list")
for r in releases:
    if r.get("version") == version: sys.exit("version %s is already in releases.json" % version)
    if r.get("build") == int(build): sys.exit("build %s is already in releases.json" % build)
entry = {"version": version, "build": int(build), "date": date, "dmg": dmg, "dmg_bytes": int(size),
         "dmg_sha256": sha, "zip": zipname, "minimum_macos": minos}
json.dump({"releases": [entry] + releases}, open(out, "w"), indent=2)
open(out, "a").write("\n")
PY
}

# Downloads the published releases.json into $2. 404 is an empty list only with
# NEW_RELEASES_LIST=1; otherwise the history would silently be dropped.
fetch_previous_releases() { # url dest
  local code
  code=$(curl -sS -o "$2" -w '%{http_code}' --max-time 30 "$1") || return 1
  case "$code" in
    200) ;;
    404) [ "${NEW_RELEASES_LIST:-}" = 1 ] || { echo "releases.json returned 404 (NEW_RELEASES_LIST=1 if none was ever published)" >&2; return 1; }
         : > "$2" ;;
    *) echo "fetching releases.json returned HTTP $code" >&2; return 1 ;;
  esac
}

# ---------------------------------------------------------------------------
# --self-test
# ---------------------------------------------------------------------------
self_test() {
  local t fails=0
  t=$(mktemp -d "${TMPDIR:-/tmp}/farhand-release-selftest.XXXXXX")
  trap 'rm -rf "$t"' RETURN
  # Print only the helper name and short args; fixtures can be multi-line.
  label() { printf '%s' "$*" | head -1 | cut -c1-70 | sed "s|$t/||g"; }
  ok() { if "$@" 2>/dev/null; then echo "  ok: $(label "$@")"; else echo "  FAIL (expected success): $(label "$@")"; fails=$((fails + 1)); fi; }
  no() { if "$@" 2>/dev/null; then echo "  FAIL (expected failure): $(label "$@")"; fails=$((fails + 1)); else echo "  ok (rejected): $(label "$@")"; fi; }
  eq() { if [ "$1" = "$2" ]; then echo "  ok: '$1' = '$2'"; else echo "  FAIL: '$1' != '$2'"; fails=$((fails + 1)); fi; }

  echo "version / build number formats"
  ok is_semver 0.1.0; no is_semver 1.0; no is_semver "0.1.0 "; no is_semver v1.2.3
  ok is_build_number 1; ok is_build_number 412; no is_build_number 0; no is_build_number 01
  no is_build_number 1.2; no is_build_number ""; no is_build_number 12345678901

  echo "appcast build comparison"
  cat > "$t/attr.xml" <<'XML'
<rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle"><channel>
<item><enclosure url="a.zip" sparkle:version="9" sparkle:shortVersionString="0.1.0"/></item>
<item><enclosure url="b.zip" sparkle:version="41" sparkle:shortVersionString="0.2.0"/></item>
</channel></rss>
XML
  cat > "$t/elem.xml" <<'XML'
<rss><channel><item><sparkle:version>120</sparkle:version><sparkle:shortVersionString>1.0.0</sparkle:shortVersionString></item>
<item><sparkle:version>7</sparkle:version></item></channel></rss>
XML
  : > "$t/empty.xml"
  eq "$(max_appcast_build "$t/attr.xml")" 41
  eq "$(max_appcast_build "$t/elem.xml")" 120
  eq "$(max_appcast_build "$t/empty.xml")" ""
  ok check_appcast_versions "$t/attr.xml"; ok check_appcast_versions "$t/elem.xml"; ok check_appcast_versions "$t/empty.xml"
  printf '<rss><channel><item><enclosure url="x.zip" sparkle:version="99999.1"/></item></channel></rss>\n' > "$t/dotted.xml"
  printf '<rss><channel><item><sparkle:version>12abc</sparkle:version></item></channel></rss>\n' > "$t/alpha.xml"
  no check_appcast_versions "$t/dotted.xml"; no check_appcast_versions "$t/alpha.xml"

  echo "release only from main at origin/main"
  local g="$t/repo"; mkdir -p "$g"
  git -C "$g" init -q -b main && git -C "$g" -c user.email=t@t -c user.name=t commit -q --allow-empty -m one
  no check_main_head "$g"                                   # no origin/main yet
  git -C "$g" update-ref refs/remotes/origin/main HEAD
  ok check_main_head "$g"
  git -C "$g" -c user.email=t@t -c user.name=t commit -q --allow-empty -m unpushed
  no check_main_head "$g"                                   # ahead of origin/main
  git -C "$g" update-ref refs/remotes/origin/main HEAD
  git -C "$g" checkout -q -b pr-branch
  no check_main_head "$g"                                   # same commit, wrong branch
  git -C "$g" checkout -q --detach
  no check_main_head "$g"
  ok check_build_increases 42 "$t/attr.xml"
  no check_build_increases 41 "$t/attr.xml"
  no check_build_increases 1 "$t/attr.xml"
  no check_build_increases 120 "$t/elem.xml"
  ok check_build_increases 1 "$t/empty.xml"
  ok fetch_previous_appcast "$t/attr.xml" "$t/copy.xml"; eq "$(max_appcast_build "$t/copy.xml")" 41

  echo "feed status handling"
  ok feed_status_ok 200 "$t/feed.xml"
  no feed_status_ok 404 "$t/feed.xml"
  no feed_status_ok 500 "$t/feed.xml"
  FIRST_RELEASE=1 ok feed_status_ok 404 "$t/feed.xml"; eq "$(wc -c < "$t/feed.xml" | tr -d ' ')" 0

  echo "codesign details"
  local good="Executable=/x/Farhand.app/Contents/MacOS/Farhand
Identifier=ai.pmnotes.farhand.mac
CodeDirectory v=20500 size=1 flags=0x10000(runtime) hashes=1+7 location=embedded
Authority=Developer ID Application: Example (ABCDE12345)
Authority=Developer ID Certification Authority
Authority=Apple Root CA
TeamIdentifier=ABCDE12345"
  ok check_codesign_details "$good" ABCDE12345
  ok check_codesign_details "$(sed 's/(runtime)/(library-validation,runtime)/' <<<"$good")" ABCDE12345
  no check_codesign_details "$good" ZZZZZ99999
  no check_codesign_details "$(sed 's/flags=0x10000(runtime)/flags=0x0(none)/' <<<"$good")" ABCDE12345
  no check_codesign_details "$(sed 's/flags=0x10000(runtime)/flags=0x2(adhoc)/;s/^Authority=.*//' <<<"$good")" ABCDE12345
  no check_codesign_details "$(sed 's/Developer ID Application/Apple Development/' <<<"$good")" ABCDE12345
  no check_codesign_details "$(sed 's/^TeamIdentifier=.*/TeamIdentifier=not set/' <<<"$good")" ABCDE12345
  # "Executable Segment flags=..." must not satisfy the runtime check.
  no check_codesign_details "$(sed 's/flags=0x10000(runtime)/flags=0x0(none)/;s/^Identifier=.*/Executable Segment flags=0x1(runtime)/' <<<"$good")" ABCDE12345

  echo "entitlements"
  ok check_entitlements '<dict><key>com.apple.security.network.client</key><true/></dict>'
  ok check_entitlements '<dict><key>com.apple.security.get-task-allow</key><false/></dict>'
  no check_entitlements '<dict><key>com.apple.security.get-task-allow</key>
<true/></dict>'

  echo "Info.plist read-back"
  /usr/libexec/PlistBuddy -c "Add :CFBundleVersion string 42" -c "Add :CFBundleShortVersionString string 0.2.0" "$t/Info.plist" >/dev/null
  ok check_plist_value "$t/Info.plist" CFBundleVersion 42
  no check_plist_value "$t/Info.plist" CFBundleVersion 1
  no check_plist_value "$t/Info.plist" SUPublicEDKey abc

  echo "Package.resolved pins"
  eq "$(resolved_pins "$ROOT/apple/Package.resolved" | awk '{print $1}' | sort | tr '\n' ' ')" "sparkle swift-argument-parser swift-protobuf swiftterm webrtc "
  # Fake SourcePackages dir: checkouts at the pinned revisions with the recorded checksums.
  local sp="$t/sp" id rev d
  while read -r id rev; do
    d="$sp/checkouts/$id"; mkdir -p "$d"
    git -C "$d" init -q && git -C "$d" -c user.email=t@t -c user.name=t commit -q --allow-empty -m pin
    rev=$(git -C "$d" rev-parse HEAD)
    printf '{"identity":"%s","state":{"revision":"%s"}}\n' "$id" "$rev" >> "$t/pins.ndjson"
  done < <(resolved_pins "$ROOT/apple/Package.resolved")
  mv "$sp/checkouts/webrtc" "$sp/checkouts/WebRTC"; mv "$sp/checkouts/sparkle" "$sp/checkouts/Sparkle"
  { printf '{"pins":['; paste -sd, "$t/pins.ndjson"; printf '],"version":3}\n'; } > "$t/Package.resolved"
  printf '  checksum: "%s"\n' "$WEBRTC_XCFRAMEWORK_SHA256" > "$sp/checkouts/WebRTC/Package.swift"
  printf 'let checksum = "%s"\n' "$SPARKLE_XCFRAMEWORK_SHA256" > "$sp/checkouts/Sparkle/Package.swift"
  ok check_source_packages "$t/Package.resolved" "$sp"
  printf '  checksum: "%s"\n' "0000" > "$sp/checkouts/WebRTC/Package.swift"
  no check_source_packages "$t/Package.resolved" "$sp"
  printf '  checksum: "%s"\n' "$WEBRTC_XCFRAMEWORK_SHA256" > "$sp/checkouts/WebRTC/Package.swift"
  git -C "$sp/checkouts/WebRTC" -c user.email=t@t -c user.name=t commit -q --allow-empty -m moved
  no check_source_packages "$t/Package.resolved" "$sp"

  echo "release list composition"
  ok compose_releases "" "$t/r1.json" 0.1.1 60 2026-11-27 Farhand-0.1.1.dmg 100 abc Farhand-0.1.1.zip 14.0
  ok compose_releases "$t/r1.json" "$t/r2.json" 0.1.2 61 2026-11-28 Farhand-0.1.2.dmg 101 def Farhand-0.1.2.zip 14.0
  eq "$(python3 -c 'import json,sys;print(",".join(r["version"] for r in json.load(open(sys.argv[1]))["releases"]))' "$t/r2.json")" "0.1.2,0.1.1"
  no compose_releases "$t/r2.json" "$t/r3.json" 0.1.2 62 d Farhand-0.1.2.dmg 1 x z 14.0
  no compose_releases "$t/r2.json" "$t/r3.json" 0.1.3 61 d Farhand-0.1.3.dmg 1 x z 14.0
  printf 'nope' > "$t/bad.json"; no compose_releases "$t/bad.json" "$t/r3.json" 0.1.3 63 d a 1 x z 14.0

  echo "appcast composition (F-39)"
  cat > "$t/item.xml" <<'XML'
<item xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle"><title>0.3.0</title>
<enclosure url="c.zip" sparkle:version="50" sparkle:shortVersionString="0.3.0" sparkle:edSignature="x" length="1"/></item>
XML
  ok compose_appcast "$t/attr.xml" "$t/item.xml" "$t/new.xml"
  eq "$(grep -c '<item>' "$t/new.xml")" 3
  eq "$(grep -oE 'url="[a-z]\.zip"' "$t/new.xml" | head -1)" 'url="c.zip"'
  eq "$(max_appcast_build "$t/new.xml")" 50
  ok compose_appcast "" "$t/item.xml" "$t/first.xml"
  eq "$(grep -c '<item>' "$t/first.xml")" 1
  no compose_appcast "$t/new.xml" "$t/item.xml" "$t/dup.xml"
  printf '<rss><channel>' > "$t/broken.xml"
  no compose_appcast "$t/broken.xml" "$t/item.xml" "$t/bad.xml"

  if [ "$fails" -ne 0 ]; then echo "release-mac self-test: $fails failure(s)"; return 1; fi
  echo "release-mac self-test: all passed"
}

if [ "${1:-}" = "--self-test" ]; then self_test; exit $?; fi
# Used by release-ios.sh: the pin and checksum check on a SourcePackages directory.
if [ "${1:-}" = "--check-packages" ]; then
  check_source_packages "$ROOT/apple/Package.resolved" "${2:?SourcePackages directory}"; exit $?
fi

# ---------------------------------------------------------------------------
# Preflight: inputs, clean tree, monotonic build number.
# ---------------------------------------------------------------------------
MODE="${1:-release}"
case "$MODE" in release|--preflight) ;; *) die "unknown argument: $MODE" ;; esac

step "Preflight"
VERSION="${VERSION:?set VERSION, e.g. 0.1.0}"
is_semver "$VERSION" || die "VERSION must look like 1.2.3 (got '$VERSION')"
if [ "$MODE" = release ]; then
  : "${DEVELOPMENT_TEAM:?set DEVELOPMENT_TEAM to your Apple team id}"
  [[ "$DEVELOPMENT_TEAM" =~ ^[A-Z0-9]{10}$ ]] || die "DEVELOPMENT_TEAM must be a 10-character team id"
fi
git -C "$ROOT" rev-parse --git-dir >/dev/null 2>&1 || die "not a git checkout; releases are built from a commit"
COMMIT=$(git -C "$ROOT" rev-parse HEAD)
if [ -n "$(git -C "$ROOT" status --porcelain)" ]; then
  # XcodeGen globs source folders, so even untracked files end up in the build.
  [ "${ALLOW_DIRTY:-}" = 1 ] || die "working tree has uncommitted or untracked changes (ALLOW_DIRTY=1 to override)"
  echo "warning: releasing from a dirty working tree"
  COMMIT="$COMMIT-dirty"
fi
# Only main, exactly as pushed: a clean checkout of a contributor's branch must never be
# signed and published. ALLOW_NOT_MAIN=1 is for rehearsals with PUBLISH unset.
if [ "${ALLOW_NOT_MAIN:-}" = 1 ]; then
  [ "${PUBLISH:-}" != 1 ] || die "ALLOW_NOT_MAIN=1 cannot be combined with PUBLISH=1"
  echo "warning: not checking that HEAD is origin/main (ALLOW_NOT_MAIN=1)"
else
  git -C "$ROOT" fetch --quiet origin main || die "could not fetch origin/main"
  check_main_head "$ROOT" || die "release from a clean, pushed main (ALLOW_NOT_MAIN=1 to rehearse without publishing)"
fi
# Monotonic build number: commits reachable from HEAD. Release from main only, never
# rewrite its history, and keep BUILD greater than the published appcast (checked below).
BUILD="${BUILD:-$(git -C "$ROOT" rev-list --count HEAD)}"
is_build_number "$BUILD" || die "BUILD must be a positive integer (got '$BUILD')"

OUT="$ROOT/apple/.build/release/$VERSION-$BUILD"
rm -rf "$OUT"
mkdir -p "$OUT"
if fetch_previous_appcast "${PREVIOUS_APPCAST:-$FEED_URL}" "$OUT/previous-appcast.xml"; then
  check_appcast_versions "$OUT/previous-appcast.xml" || die "the published appcast has an item this script never wrote; do not re-sign it"
  check_build_increases "$BUILD" "$OUT/previous-appcast.xml" || die "CFBundleVersion must increase (F-13)"
  echo "build $BUILD > published $(max_appcast_build "$OUT/previous-appcast.xml" || true)"
else
  [ "${ALLOW_NO_PREVIOUS_APPCAST:-}" = 1 ] || die "could not read the previous appcast (ALLOW_NO_PREVIOUS_APPCAST=1 to skip the check)"
  echo "warning: previous appcast unavailable; build-number check skipped"
fi
RELEASES_URL="https://farhand.pmnotes.ai/downloads/releases.json"
fetch_previous_releases "$RELEASES_URL" "$OUT/previous-releases.json" || die "could not read the published releases.json"
echo "version $VERSION, build $BUILD, commit $COMMIT"
[ "$MODE" = --preflight ] && { echo "Preflight OK"; exit 0; }

# ---------------------------------------------------------------------------
# Archive with pinned dependencies only.
# ---------------------------------------------------------------------------
step "Archive"
cd "$ROOT/apple"
xcodegen generate --quiet
install_resolved
SP="$OUT/SourcePackages"
xcodebuild -project Farhand.xcodeproj -scheme FarhandMac -configuration Release \
  -archivePath "$OUT/Farhand.xcarchive" -derivedDataPath "$OUT/DerivedData" \
  -clonedSourcePackagesDirPath "$SP" -onlyUsePackageVersionsFromResolvedFile archive \
  DEVELOPMENT_TEAM="$DEVELOPMENT_TEAM" CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="Developer ID Application" \
  MARKETING_VERSION="$VERSION" CURRENT_PROJECT_VERSION="$BUILD" SPARKLE_PUBLIC_KEY="$SPARKLE_PUBLIC_KEY" \
  OTHER_CODE_SIGN_FLAGS="--timestamp --options=runtime"

step "Verify dependency pins"
cmp -s "$ROOT/apple/Package.resolved" Farhand.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved \
  || die "the build changed Package.resolved; dependency pins were not honoured"
check_source_packages "$ROOT/apple/Package.resolved" "$SP" || die "dependency check failed (F-14)"
echo "pins and binary checksums match"

cat > "$OUT/export.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>method</key><string>developer-id</string>
  <key>teamID</key><string>$DEVELOPMENT_TEAM</string>
  <key>signingStyle</key><string>manual</string>
</dict></plist>
PLIST
step "Export"
xcodebuild -exportArchive -archivePath "$OUT/Farhand.xcarchive" -exportOptionsPlist "$OUT/export.plist" -exportPath "$OUT/export"

APP="$OUT/export/Farhand.app"
ZIP="$OUT/Farhand-$VERSION.zip"

# Everything that must hold for the shipped bundle (F-38). Run on the export and again on
# the app unpacked from the final ZIP.
verify_app() { # app
  local app="$1" plist="$1/Contents/Info.plist"
  codesign --verify --deep --strict --verbose=2 "$app" || die "codesign verification failed: $app"
  check_codesign_details "$(codesign -dv --verbose=4 "$app" 2>&1)" "$DEVELOPMENT_TEAM" || die "signature check failed: $app"
  check_entitlements "$(codesign -d --entitlements - --xml "$app" 2>/dev/null)" || die "entitlement check failed: $app"
  check_plist_value "$plist" CFBundleIdentifier "$BUNDLE_ID" || die "Info.plist check failed"
  check_plist_value "$plist" CFBundleShortVersionString "$VERSION" || die "Info.plist check failed"
  check_plist_value "$plist" CFBundleVersion "$BUILD" || die "Info.plist check failed (F-13)"
  check_plist_value "$plist" SUPublicEDKey "$SPARKLE_PUBLIC_KEY" || die "Info.plist check failed"
  check_plist_value "$plist" SUFeedURL "$FEED_URL" || die "Info.plist check failed"
  check_plist_value "$plist" SURequireSignedFeed true || die "Info.plist check failed (F-39)"
  check_plist_value "$plist" SUVerifyUpdateBeforeExtraction true || die "Info.plist check failed (F-39)"
}

step "Verify export"
verify_app "$APP"

step "Notarize"
ditto -c -k --keepParent "$APP" "$ZIP"
xcrun notarytool submit "$ZIP" --keychain-profile farhand-notary --wait
xcrun stapler staple "$APP"
xcrun stapler validate "$APP"
rm "$ZIP" && ditto -c -k --keepParent "$APP" "$ZIP"
SPCTL=$(spctl --assess --type execute -vv "$APP" 2>&1) || die "Gatekeeper rejected the app: $SPCTL"
echo "$SPCTL"
grep -q 'source=Notarized Developer ID' <<<"$SPCTL" || die "Gatekeeper does not report a notarized Developer ID app"

step "Verify ZIP contents"
rm -rf "$OUT/zipcheck" && mkdir "$OUT/zipcheck"
ditto -x -k "$ZIP" "$OUT/zipcheck"
verify_app "$OUT/zipcheck/Farhand.app"
xcrun stapler validate "$OUT/zipcheck/Farhand.app"

step "DMG"
# A read-only disk image with the stapled app and an Applications shortcut, itself signed
# with the same Developer ID, notarized and stapled, so it opens cleanly from a browser.
DMG="$OUT/Farhand-$VERSION.dmg"
IDENTITY=$(security find-identity -v -p codesigning | grep "Developer ID Application" | grep "($DEVELOPMENT_TEAM)" | head -1 | awk '{print $2}')
[ -n "$IDENTITY" ] || die "no Developer ID Application identity for team $DEVELOPMENT_TEAM"
rm -rf "$OUT/dmgroot" && mkdir "$OUT/dmgroot"
ditto "$APP" "$OUT/dmgroot/Farhand.app"
ln -s /Applications "$OUT/dmgroot/Applications"
hdiutil create -volname "Farhand $VERSION" -srcfolder "$OUT/dmgroot" -fs HFS+ -format UDZO -ov "$DMG" >/dev/null
codesign --sign "$IDENTITY" --timestamp "$DMG"
xcrun notarytool submit "$DMG" --keychain-profile farhand-notary --wait
xcrun stapler staple "$DMG"
xcrun stapler validate "$DMG"
SPCTL=$(spctl --assess --type open --context context:primary-signature -vv "$DMG" 2>&1) || die "Gatekeeper rejected the DMG: $SPCTL"
grep -q 'source=Notarized Developer ID' <<<"$SPCTL" || die "Gatekeeper does not report a notarized DMG: $SPCTL"
# Mount where macOS chooses (/Volumes/...): a -mountpoint inside the build folder can be
# refused ("Permission denied"), e.g. on external volumes.
MNT=$(hdiutil attach -nobrowse -readonly "$DMG" | awk -F'\t' '/\/Volumes\//{print $NF}' | tail -1)
[ -d "$MNT" ] || die "could not mount the DMG"
DMG_OK=1; verify_app "$MNT/Farhand.app" && xcrun stapler validate "$MNT/Farhand.app" >/dev/null || DMG_OK=0
hdiutil detach "$MNT" >/dev/null
[ "$DMG_OK" = 1 ] || die "the app inside the DMG does not verify"
rm -rf "$OUT/dmgroot"
echo "DMG: $DMG"

# ---------------------------------------------------------------------------
# Sparkle signature. Tools come from this build's own, checksum-verified Sparkle artifact,
# never from a glob over other DerivedData folders (F-38).
# ---------------------------------------------------------------------------
step "Sparkle signature"
SPARKLE_BIN="$SP/artifacts/sparkle/Sparkle/bin"
for tool in sign_update generate_keys; do
  [ -x "$SPARKLE_BIN/$tool" ] || die "$SPARKLE_BIN/$tool not found"
  codesign --verify --strict "$SPARKLE_BIN/$tool" || die "$tool code signature is invalid"
done
KEYCHAIN_PUBLIC_KEY=$("$SPARKLE_BIN/generate_keys" -p) || die "generate_keys -p failed; is the Sparkle key in the keychain?"
[ "$KEYCHAIN_PUBLIC_KEY" = "$SPARKLE_PUBLIC_KEY" ] \
  || die "the keychain's Sparkle key does not match SPARKLE_PUBLIC_KEY; hosts would reject this update"
if ! ED_ATTRS=$("$SPARKLE_BIN/sign_update" "$ZIP"); then
  die "sign_update failed; nothing was released"
fi
ED_SIG=$(grep -oE 'sparkle:edSignature="[^"]+"' <<<"$ED_ATTRS" | cut -d'"' -f2)
[ -n "$ED_SIG" ] || die "sign_update printed no signature: $ED_ATTRS"
"$SPARKLE_BIN/sign_update" --verify "$ZIP" "$ED_SIG" || die "Sparkle signature does not verify"

step "Manifest"
ZIP_SHA=$(shasum -a 256 "$ZIP" | cut -d' ' -f1)
{
  echo "version=$VERSION"
  echo "build=$BUILD"
  echo "commit=$COMMIT"
  echo "zip=$(basename "$ZIP")"
  echo "zip_sha256=$ZIP_SHA"
  echo "dmg=$(basename "$DMG")"
  echo "dmg_sha256=$(shasum -a 256 "$DMG" | cut -d' ' -f1)"
  echo "sign_update_sha256=$(shasum -a 256 "$SPARKLE_BIN/sign_update" | cut -d' ' -f1)"
  echo "webrtc_xcframework_sha256=$WEBRTC_XCFRAMEWORK_SHA256"
  echo "sparkle_xcframework_sha256=$SPARKLE_XCFRAMEWORK_SHA256"
  echo "pins:"; resolved_pins "$ROOT/apple/Package.resolved" | sed 's/^/  /'
  echo "entitlements:"; codesign -d --entitlements - --xml "$APP" 2>/dev/null | plutil -convert xml1 -o - - | sed 's/^/  /'
} > "$OUT/release-manifest.txt"
cat "$OUT/release-manifest.txt"

step "Signed appcast"
cat > "$OUT/item.xml" <<ITEM
<item xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <title>$VERSION</title>
  <pubDate>$(LC_ALL=C date -u '+%a, %d %b %Y %H:%M:%S +0000')</pubDate>
  <sparkle:version>$BUILD</sparkle:version>
  <sparkle:shortVersionString>$VERSION</sparkle:shortVersionString>
  <sparkle:minimumSystemVersion>14.0</sparkle:minimumSystemVersion>
  <enclosure url="https://farhand.pmnotes.ai/downloads/$(basename "$ZIP")"
             sparkle:version="$BUILD" sparkle:shortVersionString="$VERSION"
             $ED_ATTRS type="application/octet-stream"/>
</item>
ITEM
PREV_FEED=""; [ -s "$OUT/previous-appcast.xml" ] && PREV_FEED="$OUT/previous-appcast.xml"
# Its items are carried into the feed signed below, so it must be the feed this key signed:
# otherwise whoever can write the bucket gets their items signed at the next release.
if [ -n "$PREV_FEED" ]; then
  "$SPARKLE_BIN/sign_update" --verify "$PREV_FEED" \
    || die "the published appcast.xml does not verify against the Sparkle key; it was changed after signing. Investigate before releasing."
fi
compose_appcast "$PREV_FEED" "$OUT/item.xml" "$OUT/appcast.xml" || die "could not build appcast.xml"
"$SPARKLE_BIN/sign_update" "$OUT/appcast.xml" >/dev/null || die "sign_update could not sign appcast.xml"
grep -q 'sparkle-signatures' "$OUT/appcast.xml" || die "appcast.xml has no embedded signature (F-39)"
"$SPARKLE_BIN/sign_update" --verify "$OUT/appcast.xml" || die "appcast.xml signature does not verify (F-39)"
[ "$(max_appcast_build "$OUT/appcast.xml")" = "$BUILD" ] || die "appcast.xml does not list build $BUILD first"
echo "appcast_sha256=$(shasum -a 256 "$OUT/appcast.xml" | cut -d' ' -f1)" >> "$OUT/release-manifest.txt"

step "Release list"
PREV_LIST=""; [ -s "$OUT/previous-releases.json" ] && PREV_LIST="$OUT/previous-releases.json"
compose_releases "$PREV_LIST" "$OUT/releases.json" "$VERSION" "$BUILD" "$(date -u +%Y-%m-%d)" \
  "$(basename "$DMG")" "$(stat -f %z "$DMG")" "$(shasum -a 256 "$DMG" | cut -d' ' -f1)" "$(basename "$ZIP")" 14.0 \
  || die "could not build releases.json"
cat "$OUT/releases.json"

# Upload order: archives first, then the list, then the feed, so nothing ever points at a
# file that isn't there yet. Do not edit appcast.xml after signing: hosts reject it.
UPLOADS=(
  "downloads/$(basename "$ZIP")|$ZIP|application/zip"
  "downloads/$(basename "$DMG")|$DMG|application/x-apple-diskimage"
  "downloads/releases.json|$OUT/releases.json|application/json"
  "appcast.xml|$OUT/appcast.xml|application/xml"
)
if [ "${PUBLISH:-}" = 1 ]; then
  step "Publish"
  # wrangler exactly as locked: never whatever `npx` would fetch on a checkout without node_modules.
  (cd "$ROOT/worker" && npm ci --silent) || die "npm ci failed in worker/"
  for u in "${UPLOADS[@]}"; do
    IFS='|' read -r key file type <<<"$u"
    (cd "$ROOT/worker" && npx --no-install wrangler r2 object put "farhand-updates/$key" --file "$file" --content-type "$type" --remote) \
      || die "upload of $key failed"
  done
  for u in "${UPLOADS[@]}"; do
    IFS='|' read -r key file type <<<"$u"
    live=$(curl -sS --max-time 120 "https://farhand.pmnotes.ai/$key" | shasum -a 256 | cut -d' ' -f1)
    [ "$live" = "$(shasum -a 256 "$file" | cut -d' ' -f1)" ] || die "https://farhand.pmnotes.ai/$key does not match the local file"
    echo "live: https://farhand.pmnotes.ai/$key"
  done
  loc=$(curl -sS -o /dev/null -w '%{redirect_url}' "https://farhand.pmnotes.ai/downloads/latest.dmg")
  [ "$loc" = "https://farhand.pmnotes.ai/downloads/$(basename "$DMG")" ] || die "latest.dmg redirects to '$loc'"
  echo "Published $VERSION ($BUILD)."
else
  echo
  echo "Publish with PUBLISH=1, or upload in this order (docs/setup.md 2b):"
  for u in "${UPLOADS[@]}"; do
    IFS='|' read -r key file type <<<"$u"
    echo "  npx --no-install wrangler r2 object put farhand-updates/$key --file $file --content-type $type --remote"
  done
fi
echo "Release ready: $ZIP, $DMG"
