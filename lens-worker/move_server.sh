#!/bin/sh
# Deploys owned-lens and points the app at it (x7b2/main/l), no new app needed.
#   sh move_server.sh            -> your Cloudflare account (after `npx wrangler login`)
#   sh move_server.sh --temporary -> a 60-minute preview account (prints a claim URL)
set -e
cd "$(dirname "$0")"
OUT=$(npx --yes wrangler deploy "$@" 2>&1)
echo "$OUT" | grep -E "Claim|workers.dev|rror" || true
URL=$(echo "$OUT" | grep -oE "https://[a-z0-9.-]+\.workers\.dev" | head -1)
[ -n "$URL" ] || { echo "no URL in wrangler output"; exit 1; }
curl -sf -m 30 "$URL/" > /dev/null || sleep 10
unset GH_TOKEN
SHA=$(gh api repos/Northy1809/x7b2/contents/l -q .sha 2>/dev/null || true)
C=$(printf '%s\n' "$URL" | base64 -w0)
gh api -X PUT repos/Northy1809/x7b2/contents/l -f message=update -f content="$C" ${SHA:+-f sha=$SHA} \
  -f "committer[name]=x" -f "committer[email]=x@users.noreply.github.com" -q .commit.sha > /dev/null
echo "app now uses $URL"
