-- Keeps pushes that could not show anything readable from reaching the push app server.
--
-- mod_cloud_notify publishes to the app server for every stanza a sleeping client misses: presence, chat states,
-- receipts, reactions, PEP updates, OMEMO key transports. It marks the ones worth a visible alert as "important"
-- (a message with a body, an encrypted message, a call proposal) and expects the app server to tell them apart.
-- fpush does not: each publish becomes the same "New Message" alert on the phone, so a contact going online or
-- typing would wake it with nothing to read. This module drops those publishes before they leave the server.
--
-- Load it on the user host. Nothing else changes: registrations, important pushes and the rate limit are untouched.

local carbons = "urn:xmpp:carbons:2";
local forward = "urn:xmpp:forward:0";

local encrypted_namespaces = { "eu.siacs.conversations.axolotl", "urn:xmpp:omemo:2" };

-- A forwarded copy (carbon) is judged by the message inside it.
local function unwrap(stanza)
	return stanza:find("{" .. carbons .. "}/{" .. forward .. "}/{jabber:client}message") or stanza;
end

-- OMEMO messages without a payload only hand over keys; there is nothing for the user to read.
local function is_key_transport(stanza)
	for _, namespace in ipairs(encrypted_namespaces) do
		local encrypted = stanza:get_child("encrypted", namespace);
		if encrypted then
			return encrypted:get_child("payload") == nil;
		end
	end
	return false;
end

module:hook("cloud_notify/push", function (event)
	if not event.important then
		event.reason = "nothing to read (not an important stanza)";
		return true;
	end
	local stanza = event.original_stanza;
	if stanza and stanza.name == "message" and is_key_transport(unwrap(stanza)) then
		event.reason = "nothing to read (OMEMO key transport)";
		return true;
	end
end);
