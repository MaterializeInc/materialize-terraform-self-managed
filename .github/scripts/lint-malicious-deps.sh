#!/bin/sh

# Fail if a lockfile pins a package that OSV lists as malicious (MAL-*).
# Ordinary vulnerabilities are left to cargo-deny and Renovate.

set -eu

# renovate: datasource=docker depName=ghcr.io/google/osv-scanner
image=ghcr.io/google/osv-scanner:v2.7.1@sha256:a70ffffc2bfd33482953e5d6b64c6fcdb30239717a07b0f0d3ab2859ce3e4cde

cd "$(git rev-parse --show-toplevel)"

out=$(mktemp)
trap 'rm -f "$out"' EXIT

# Lockfiles go in on stdin, so the scanner can't touch the checkout.
# osv-scanner exits 1 for any vulnerability.
status=0
git ls-files -z -- '*Cargo.lock' \
| tar --null -cf - -T - \
| docker run --rm -i --user 65534 --cap-drop ALL \
    --security-opt no-new-privileges --pids-limit 256 --entrypoint sh "$image" \
    -c 'mkdir /tmp/src && tar -xf - -C /tmp/src && exec /osv-scanner scan source -r --format json /tmp/src' \
    > "$out" || status=$?
if [ "$status" -gt 1 ]; then
    # Fail open only when osv.dev itself is down. Any other scanner error,
    # such as a crash on a crafted lockfile, still fails the build.
    code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 15 \
        -d '{}' https://api.osv.dev/v1/query || true)
    case $code in
    000 | 5??)
        echo "::warning::osv.dev is unavailable (HTTP $code), so the malicious-dependency check was skipped"
        exit 0
        ;;
    esac
    echo "osv-scanner failed with exit $status" >&2
    exit "$status"
fi

jq -e '[.results[]?.packages[]? | .package as $p | .vulnerabilities[]?
        | select([.id, (.aliases // [])[]] | any(startswith("MAL-")))
        | "\(.id): \($p.ecosystem) \($p.name) \($p.version)"]
       | (.[] | "malicious package: \(.)\n" | stderr), length == 0' "$out" > /dev/null
