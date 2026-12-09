---
name: "urnetwork-residential-proxy"
title: "URnetwork Residential Proxy: Register, Pin, Vet, and Host"
description: "Register a URnetwork account, pin and vet residential exit nodes, host them behind 3x-ui (Trojan/WSS/TLS), output client formats, and monitor for provider outages."
type: skill
tags: [urnetwork, residential-proxy, 3x-ui, xray, trojan, quantumult-x]
created: 2026-12-09
updated: 2026-12-09
author: scriptsmay
status: active
---

# URnetwork Residential Proxy: Register, Pin, Vet, and Host

## Know the plan limits before you start

- Treat the free plan as exactly 1 active hosted proxy and 30 GiB of traffic per day, no matter what older guides say about 5 slots.

- Know that UR Pro raises the cap to 20 active proxies for $5 a month or $40 a year, and adds SOCKS5 and WireGuard.

- Never create multiple accounts to route around the free plan limit. Same-domain emails and a shared registration IP make the accounts trivially linkable, and a linked ban kills the good nodes on the main account too.

- Expect every pinned provider to go offline eventually. A pin lasts only while that member device stays online, so plan the monitoring step from the start.

## Register the account and get the API key

- Register at ur.io with an email the user controls, read the verification code from that mailbox, and finish verification before touching the API.

- Skip the settings-page auth code flow for programmatic access. It can return Invalid auth code even with a fresh code.

- Call `POST https://api.bringyour.com/auth/login-with-password` with the account email and password to get a JWT, then call the account API key endpoint with that JWT to mint the long-term key that starts with `urn_`.

- Store the password, JWT, and API key in separate files with 600 permissions. Never print a key or token in chat, a report, or a log, and never write one into this skill.

- Use the deployment helper at `references/urn.py` (copy to `~/workspace/urnetwork/urn.py` or run directly) for draws, provider lists, and removals. It reads the stored API key from `$URNETWORK_KEY_FILE` or `~/.config/urnetwork/api_key`.

## Pin one provider per account

- Enumerate the live pool first with `POST /network/find-providers2` for the target location. Draw blind only when you want a random sample, because a blind draw rotates exits.

- Pin a chosen provider by creating the proxy with that provider's client_id in the connect location. Record the provider client_id, the proxy client_id, the edge host and port, and the auth token in a 600-permission ledger file.

- Free the slot before re-pinning. `POST /network/remove-client` with the old proxy client_id releases it, and a single 400 from that endpoint can be transient, so retry once before concluding it failed.

- Do not trust `GET /network/clients` to list hosted proxies. It can return an empty list while proxies are alive, so verify a proxy by using it, not by listing it.

## Vet the exit before you keep it

- Test the exit IP at least 3 times through the new proxy with an IP echo service. Keep the pin only if all tests return the same IP.

- Check the IP on ip-api. Require `proxy` false and `hosting` false, and prefer a large consumer ISP such as a national fiber or cable brand over a small or unknown ASN.

- Check the IP on Scamalytics. Require a fraud score of 10 or lower and No on every external blacklist.

- Report the Scamalytics Residential Proxy flag honestly when it is Yes. It means another proxy network has shared that address before, so the address is usable but not pristine.

- Measure real throughput with a 1 MB download through the proxy. Expect roughly 3 to 8 Mbps from a free residential provider, and say the measured number rather than a guess.

## Host the proxy through 3x-ui on the user's server

- Add one outbound per pinned proxy in the xray template, protocol `http`, with the edge host and port as the server and the proxy auth token as the user with an empty password.

- Add one inbound per country, Trojan over WebSocket over TLS on its own port, and route that inbound's traffic to the matching outbound.

- Write 3x-ui clients through the database, not the panel API. A client needs a row in `clients`, a link row in `client_inbounds`, and a row in `client_traffics`, then a restart of the x-ui service before the generated config picks it up.

- Open the host firewall by inserting the ACCEPT rule before the terminal REJECT rule with `iptables -I`, then verify the live chain order with `iptables -S INPUT`. Appending with `iptables -A` lands the rule after REJECT and silently drops the traffic.

- Back up the x-ui database before every change, and verify end to end through the public inbound afterwards. A local xray test client needs the server certificate SHA-256 fingerprint as `pinnedPeerCertSha256` in hex when the server uses a self-signed certificate.

## Give the user client-ready formats

- Convert share links before handing them to a Quantumult X user. Quantumult X does not parse `trojan://` links and needs its own one-line form with `trojan=host:port`, `password=`, `obfs=wss`, `obfs-host=`, `obfs-uri=`, and `tag=`.

- Read node passwords and WebSocket paths from the server database when you build that line. Never write them from memory, because a wrong path or password fails silently.

- Set `tls-verification=false` in the Quantumult X line when the server certificate is self-signed, and tell the user to enable the allow-insecure option in any other client for the same reason.

## Watch for provider death and re-pin

- Fold an exit check into the host's existing daily inspection instead of adding a new alert channel. Compare each outbound's live exit IP against the ledger value, pass silently when they match, and flag a change or two failed tests as a probable provider outage.

- Confirm an outage from two networks before re-pinning, and use a second healthy proxy as the control so you can tell a dead provider from a dead network.

- Re-pin in this order when a provider dies: check the live provider list for that location, remove the dead proxy, pin the best remaining provider, vet it with the full checks above, update the server outbound, re-verify end to end, then update the ledger and the inspection's expected IP.
