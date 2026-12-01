"""Build a ten-minute macOS acceptance profile for the local RelayDesk test services."""

import argparse
import base64
import json
import plistlib
import uuid
from pathlib import Path


DOMAINS = ["claude.ai", "claude.com", "anthropic.com", "claudeusercontent.com", "claude.app", "claudemcpcontent.com", "clau.de"]
IDENTIFIER = "app.relaydesk.test.client-routing"


def payload(kind, identifier, title):
    return {
        "PayloadType": kind,
        "PayloadIdentifier": identifier,
        "PayloadVersion": 1,
        "PayloadUUID": str(uuid.uuid4()).upper(),
        "PayloadDisplayName": title,
    }


def make_profile(public_key):
    pac = r"""function FindProxyForURL(url, host) {
    host = host.toLowerCase().replace(/\.$/, "");
    var domains = DOMAINS;
    for (var i = 0; i < domains.length; i++) {
        if (host === domains[i] || dnsDomainIs(host, "." + domains[i])) {
            return "PROXY 127.0.0.1:18891";
        }
    }
    return "DIRECT";
}""".replace("DOMAINS", json.dumps(DOMAINS))
    chrome = payload("com.google.Chrome", IDENTIFIER + ".chrome", "Chrome — домены Claude")
    chrome["ProxySettings"] = {
        "ProxyMode": "pac_script",
        "ProxyPacUrl": "data:application/x-ns-proxy-autoconfig;base64,"
        + base64.b64encode(pac.encode("ascii")).decode("ascii"),
        "ProxyPacMandatory": True,
    }
    desktop = payload("com.anthropic.claudefordesktop", IDENTIFIER + ".desktop", "Claude Desktop")
    desktop["egressProxyUrl"] = "http://127.0.0.1:18892"
    relay = payload("com.apple.relay.managed", IDENTIFIER + ".relay", "Сетевой релей macOS")
    relay.update(
        MatchDomains=[*DOMAINS, "www.example.org"],
        AllowDNSFailover=False,
        Relays=[{"HTTP2RelayURL": "https://127.0.0.1:19943", "RawPublicKeys": [public_key]}],
    )
    profile = payload("Configuration", IDENTIFIER, "RelayDesk — проверка защиты Claude")
    profile.update(
        PayloadScope="User",
        DurationUntilRemoval=600.0,
        PayloadRemovalDisallowed=False,
        PayloadDescription=(
            "Проверка на 10 минут. Требуются три работающие локальные службы RelayDesk. "
            "Claude Desktop применяет прокси после перезапуска. В Chrome остальные сайты "
            "используют системный сетевой маршрут. Настройки прокси расширений Chrome "
            "временно уступают этому правилу. Контрольный домен релея — www.example.org."
        ),
        PayloadContent=[relay, chrome, desktop],
    )
    return profile


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("public_key", type=Path, help="DER SubjectPublicKeyInfo, P-256")
    parser.add_argument("output", type=Path, help="new .mobileconfig file")
    args = parser.parse_args()
    key = args.public_key.read_bytes()
    # DER SubjectPublicKeyInfo header for an uncompressed P-256 EC public key.
    header = bytes.fromhex("3059301306072a8648ce3d020106082a8648ce3d03010703420004")
    if len(key) != len(header) + 64 or not key.startswith(header):
        parser.error("expected a DER-encoded P-256 public key")
    with args.output.open("xb") as output:
        plistlib.dump(make_profile(key), output)
