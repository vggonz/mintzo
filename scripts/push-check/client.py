#!/usr/bin/env python3
"""Drives the client side of XEP-0357 against a real account, without any app.

    pip install slixmpp
    client.py enable --jid me@chat.example.org --push-jid push.chat.example.org
    client.py send   --jid friend@chat.example.org --to me@chat.example.org [--kind chat-state]

`enable` registers a fake device token with the account and disconnects, so the account is
offline. `send` then sends it a message from another account, which makes the server publish
a push to the app server. `--kind` picks what is sent: a text message (default), a typing
indicator, a delivery receipt, an OMEMO key transport (no payload) or an OMEMO message with a
payload; the last two carry made-up keys, which is all the server looks at. The password is
asked on the terminal (or read from the XMPP_PASSWORD variable) and is never stored or sent
anywhere but to the XMPP server.
"""

import argparse
import asyncio
import getpass
import os
import secrets
import ssl
import xml.etree.ElementTree as ET

import slixmpp
from slixmpp.exceptions import IqError, IqTimeout

ENABLE = (
    "<enable xmlns='urn:xmpp:push:0' jid='{jid}' node='{node}'>"
    "<x xmlns='jabber:x:data' type='submit'>"
    "<field var='FORM_TYPE'><value>http://jabber.org/protocol/pubsub#publish-options</value></field>"
    "<field var='pushModule'><value>{module}</value></field>"
    "</x></enable>"
)


# Payloads for `send --kind`; everything but the first has no <body>, like what real clients send.
EXTRAS = {
    "chat-state": "<composing xmlns='http://jabber.org/protocol/chatstates'/>",
    "receipt": "<received xmlns='urn:xmpp:receipts' id='made-up-id'/>",
    "omemo-key-transport": (
        "<encrypted xmlns='eu.siacs.conversations.axolotl'><header sid='1'>"
        "<key rid='2'>AAAA</key><iv>AAAA</iv></header></encrypted>"
    ),
    "omemo-message": (
        "<encrypted xmlns='eu.siacs.conversations.axolotl'><header sid='1'>"
        "<key rid='2'>AAAA</key><iv>AAAA</iv></header><payload>AAAA</payload></encrypted>"
    ),
}


class Client(slixmpp.ClientXMPP):
    def __init__(self, args, password):
        super().__init__(args.jid, password)
        self.args = args
        self.exit_code = 1
        if args.cafile:
            self.ssl_context = ssl.create_default_context(cafile=args.cafile)
        self.add_event_handler("session_start", self.on_start)
        self.add_event_handler("failed_auth", self.on_failed_auth)

    def on_failed_auth(self, _):
        print("authentication failed")
        self.disconnect()

    async def on_start(self, _):
        self.send_presence()
        if self.args.command == "enable":
            await self.enable()
        else:
            self.send_kind()
            print(f"{self.args.kind} sent to {self.args.to}")
            self.exit_code = 0
        await asyncio.sleep(1)
        self.disconnect()

    def send_kind(self):
        extra = EXTRAS.get(self.args.kind)
        if extra is None:
            self.send_message(mto=self.args.to, mbody=self.args.body, mtype="chat")
            return
        message = self.make_message(mto=self.args.to, mtype="chat")
        message.xml.append(ET.fromstring(extra))
        message.send()

    async def enable(self):
        node = self.args.node or secrets.token_hex(32)
        iq = self.make_iq_set()
        iq.append(ET.fromstring(ENABLE.format(jid=self.args.push_jid, node=node, module=self.args.module)))
        try:
            await iq.send()
        except IqError as error:
            print(f"enable rejected: {error.iq['error']['condition']} {error.iq['error']['text']}")
        except IqTimeout:
            print("enable timed out")
        else:
            print(f"enabled push for node {node} on {self.args.push_jid}")
            self.exit_code = 0


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    sub = parser.add_subparsers(dest="command", required=True)
    for name in ("enable", "send"):
        command = sub.add_parser(name)
        command.add_argument("--jid", required=True, help="account to log in with")
        command.add_argument("--host", help="server address, if different from the JID domain")
        command.add_argument("--port", type=int, default=5222)
        command.add_argument("--cafile", help="extra CA bundle, for a server with a private certificate")
    enable = sub.choices["enable"]
    enable.add_argument("--push-jid", required=True, help="domain of the push component")
    enable.add_argument("--node", help="fake device token (64 random hex characters by default, like an APNs token)")
    enable.add_argument("--module", default="test", help="value of the pushModule field")
    send = sub.choices["send"]
    send.add_argument("--to", required=True, help="account that enabled push (must be offline)")
    send.add_argument("--body", default="push check")
    send.add_argument("--kind", default="message", choices=["message", *EXTRAS], help="what to send (default: a text message)")
    args = parser.parse_args()

    password = os.environ.get("XMPP_PASSWORD") or getpass.getpass(f"Password for {args.jid}: ")
    raise SystemExit(asyncio.run(run(args, password)))


async def run(args, password):
    client = Client(args, password)
    if args.host:
        client.connect(host=args.host, port=args.port)
    else:
        client.connect()
    await client.disconnected
    return client.exit_code


if __name__ == "__main__":
    main()
