#!/bin/sh
# certbot deploy hook for the push component hosted inside a Snikket server, for a push.<snikket domain>
# certificate that is kept apart from Snikket's own one (not needed when that name is an extra name of
# Snikket's certificate: its certificate manager and daily refresh already do the work).
#
# Copies the certificate for push.<snikket domain> to <snikket dir>/snikket_data/prosody/push-cert/
# (where push-own-cert.cfg.lua expects it, with the owner Snikket's Prosody runs as) and makes Prosody load it.
#
#   SNIKKET_DIR=/srv/snikket certbot certonly <your usual authenticator> -d push.chat.example.org \
#       --deploy-hook /path/to/deploy/fpush/certbot-deploy-hook.sh
#
# Pass the hook when the certificate is first issued: certbot stores it in the renewal configuration, so
# it only runs for this certificate. Set SNIKKET_DIR in the environment certbot runs in (for example with
# `--deploy-hook "env SNIKKET_DIR=/srv/snikket /path/to/certbot-deploy-hook.sh"`).
set -eu

: "${RENEWED_LINEAGE:?run this script as a certbot deploy hook}"
: "${SNIKKET_DIR:?set SNIKKET_DIR to the directory with the Snikket docker-compose file}"
CONTAINER="${SNIKKET_CONTAINER:-snikket}"

data="$SNIKKET_DIR/snikket_data"
dest="$data/prosody/push-cert"
uid="$(stat -c %u "$data")"
gid="$(stat -c %g "$data")"

install -d -m 750 -o "$uid" -g "$gid" "$dest"
install -m 644 -o "$uid" -g "$gid" "$RENEWED_LINEAGE/fullchain.pem" "$dest/fullchain.pem"
install -m 600 -o "$uid" -g "$gid" "$RENEWED_LINEAGE/privkey.pem" "$dest/privkey.pem"

# A reload is enough for Prosody to pick up the new files; fall back to a restart if it is refused.
docker exec "$CONTAINER" prosodyctl --root reload || docker restart "$CONTAINER"
