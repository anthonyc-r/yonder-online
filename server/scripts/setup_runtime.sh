#!/usr/bin/env bash
# Run as root before starting a production release. Preserve an existing cookie.
set -euo pipefail
if ! id yonder >/dev/null 2>&1; then
  useradd --system --user-group --home-dir /var/lib/yonder --shell /usr/sbin/nologin yonder
fi
install -d -m 700 -o yonder -g yonder /var/lib/yonder /var/log/yonder
if [ ! -s /var/lib/yonder/.erlang.cookie ]; then
  umask 077
  python3 - <<'PY'
import secrets
from pathlib import Path
Path('/var/lib/yonder/.erlang.cookie').write_text(secrets.token_hex(32) + '\n')
PY
fi
chown yonder:yonder /var/lib/yonder/.erlang.cookie
chmod 400 /var/lib/yonder/.erlang.cookie
