-- Registers the Mintzo push app server as an external component of a Snikket server, reachable by
-- other servers over s2s (so users of any server can use it).
--
-- Install as <snikket_data>/prosody/push.cfg.lua (Snikket includes /snikket/prosody/*.cfg.lua last)
-- next to a secret file created with:
--     openssl rand -hex 24 > <snikket_data>/prosody/push-component-secret
-- The component lives at push.<SNIKKET_DOMAIN>. fpush connects to it on 127.0.0.1:5347, and remote
-- servers reach it on the s2s port Snikket already serves.
--
-- The certificate for push.<SNIKKET_DOMAIN> is kept apart from Snikket's own certificates and is
-- installed by certbot-deploy-hook.sh. It has to exist before Prosody starts.

Component ("push."..ENV_SNIKKET_DOMAIN)
	component_secret = FileLine("/snikket/prosody/push-component-secret")
	ssl = {
		key = "/snikket/prosody/push-cert/privkey.pem";
		certificate = "/snikket/prosody/push-cert/fullchain.pem";
	}
