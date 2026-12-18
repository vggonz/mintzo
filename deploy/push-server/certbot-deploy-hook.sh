#!/bin/sh
# certbot deploy hook for the standalone push stack: copies the issued or renewed certificate to ./certs/live/<domain>
# (the layout prosody.cfg.lua expects, with the key readable by the Prosody container user) and reloads Prosody.
#   certbot certonly --standalone -d push.example.org --deploy-hook "$PWD/certbot-deploy-hook.sh"
set -eu

dir=$(cd "$(dirname "$0")" && pwd)
domain=$(basename "$RENEWED_LINEAGE")
dest="$dir/certs/live/$domain"

install -d -m 755 "$dest"
install -m 644 "$RENEWED_LINEAGE/fullchain.pem" "$dest/fullchain.pem"
install -o 100 -g 102 -m 600 "$RENEWED_LINEAGE/privkey.pem" "$dest/privkey.pem"

# Prosody only reloads certificates on SIGHUP. The container is a no-op if the stack is not up yet.
cd "$dir"
docker compose exec -T prosody prosodyctl reload --force || true
