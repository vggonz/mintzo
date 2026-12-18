-- Registers the Mintzo push app server as an external component of a Snikket server, reachable by
-- other servers over s2s (so users of any server can use it).
--
-- Install as <snikket_data>/prosody/push.cfg.lua (Snikket includes /snikket/prosody/*.cfg.lua last)
-- next to a secret file created with:
--     openssl rand -hex 24 > <snikket_data>/prosody/push-component-secret
-- The component lives at push.<SNIKKET_DOMAIN>. fpush connects to it on 127.0.0.1:5347, and remote
-- servers reach it on the s2s port Snikket already serves.
--
-- No TLS settings here: the certificate comes from Snikket's own one, which has to list
-- push.<SNIKKET_DOMAIN> as an extra name (SNIKKET_CERTBOT_OPTIONS, see docs/PUSH.md). Prosody finds it
-- by name, as it does for groups. and share. If the certificate is kept apart, use push-own-cert.cfg.lua.

Component ("push."..ENV_SNIKKET_DOMAIN)
	component_secret = FileLine("/snikket/prosody/push-component-secret")
