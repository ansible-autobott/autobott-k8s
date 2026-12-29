# Shared PostgreSQL Role — Architecture & Decisions

## Overview

Runs one PostgreSQL for every app of the cluster that keeps its data in PostgreSQL, on the CloudNativePG operator (CNPG),
which `core/cnpg` installs before this role (`roles/core/cnpg/About.md`). One server instead of one per app means one memory cache and one
set of background processes for all of them. The server is a CNPG `Cluster` named `k8s_postgres.cluster`, in the
namespace `k8s_postgres.namespace` (both `postgres` by default), settings of this role: the apps never read them. Each
app gets a login and a database of its own from `foundation/provision` (phase prepare, right after this role), for its
service with `database: true` (see "Logins and databases"), and reaches only those. PostgreSQL's data stays in a host
directory, reserved for the server as a local PersistentVolume.

## Decisions

- **CNPG is `core/cnpg`'s:** this role only declares the `Cluster`. It fails before it changes anything when CNPG's
  `Cluster` type isn't there (`core/cnpg` didn't run).
- **One instance, no standby:** on a single node a standby would only cost memory. `enablePDB: false`: with one
  instance a PodDisruptionBudget would only keep the node from being drained.
- **The namespace is the server's alone:**
  - The role makes its namespace itself, with the namespace helper (`roles/core/_helpers/k8s_namespace`), reserves its
    data directory (the `k8s_volumes` helper) and applies its manifests with the admin kubeconfig (`k8s_admin_access`),
    like every role.
  - No app may live in it: an app there would sit next to every app's data, and its service's `state: absent` would
    delete the server. `foundation/provision` refuses a service in `k8s_provision.postgres.namespace`, before it changes
    anything. That name check is the only guard: a service in the PostgreSQL's namespace under another name than
    `k8s_provision.postgres.namespace` (the two settings disagree) passes it.
  - Its namespace is written twice in the inventory: `k8s_postgres.namespace` (this role) and
    `k8s_provision.postgres.namespace` (where the logins and databases go). Nothing checks that they agree, like
    Zitadel's `host` and its service.
  - `foundation/provision` also refuses `cnpg-system` to every app by name (`k8s_cnpg_namespace`): the
    operator's ServiceAccount reaches every namespace's Secrets and pods. It does the same for `cert-manager`.
- **A login and a database per app, declared by `foundation/provision`, not by this role:** see "Logins and databases".
- **Each app reaches only its own database:**
  - A NetworkPolicy lets in the pods that carry the label `autobott-k8s/postgres-client: "true"`, in any namespace, on
    5432, plus the operator (`app.kubernetes.io/name: cloudnative-pg` in `cnpg-system`) on 8000, the instance manager's
    status port.
  - **That label is not a lock:** any app role's pods can set it. So on the network, the isolation of one app from another rests on who may create pods; every pod that
    carries the label reaches the port. What guards the data are the logins and the `pg_hba` rules below: an app has
    the password of its own login only, and that login reaches only its own database.
  - `pg_hba` comes after CNPG's own rules (its local socket and replication logins): `hostssl sameuser all all
    scram-sha-256`, then `host all all all reject`. A login reaches only the database with its own name, and only
    over TLS. CNPG's default rule (`host all all all`) becomes unreachable.
  - Apps ask for TLS with `sslmode=require`, without checking the server's certificate (CNPG's own CA): the traffic
    never leaves the node.
- **No superuser access:** `enableSuperuserAccess: false`, nothing logs in as `postgres`. CNPG manages the logins and
  the databases over the local socket. For a look inside, as root on the host:
  `kubectl exec -n postgres -it postgres-1 -c postgres -- psql`.
- **CNPG's own `app` database:** CNPG's bootstrap creates a database and a login `app` (with the Secret
  `<cluster>-app`). Nothing uses them.
- **Data in a host directory:**
  - `data_dir` (default `/var/lib/autobott-k8s/postgres`) is owned by `uid:gid` (26:26, the `postgres` user of CNPG's
    images), mode `0700`.
  - Root reserves the PV `<namespace>-<cluster>-1` for the claim that CNPG names after the instance (`<cluster>-1`).
    The Cluster's claim template (`storageClassName: ""`, `volumeName`) binds that PV, never k3s's local-path
    provisioner.
  - `resizeInUseVolumes: false`: a local volume can't grow, and doesn't limit the space either. The claim's 1Gi is
    nominal.
- **Pod Security `restricted`** on both namespaces. The PostgreSQL pod mounts an API token, the only pod of this repo
  that does: CNPG's instance manager reads its Cluster and its Secrets from the API, with a Role that reaches only its
  own cluster's objects.
- **The image:** `ghcr.io/cloudnative-pg/postgresql:<version>`, CNPG's standard flavour with the common extensions.
  - Its major version (the number before the dot) is every app's: each app must support it (Zitadel: 14 to 18).
  - A new major version upgrades the data in place (pg_upgrade), for every app at once.
- **Settings:** `parameters` are postgresql.conf settings on top of CNPG's. The role passes them as strings, which is
  how CNPG takes them. Some restart PostgreSQL, and with it every app's connections.
- **Removing it:** `k8s_postgres.state: absent`.
  - Refused, before anything changes, while the cluster still holds a CNPG `Database` object with the label
    `autobott-k8s/vhost` in the namespace (one per service of `foundation/provision` with a database on it); the message
    names them. Take `database: true` off those services first, in an earlier run: `foundation/provision`'s phase
    databases, which deletes those objects, runs after this role, so the change in the same run would come too late.
    Once the PostgreSQL is gone, a service with `database: true` fails that phase: it finds no server to put it on.
  - Otherwise it deletes the namespace, with the Cluster and its Secrets, and the PV. `data_dir` stays, and so does the
    operator (`core/cnpg`, which has no state: see its About.md).
  - Deploying it again is refused while `data_dir` holds the old data (next point).
- **Refused, not handled: a new cluster over existing data.** This happens after a k3s reset, on a reinstalled host, or
  when deploying again after `state: absent`. CNPG has no supported way to adopt a data directory: a new
  Cluster moves `data_dir/pgdata` aside (`pgdata_<time>`) and starts an empty server, so every app would come back to an
  empty database (checked on the VM). So when the Cluster doesn't exist but `data_dir/pgdata` does, the role fails the
  run before it changes anything, and the data stays where it is. The apps on it stay down until someone brings the data
  back by hand. TODO.md, "Shared PostgreSQL", tracks this with the backup and restore strategy. Until then the outline
  is:
  - move `data_dir/pgdata` out of `data_dir`, and deploy the shared PostgreSQL alone: it starts empty;
  - load the old databases into it, with `pg_dumpall` from a temporary PostgreSQL (same major version) started on the
    moved directory;
  - then run `foundation/provision`: it takes the logins and databases over, with new passwords.

  To start empty instead, move `data_dir/pgdata` away.
- **No backups yet.** Copying `data_dir` while PostgreSQL runs may not restore. The options for later are CNPG's
  backups to S3-style storage (its Barman Cloud plugin), or a nightly dump into a host directory that the host
  backups pick up.
- **Dry runs:** on a host where the operator isn't installed yet, `--check` fails: `core/cnpg`'s dry run creates no
  resource types, so this role finds no `Cluster` type. Like the other first dry runs (TODO.md).

## Logins and databases

`foundation/provision` makes them in its phase prepare, after this role and before the apps run, for each of its
present services with `database: true`, as CNPG objects next to the server, applied by root (see
`roles/foundation/provision/tasks/databases.yaml`):

- a `DatabaseRole` `<namespace>-<name>`: a login that can log in and nothing more, with the password of the Secret
  `<namespace>-<name>-login` next to it. `foundation/provision` makes the password once and reads it back on the next runs;
- a `Database` `<namespace>-<name>`, owned by that login, which creates its own schemas and tables in it;
- the Secret `<name>-database` in the app's namespace, with `POSTGRES_HOST` (`<cluster>-rw.<namespace>.svc`),
  `POSTGRES_PORT`, `POSTGRES_DB`, `POSTGRES_USER` and `POSTGRES_PASSWORD`.

Both objects are `retain`: a service that loses its database (or goes, or is `absent`) has them deleted, and the login
and the database stay in PostgreSQL with their data. Turned on again, the service takes them over (with a new password, if its Secret was
deleted too). CNPG makes them over the local socket, as `postgres`, so the server needs no login that can create
logins or databases.

**Not tested yet:** this replaced db-operator (which made the logins and databases from `Database` objects that the
apps declared in their own namespaces) on 2026-11-14 and has not run on a cluster. Check on the VM: the objects report
`applied`, Zitadel starts on its database, `pg_stat_ssl` shows TLS on its connections, a connection without TLS is
refused, and a second run changes nothing.

**Upgrading a cluster that ran db-operator:** the old database of Zitadel is `zitadel-zitadel`, the name
`foundation/provision` gives it too, so `foundation/provision` takes it and its login over (the database's owner becomes the login). Then, by hand:

- delete db-operator's `Database` objects (`kubectl get databases.kinda.rocks -A`; they are deletion protected, so the
  databases stay), with db-operator and its webhook still running, or they keep their namespace in `Terminating`;
- remove db-operator with its role from before the change (`k8s_db_operator.state: absent`, at commit 2a12846), or
  delete its namespace, its resource types (`*.kinda.rocks`), its webhook registrations and its ClusterRoles;
- drop its login on the server, once the databases have their new owners (`\l`): `DROP OWNED BY "db-operator"` in
  each app's database (`psql -d zitadel-zitadel`, through `kubectl exec -n postgres -it postgres-1 -c postgres --`),
  which takes its grants away, then `DROP ROLE "db-operator"`; and delete the Secret `db-operator-login` next to the
  server.

## Configuration Reference

| Setting (`k8s_postgres.*`) | Default | Purpose |
|----------------------------|---------|---------|
| `state` | `present` | `absent` deletes the server's namespace and PV (`data_dir` and the operator stay); refused while apps still have a database on it |
| `namespace`, `cluster` | `postgres`, `postgres` | the server's namespace (made by this role) and name; `foundation/provision` has its own copy (`k8s_provision.postgres`) |
| `version` | `18.6-standard-trixie` | image tag of `ghcr.io/cloudnative-pg/postgresql` |
| `uid`, `gid` | `26`, `26` | user and group of PostgreSQL, owner of `data_dir` |
| `data_dir` | `/var/lib/autobott-k8s/postgres` | PostgreSQL's data (the claim `<cluster>-1`) |
| `parameters` | `{}` | postgresql.conf settings, e.g. `max_connections: 200` |
| `resources` | 50m / 256Mi, 1Gi limit | of the PostgreSQL container |

The apps connect to `<cluster>-rw.<namespace>.svc` (`foundation/provision` puts it in their Secret as `POSTGRES_HOST`).

| File | Purpose |
|------|---------|
| `templates/netpol.yaml.j2` | the apps' and the operator's way in |
| `templates/cluster.yaml.j2` | the shared PostgreSQL, with its `pg_hba` rules |
