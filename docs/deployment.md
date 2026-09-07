# Server deployment: current behaviour and prerequisites

PostgreSQL is the sole game storage backend. The existing
[`server/scripts/deploy.sh`](../server/scripts/deploy.sh) syncs source to its
configured VPS, builds a Linux release there, stops the old daemon, extracts the
release and starts it. It then checks the Erlang node and listening port.
It has not yet been hardened to the deployment requirements in the
[implementation programme](implementation-programme.md).

Before deploying a release:

- Provision and start PostgreSQL and create the intended database/role.
- Configure the daemon's `PGHOST`, `PGPORT`, `PGUSER`, `PGDATABASE` and `PGPASSWORD`,
  or explicit application connection settings. Environment variables set only in
  your local shell are not automatically forwarded by this deployment script.
- Back up an existing database, then apply the release's schema migrations using
  the explicit administrative commands. Current code requires migrations 1–8.
- For a new world, explicitly prepare a `.ymap` and publish the returned UUID.
  Set `world_name` to that world's name; both supplied configs default to
  `development`. For an existing published world, do not re-import on deployment.
- Check database readiness with `world_admin.py ready` and inspect published
  worlds with `world_admin.py list`. These commands must use the same database
  as the game daemon.

Exact setup, backup, restore and archived-reset commands are documented in
[PostgreSQL operations](postgresql-foundation.md#administrative-commands) and
[the server quick start](../README.md#run). Startup checks schema readiness and
loads the published world before opening the game listener. It never migrates,
imports, resets or deletes data. Old Mnesia data is untouched and has no migration
path in this programme.

Admission shutdown, bounded draining, pre-stop schema compatibility checks,
application-level readiness, and tested release/schema rollback instructions
remain outstanding. A successful `ping` or port check is not gameplay or capacity
qualification. Do not treat the current deployment script as the completed
milestone-7 deployment flow.
