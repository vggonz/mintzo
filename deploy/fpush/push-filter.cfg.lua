-- Loads mod_push_important_only on the Snikket's user host, so that only pushes that can show something readable
-- reach the push app server (see docs/PUSH.md, "Alerts with nothing to read").
--
-- Install as <snikket_data>/prosody/push-filter.cfg.lua. The module itself has to be visible to Prosody: mount
-- ./fpush/mod_push_important_only into the snikket_server service as
-- /etc/prosody/modules/mod_push_important_only (read-only), as docker-compose.fpush.yml shows.
--
-- Snikket includes /snikket/prosody/*.cfg.lua after its last host block, where plain options would land on the
-- wrong host; naming the host again switches back to it without touching what Snikket already set there.

VirtualHost (ENV_SNIKKET_DOMAIN)
	modules_enabled: append { "push_important_only" }
