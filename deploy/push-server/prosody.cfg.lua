-- Prosody host for a standalone XEP-0357 push app server (fpush): a single external component, no users,
-- no client connections, nothing stored on disk. Other servers reach it over s2s (5269); fpush connects to it
-- as an XEP-0114 component on the internal Docker network only.

local push_domain = ENV_PUSH_DOMAIN or error("PUSH_DOMAIN is not set")

pidfile = "/var/run/prosody/prosody.pid"
admins = {}
storage = "memory"

modules_enabled = { "tls"; "dialback"; "ping"; }

-- Client, web and legacy-TLS listeners are not used.
c2s_ports = {}
legacy_ssl_ports = {}
http_ports = {}
https_ports = {}

s2s_ports = { 5269 }
-- Encrypted links only, but dialback is allowed for servers with a certificate that cannot be verified: a push
-- publication carries a token and a counter, so authenticating the sender adds little.
s2s_require_encryption = true
s2s_secure_auth = false

-- Not published on the host: only the fpush container can reach it.
component_ports = { 5347 }
component_interfaces = { "0.0.0.0" }

allow_registration = false

log = { { levels = { min = "info" }, to = "console" } }

Component (push_domain)
    component_secret = FileLine("/run/secrets/component-secret")
    ssl = {
        key = "/etc/letsencrypt/live/" .. push_domain .. "/privkey.pem";
        certificate = "/etc/letsencrypt/live/" .. push_domain .. "/fullchain.pem";
    }

-- Prosody refuses to start without a VirtualHost. This placeholder has no users and is never reachable.
VirtualHost "localhost"
    modules_disabled = { "s2s" }
