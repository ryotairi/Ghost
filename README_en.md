# Ghost

**English** · [Русский](README.md)

**An app that connects you to the internet through any proxy subscription.**

## What you get

- **Subscription updates behind allowlists.** Using secret technology (Yandex Translate), you can refresh your subscription even when only allowlisted sites are reachable, and the subscription contents stay hidden from Yandex thanks to [our proxy that encrypts subscriptions](https://source.extera.xyz/rustyraven/ghost-subscription-server).
- **See what the world sees.** One tap shows your public IP and the country you appear to connect from.
- **All subscriptions in one place.** Paste a link, paste a config, or scan a QR code on Android. Refresh one subscription or all of them at once.
- **Traffic and expiry at a glance.** If your provider reports them, Ghost shows how much you have used, how much is left and when the subscription ends.
- **Clear server selection.** Servers are grouped by subscription, with each server's ping right next to it.
- **Support for links you already have.** Including *encrypted* links for Happ and v2rayTun — Ghost decrypts them for you.
- **Many protocols.** VLESS (including REALITY and XHTTP), Shadowsocks, tunneling over Jitsi (olcrtc), slipstream (DNS tunneling) and more — see the full list in the [ghost-box](https://source.extera.xyz/rustyraven/ghost-box) repository.
- **Extra protection with WARP.** Put Cloudflare WARP at the end of the chain so that even your proxy provider sees less.
- **Split tunneling (Android).** Choose which apps go through the tunnel and which connect directly.
- **Your own rules.** Route sites, IPs, ports and apps through the proxy, directly, or block them — without touching the config.
- **See what is going on.** A list of active connections and clear logs for when something will not open.

## Getting started

1. **Install Ghost.** Builds are published [here](https://source.extera.xyz/rustyraven/Ghost/releases).
2. **Add a profile.** Open “Profiles”, tap **+** and paste a subscription link or config (on Android you can scan a QR code).
3. **Connect.** Optionally choose a server and press the big button. On Android, allow the VPN connection when the system asks.

## Platforms

- **Android** — full VPN mode, split tunneling, QR code scanning.
- **Linux** — TUN and “Proxy” modes. TUN requires root: when connecting, Ghost asks for your sudo password (you can also grant the binary `CAP_NET_ADMIN` once via `setcap`, then no password is needed).
- ~~**Windows** — TUN and “Proxy” modes. For TUN, run Ghost as administrator; “Proxy” works without elevation.~~ (Builds aren't provided yet)

## Privacy

- No accounts, no sign-up, no telemetry. Profiles, settings and the device ID stay on your device.
- Ghost sends the device ID to the subscription server only if the subscription asks for it, and this can be disabled per profile.
- Ghost does not route its own traffic through the tunnel, so subscriptions keep updating while you are connected.

## FAQ

**Does Ghost provide a subscription?**
No. Ghost is a sing-box client. You need to get a subscription or config from a provider.

**Why does Android ask for VPN permission?**
It is the only way an app can route your traffic through a proxy on Android. Nothing is sent anywhere beyond the connection you configured yourself.

**Where are profiles stored?**
Only on this device. A deleted profile cannot be restored remotely.

**Something will not open.**
Open “Logs” and see what the connection reports. Still stuck? Ask in the [Telegram channel](https://t.me/ghostproxyapp) and include the relevant log lines — that usually solves it quickly.

## Supporting the project

Ghost is a free and open-source project. Donations go towards development and paying for the project's servers. The [support page](https://extera.xyz/support/) is shared with our other project, Extera, so the addresses below are the same.

Pick a coin and copy the address. Before sending, make sure your wallet uses the right network and asset.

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

You can support the project with more than money: code, feedback and helping each other also make the project better.

## Links

- Telegram channel — https://t.me/ghostproxyapp
- Under the hood: ghost-box — https://source.extera.xyz/rustyraven/ghost-box
- Source code — https://source.extera.xyz/rustyraven/Ghost
