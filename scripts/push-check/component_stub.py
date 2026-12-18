#!/usr/bin/env python3
"""Fake XEP-0357 push app server, for checking an XMPP server without APNs credentials.

It connects to the XMPP server as an external component (XEP-0114), logs every push
publication it receives and answers with an IQ result, which is what a real app server
(fpush) does before talking to APNs. Standard library only.

    component_stub.py --domain push.chat.example.org --secret-file push-component-secret
"""

import argparse
import asyncio
import hashlib
import sys
import time
import xml.etree.ElementTree as ET
from xml.sax.saxutils import quoteattr

NS_COMPONENT = "jabber:component:accept"
NS_STREAM = "http://etherx.jabber.org/streams"
NS_DISCO_INFO = "http://jabber.org/protocol/disco#info"
NS_PUBSUB = "http://jabber.org/protocol/pubsub"
NS_PUSH = "urn:xmpp:push:0"
NS_DATA = "jabber:x:data"


def log(message):
    print(f"{time.strftime('%H:%M:%S')} {message}", flush=True)


def form_fields(element):
    fields = {}
    for form in element.iter(f"{{{NS_DATA}}}x"):
        for field in form.findall(f"{{{NS_DATA}}}field"):
            value = field.findtext(f"{{{NS_DATA}}}value", default="")
            fields[field.get("var", "?")] = value
    return fields


def reply(stanza, body=""):
    attrs = f"type='result' id={quoteattr(stanza.get('id', ''))}"
    if stanza.get("from"):
        attrs += f" to={quoteattr(stanza.get('from'))}"
    if stanza.get("to"):
        attrs += f" from={quoteattr(stanza.get('to'))}"
    return f"<iq xmlns='{NS_COMPONENT}' {attrs}>{body}</iq>"


def error_reply(stanza, condition):
    attrs = f"type='error' id={quoteattr(stanza.get('id', ''))}"
    if stanza.get("from"):
        attrs += f" to={quoteattr(stanza.get('from'))}"
    if stanza.get("to"):
        attrs += f" from={quoteattr(stanza.get('to'))}"
    return (
        f"<iq xmlns='{NS_COMPONENT}' {attrs}><error type='cancel'>"
        f"<{condition} xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'/></error></iq>"
    )


def handle_iq(stanza):
    publish = stanza.find(f"{{{NS_PUBSUB}}}pubsub/{{{NS_PUBSUB}}}publish")
    if stanza.get("type") == "set" and publish is not None:
        log(f"PUSH from {stanza.get('from')} node={publish.get('node')!r}")
        notification = publish.find(f".//{{{NS_PUSH}}}notification")
        if notification is not None:
            log(f"  notification fields: {form_fields(notification)}")
        options = stanza.find(f"{{{NS_PUBSUB}}}pubsub/{{{NS_PUBSUB}}}publish-options")
        if options is not None:
            log(f"  publish-options:     {form_fields(options)}")
        return reply(stanza)
    if stanza.get("type") == "get" and stanza.find(f"{{{NS_DISCO_INFO}}}query") is not None:
        return reply(
            stanza,
            f"<query xmlns='{NS_DISCO_INFO}'>"
            "<identity category='gateway' type='push' name='Push stub'/>"
            f"<feature var='{NS_PUSH}'/></query>",
        )
    log(f"unhandled iq {stanza.get('type')} from {stanza.get('from')}")
    return error_reply(stanza, "service-unavailable")


async def run(args):
    secret = open(args.secret_file, encoding="utf-8").read().strip()
    reader, writer = await asyncio.open_connection(args.host, args.port)
    log(f"connected to {args.host}:{args.port}, claiming {args.domain}")
    writer.write(
        (
            f"<?xml version='1.0'?><stream:stream xmlns='{NS_COMPONENT}' "
            f"xmlns:stream='{NS_STREAM}' to={quoteattr(args.domain)}>"
        ).encode()
    )
    parser = ET.XMLPullParser(events=("start", "end"))
    depth = 0
    root = None
    while True:
        data = await reader.read(65536)
        if not data:
            log("connection closed by the server")
            return 1
        parser.feed(data)
        for event, element in parser.read_events():
            if event == "start":
                depth += 1
                if depth == 1:
                    root = element
                    digest = hashlib.sha1((element.get("id", "") + secret).encode()).hexdigest()
                    writer.write(f"<handshake>{digest}</handshake>".encode())
                continue
            depth -= 1
            if depth != 1:
                continue
            root.remove(element)
            if element.tag == f"{{{NS_COMPONENT}}}handshake":
                log("handshake accepted, waiting for pushes")
            elif element.tag == f"{{{NS_STREAM}}}error":
                log(f"stream error: {[child.tag for child in element]}")
                return 1
            elif element.tag == f"{{{NS_COMPONENT}}}iq":
                writer.write(handle_iq(element).encode())
            await writer.drain()


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("--domain", required=True, help="component domain declared in the XMPP server")
    parser.add_argument("--secret-file", required=True, help="file holding the component secret")
    parser.add_argument("--host", default="127.0.0.1")
    parser.add_argument("--port", type=int, default=5347)
    args = parser.parse_args()
    try:
        sys.exit(asyncio.run(run(args)))
    except KeyboardInterrupt:
        pass


if __name__ == "__main__":
    main()
