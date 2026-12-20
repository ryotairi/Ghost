# Ghost

**English** · [Русский](README.md)

**A clean, one-tap app for getting online through your own proxy subscription.**

If your provider gave you a subscription link (or a config), Ghost is what turns it
into a working connection — no terminals, no JSON editing, no guesswork.

Ghost is only the client. It doesn't sell servers or hand out access: you bring your
subscription, Ghost does the rest.

## What you get

- **Connect in one tap.** A big button, a live status, and your upload/download
  traffic and uptime right on the dashboard.
- **Check what the world sees.** One tap shows the public IP and country your
  connection comes out of.
- **All your subscriptions in one place.** Paste a link, import a config, or scan a QR
  code on Android. Update a single subscription or all of them at once.
- **Traffic and expiry at a glance.** If your provider reports it, Ghost shows how much
  you've used, how much is left, and when it runs out.
- **Server picking that makes sense.** Servers are grouped per subscription, with a
  ping next to each one. Test one, test the whole group, or let it auto-select.
- **Works with the links you already have.** Including *encrypted* links made for Happ
  and v2rayTun — Ghost decrypts them for you and sets everything up.
- **Lots of protocols.** VLESS (with REALITY and XHTTP), Shadowsocks, Jitsi tunneling
  (olcrtc), slipstream (DNS tunneling) and more — see
  [ghost-box](https://source.extera.xyz/rustyraven/ghost-box) for the full list.
- **Extra protection with WARP.** Put Cloudflare WARP at the end of the chain so even
  your proxy provider sees less of you.
- **Split tunneling (Android).** Choose exactly which apps go through the tunnel and
  which connect directly.
- **Your own rules.** Send sites, IPs, ports or apps through the proxy, directly, or
  block them — without touching the config.
- **See what's happening.** A live list of connections and readable logs for when
  something refuses to load.
- **Looks the way you want.** Material 3, light and dark themes, true-black mode for
  OLED screens, a choice of accent colors, and English or Russian.

## Getting started

1. **Install Ghost.** Builds are published in our [Telegram channel](https://t.me/ghostproxyapp).
2. **Add a profile.** Open *Profiles*, tap **+**, and paste your subscription link or
   config (or scan a QR code on Android).
3. **Connect.** Pick a server if you like, then hit the big button. On Android, allow
   the VPN connection when the system asks.

That's it. Ghost remembers your setup, so next time it's just one tap.

## Platforms

- **Android** — full VPN mode, split tunneling, QR scanning.
- **Linux, Windows, macOS** — Ghost runs local proxy ports (mixed, HTTP, SOCKS) and can
  switch the system proxy on for you. The desktop build has no VPN interface.

## Privacy

- No accounts, no sign-up, no telemetry. Your profiles, settings and device identity
  stay on your device.
- Ghost only sends a device ID to a subscription's server when that subscription asks
  for it — and you can turn that off per profile.
- Ghost keeps its own traffic out of the tunnel, so subscriptions can still update
  while you're connected.

## FAQ

**Does Ghost give me a subscription?**
No. Ghost is a client for sing-box. You need a subscription or config from a provider.

**Why does Android ask for VPN permission?**
That's how any app routes your traffic through a proxy on Android. Nothing is sent
anywhere except through the connection you set up.

**Where are my profiles stored?**
On this device only. Deleting a profile removes it for good.

**Something won't load.**
Open *Logs* and see what the connection says. Still stuck? Ask in our
[Telegram channel](https://t.me/ghostproxyapp) — include the log lines, that usually
solves it fast.

## Donate

Ghost is free and open source. Donations pay for development and keep the project's
servers running. We share a [support page](https://extera.xyz/support/) with our other
project, Extera — the addresses below are the same.

Choose an asset and copy its address. Before sending, check that your wallet is using
the correct asset and network.

- **Litecoin (preferred)** — LTC
  `ltc1qwg9v9qrud589y04yec6dnt934hel23f37kuekx`
- **Bitcoin** — BTC
  `bc1qxzrlyqvdwdt8yd4tcwst6grapsazfxlrp5urr9`
- **Ethereum** — ETH
  `0x6DB56068a7838c31F5952dC4BD40dF40582c04e2`
- **USDT ERC-20 (Ethereum)**
  `0x3419B5C3ef84b21e0d41E2D89EbAaB64a799014b`
- **USDT TRC-20 (TRON)**
  `TPEzepKVHo5FG4g7UKEg77EHoPootj8THo`
- **TON**
  `UQB2J3ajclGZ95OVPqu0_F-0S-y1lROIwwr8nKF_f5rZrTfR`

Not all support is financial. Code, feedback and people helping each other make the
project better too — the [Telegram channel](https://t.me/ghostproxyapp) is a good place
to start.

## Links

- Telegram channel — https://t.me/ghostproxyapp
- Under the hood: ghost-box — https://source.extera.xyz/rustyraven/ghost-box
- Source code — https://source.extera.xyz/rustyraven/Ghost
