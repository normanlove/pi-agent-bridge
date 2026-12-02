# HTTPS for the web console

**Strongly recommended - please do not skip it.** Without HTTPS your console password and everything you tell the agent cross the network in clear text. Anyone who can see that traffic (anyone on your Wi-Fi, or between you and the Pi) could log in and, with Pi access on, control the machine.

`get.sh` asks about this during the install. You can also add it later:

```bash
sudo pi-agent-https tailscale                              # recommended
sudo pi-agent-https domain --domain pi.example.com --email you@example.com
sudo pi-agent-https selfsigned
```
(`pi-agent-https` is installed by the installer; from a clone of this repository it is `./https/setup-https.sh`. The one-line installer also takes `--https MODE`.) Each mode prints `HTTPS_URL=...` when it succeeds. If a mode fails it stops and leaves the console exactly as it was (plain HTTP on `127.0.0.1`).

| Mode | What you get | You need | Reachable from |
|---|---|---|---|
| **tailscale** (recommended) | A real, trusted certificate on `https://<pi>.<tailnet>.ts.net`; Tailscale renews it | A free [Tailscale](https://tailscale.com) account; Tailscale on the phone/laptop you use; once, **Enable HTTPS** on the [DNS page](https://login.tailscale.com/admin/dns) of the admin console | your own devices, from anywhere. Not on the public internet |
| **domain** | A real Let's Encrypt certificate on `https://your.domain`; renewed automatically (certbot timer + a hook that restarts the console) | A domain whose DNS points at your home's public IP; router forwarding of ports **80 and 443** to the Pi; nothing else using port 80 | the whole internet. Use a long password and read [SECURITY.md](../SECURITY.md) |
| **selfsigned** | Encrypted traffic with a certificate the Pi made itself (valid about 2 years, then run the command again) | nothing | your home network, on `https://<pi-ip>:8443`. The browser shows a one-time warning: compare the fingerprint it shows with the one the script printed, then accept |

How it works: for *tailscale* the console stays on `127.0.0.1` and Tailscale's `serve` terminates TLS in front of it. For *domain* and *selfsigned* the console itself serves TLS from `/etc/pi-agent-console/tls/` (the key is readable only by root and the `piagent` user) and listens on all interfaces; if the certificate is missing or unreadable it refuses to start instead of falling back to plain HTTP.

**Undo:** set `tlsCert` and `tlsKey` to `""` and `host` to `"127.0.0.1"` in `/etc/pi-agent-console/config.json` and `sudo systemctl restart pi-agent-console` (for tailscale also `sudo tailscale serve --https=443 off`).

**Not tested by the authors:** the *tailscale* and *domain* modes (they need a Tailscale account / a real domain); *selfsigned* is covered by `tests/selftest.sh`.

Other options (Caddy, nginx, Apache, Cloudflare Tunnel) are in [REVERSE-PROXY.md](REVERSE-PROXY.md).
