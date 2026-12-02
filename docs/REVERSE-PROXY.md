# Reaching the console from outside the Pi

> The installer can set up HTTPS for you (Tailscale, Let's Encrypt or self-signed): see [HTTPS.md](HTTPS.md). This page is for people who prefer their own reverse proxy.

The console (`127.0.0.1:8822`) and pi-api (`127.0.0.1:8791`) are deliberately not exposed. Pick **one** way to reach the console; do not publish pi-api itself unless you really need remote API access.

## Option 1: Tailscale (simplest and safest)
Install [Tailscale](https://tailscale.com/download/linux) on the Pi and your phone/laptop, then `sudo tailscale serve --bg 8822` (HTTPS on your tailnet name). Nothing is open on the internet.

## Option 2: Caddy (automatic HTTPS, needs a domain pointing at your router and ports 80/443 forwarded)
```
# /etc/caddy/Caddyfile
pi.example.com {
    basicauth {                     # optional second password, generate with: caddy hash-password
        you $2a$14$...
    }
    reverse_proxy 127.0.0.1:8822
}
```
Add `header_up X-Forwarded-Proto https` is automatic with Caddy; the console then marks its cookie `Secure`.

## Option 3: nginx
```
server {
    listen 443 ssl;  server_name pi.example.com;
    # ssl_certificate ... (certbot --nginx)
    location / {
        proxy_pass http://127.0.0.1:8822;
        proxy_set_header X-Forwarded-Proto https;
        proxy_read_timeout 3600;
        proxy_buffering off;
    }
}
```

## Option 4: Apache
```
a2enmod proxy proxy_http headers
<Location /agents/>
    ProxyPass http://127.0.0.1:8822/
    RequestHeader set X-Forwarded-Proto "https"
</Location>
```
(then `apache2ctl configtest && systemctl reload apache2`). The console is a single page that uses relative URLs, so it works under a sub-path only if the proxy rewrites the paths as above.

## Option 5: Cloudflare Tunnel / any VPN
Point the tunnel at `http://127.0.0.1:8822` and protect it with Cloudflare Access or similar.

Whatever you choose: HTTPS only, a long console password, and ideally a second layer in front. If pi-api itself must be reachable remotely, proxy `/v1/` to `127.0.0.1:8791`, set `allow_ips` in `/etc/pi-api/config.json`, and give each client its own token.
