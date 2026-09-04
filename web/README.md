# Yonder Online website

Public site at [yonder.tonyo.tech](https://yonder.tonyo.tech). Rails 8, Puma on **127.0.0.1:3001** (Teacher Planner already uses 3000), nginx on 80/443.

Client downloads link to GitHub Releases on [anthonyc-r/yonder-download](https://github.com/anthonyc-r/yonder-download/releases). Bump `ClientRelease::TAG` when you cut a new release.

## Local

```bash
cd web
bin/setup
```

## Production

```bash
./web/scripts/deploy.sh
```

`deploy.sh` rsyncs this app, installs gems, precompiles assets, and (on first run) writes `/home/debian/yonder-web.env`, enables `yonder-web.service`, and requests a Let's Encrypt cert. It does not overwrite the nginx site after certbot has added TLS paths.
