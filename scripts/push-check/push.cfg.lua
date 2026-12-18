-- Registers the push app server as an external component of a Snikket server.
--
-- Install as <snikket_data>/prosody/push.cfg.lua (Snikket includes /snikket/prosody/*.cfg.lua
-- last), next to a secret file created with:
--     openssl rand -hex 24 > <snikket_data>/prosody/push-component-secret
-- The push component then lives at push.<SNIKKET_DOMAIN> and listens on 127.0.0.1:5347.

Component ("push."..ENV_SNIKKET_DOMAIN)
	component_secret = FileLine("/snikket/prosody/push-component-secret")
