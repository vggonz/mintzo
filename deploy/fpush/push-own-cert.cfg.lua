-- Alternative to push.cfg.lua for a push.<SNIKKET_DOMAIN> certificate that is NOT part of Snikket's own
-- certificate: one issued by a separate certbot and installed by certbot-deploy-hook.sh.
--
-- Install it as <snikket_data>/prosody/push.cfg.lua (Snikket includes /snikket/prosody/*.cfg.lua last)
-- next to the secret file described in push.cfg.lua. The certificate has to exist before Prosody starts.

Component ("push."..ENV_SNIKKET_DOMAIN)
	component_secret = FileLine("/snikket/prosody/push-component-secret")
	ssl = {
		key = "/snikket/prosody/push-cert/privkey.pem";
		certificate = "/snikket/prosody/push-cert/fullchain.pem";
	}
