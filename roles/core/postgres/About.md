# Shared PostgreSQL Role — Architecture & Decisions

## Overview

Installs the CloudNativePG operator (CNPG, `ghcr.io/cloudnative-pg/cloudnative-pg`) and runs one PostgreSQL for every
app of the cluster that keeps its data in PostgreSQL. One server instead of one per app means one memory cache and one
set of background processes for all of them. The server is a CNPG `Cluster` named `k8s_postgres.cluster`, in the
namespace `k8s_postgres.namespace` (both `postgres` by default), settings of this role: the apps never read them. Each
app gets a login and a database of its own from db-operator (`roles/core/db_operator`), made from
a `Database` object that the app declares in its own namespace (see "Shared PostgreSQL" in
`roles/base/k8s_access/About.md`), and
reaches only those. This role registers the server with db-operator and gives it a login of its own (see
"db-operator"). PostgreSQL's data stays in a host directory, reserved for the server as a local PersistentVolume.

## Decisions

- **CNPG, installed by this role:**
  - `files/cnpg-1.30.1.yaml` is CNPG's release manifest, kept exactly as published. It holds the resource types (CRDs),
    the operator's RBAC, its webhooks, and its Deployment in `cnpg-system`. Nothing goes on the host. The file is
    excluded from lint (`roles/.ansible-lint`).
  - Root applies the manifest's objects in its order, with server-side apply, plus three additions:
    - Pod Security `restricted` on `cnpg-system` (the operator's pod meets it);
    - the operator's configuration (`templates/configmap.yaml.j2`), applied right after that namespace;
    - a checksum of that configuration on the operator's pod, which restarts the operator when it changes.

    The resource types wait until the API serves them, the operator until it is available.
  - The configuration turns on in-place instance manager updates. An operator upgrade then replaces the instance
    manager inside the running PostgreSQL pod instead of restarting PostgreSQL.
  - **Upgrading the operator:**
    - put the new release's manifest in `files/`;
    - point `k8s_postgres_operator_manifest` in `tasks/main.yaml` at it;
    - read the release notes first: some upgrades have manual steps.
- **One instance, no standby:** on a single node a standby would only cost memory. `enablePDB: false`: with one
  instance a PodDisruptionBudget would only keep the node from being drained.
- **Root deploys all of it; the autobott account never works in the namespace:**
  - An admin of `k8s_postgres.namespace` could exec into PostgreSQL and read every app's data, and a token of the
    autobott account is admin in every namespace the account is bound to.
  - So the role bootstraps the namespace with `k8s_namespaces_deployer: false` and applies its manifests with the admin
    kubeconfig (`k8s_admin_access`). `_helpers/k8s_namespaces` marks the namespace (label
    `autobott-k8s/deployer=refused`) and refuses it to every role that wants the account. The other way round, it
    refuses to set up the PostgreSQL in a namespace the account already works in (an app's), so whichever comes second
    fails. A namespace from before the mark gets it on this role's next run.
  - `_helpers/k8s_namespaces` also refuses `cnpg-system` to every app by name (`k8s_postgres_operator_namespace`): the
    operator's ServiceAccount reaches every namespace's Secrets and pods. It does the same for `cert-manager` and
    `db-operator`.
  - CNPG's resource types aren't in the `admin` ClusterRole either: its manifest adds none of them to it.
- **A login and a database per app, made by db-operator, not by this role:**
  - The app declares a `Database` object in its own namespace that names the server entry (see "db-operator").
    db-operator makes the database and a login for it on the server, both named `<namespace>-<name>`, and writes the
    connection details into a Secret in the app's namespace. The database is owned by db-operator, and the login has
    all rights on it. See `roles/webservices/zitadel` for the pattern.
  - The apps' objects are deletion protected: removing an app deletes its `Database` object but leaves the database
    and the login in PostgreSQL, and deploying the app again takes them over. db-operator has to be running, with the
    server entry in place, while an app is removed: it takes its finalizer off the object, and without it the app's
    namespace stays in `Terminating` (see Zitadel's About.md).
  - This role makes no login or database for an app.
- **Each app reaches only its own database:**
  - A NetworkPolicy lets in the pods that carry the label `autobott-k8s/postgres-client: "true"`, in any namespace, on
    5432, plus the operator (`app.kubernetes.io/name: cloudnative-pg` in `cnpg-system`) on 8000, the instance manager's
    status port.
  - **That label is not a lock:** anyone who can create pods in a namespace can set it, the `autobott` account
    included. So on the network, the isolation of one app from another rests on who may create pods; every pod that
    carries the label reaches the port. What guards the data are the logins and the `pg_hba` rules below: an app has
    the password of its own login only, and that login reaches only its own database.
  - `pg_hba` comes after CNPG's own rules (its local socket and replication logins): `host sameuser all all
    scram-sha-256`, then `host all all all reject`. A login reaches only the database with its own name. CNPG's default
    rule (`host all all all`) becomes unreachable. db-operator's login has a rule of its own in front of these (see
    "db-operator"). **The server does not enforce TLS for now** (`host`, not `hostssl`, on both rules), see "Network
    and TLS".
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
- **Removing it:**
  - `state: absent` is refused while an app is still deployed on the server: while a db-operator `Database` object
    names the server entry (`spec.instance`), and the message lists them as `<namespace>/<name>`. Remove those apps
    first, in an earlier run: this role runs before the apps, so their removal in the same run would come too late.
  - Otherwise it deletes the server entry (`DbInstance`) first, then the namespace, with the Cluster and its Secrets,
    and the PV. `data_dir` stays, and so does the operator: deleting CNPG's resource types would delete every CNPG
    object of the cluster. To remove the operator by hand, once no Cluster is left:
    `kubectl delete -f files/cnpg-1.30.1.yaml`.
  - Deploying it again is refused while `data_dir` holds the old data (next point).
- **Refused, not handled: a new cluster over existing data.** This happens after a k3s reset, on a reinstalled host,
  or when deploying again after `state: absent`. CNPG has no supported way to adopt a data directory: a new Cluster
  moves `data_dir/pgdata` aside (`pgdata_<time>`) and starts an empty server, so every app would come back to an
  empty database (checked on the VM). So when the Cluster doesn't exist but `data_dir/pgdata` does, the role fails
  the run before it changes anything, and the data stays where it is. The apps on it stay down until someone brings
  the data back by hand. TODO.md, "Shared PostgreSQL", tracks this with the backup and restore strategy. Until then
  the outline is:
  - move `data_dir/pgdata` out of `data_dir`, and deploy the shared PostgreSQL alone: it starts empty;
  - load the old databases into it, with `pg_dumpall` from a temporary PostgreSQL (same major version) started on the
    moved directory;
  - then deploy the apps: they take their logins and databases over.

  To start empty instead, move `data_dir/pgdata` away.
- **No backups yet.** Copying `data_dir` while PostgreSQL runs may not restore. The options for later are CNPG's
  backups to S3-style storage (its Barman Cloud plugin), or a nightly dump into a host directory that the host
  backups pick up.
- **Dry runs:** on a host where the operator isn't installed yet, `--check` fails at the operator's install: its
  namespace doesn't exist in a dry run, nor do CNPG's resource types later on. Like the other first dry runs
  (TODO.md). The same goes for db-operator's types (next section).

## db-operator

db-operator (role `core/db_operator`) makes the databases and logins of the apps that declare them, on this server.
This role gives it what it needs: a login of its own on the server, and the server entry (a `DbInstance` object) that
the apps' `Database` objects name. It stops with "deploy core/db_operator first" before anything changes when
db-operator's types don't exist, and waits at the end until db-operator reports the entry ready.

- **Settings:** `instance` (default `postgres`) is the entry's name, the one thing the apps refer to (`spec.instance`
  of their `Database`); `admin_login` (default `db-operator`) is the login; `secrets.admin_password` is its password
  (required, in the inventory secrets, e.g. `openssl rand -hex 24`). The names are lowercase, up to 50 letters, digits
  and `-`.
- **The login and what it may do:**
  - It can log in, create databases (`CREATEDB`) and create logins (`CREATEROLE`), and is no superuser: `\du
    db-operator` shows "Create role, Create DB". Making databases and logins worked with it, so CNPG's superuser access
    stays off.
  - On PostgreSQL 18 such a login can only change the logins it made itself: after `SET ROLE "db-operator"`, `ALTER
    ROLE app PASSWORD 'x'` (and the same for `zitadel`) fails with "permission denied to alter role".
  - db-operator owns the databases it makes (`\l` shows it as their owner); the app's login gets all privileges on its
    database and on the schema `public`, and could create its own schemas and tables.
- **Why the login is a managed role of the Cluster, not a `DatabaseRole`:**
  - The password is in the Secret `<admin_login>-login` next to the server (label `cnpg.io/reload`), and CNPG sets it on
    the login. The login is declared in the Cluster (`spec.managed.roles`, `templates/cluster.yaml.j2`).
  - db-operator grants the login of every database it makes to its own login (`GRANT "<app login>" TO "db-operator"`,
    always), and PostgreSQL itself gives a login that creates a role the admin option on it. So `db-operator` becomes a
    member of every app login, in two grants, the second depending on the first.
  - A `DatabaseRole` object removes the memberships it doesn't list (`REVOKE`) before it sets the password (CNPG
    1.30.1, `internal/management/controller/databaserole_controller.go`, `updateExistingRole`). That `REVOKE` can't
    work here, so once a database exists a `DatabaseRole` never applies a new password. Checked on 2026-11-04 with a
    `DatabaseRole`: the object stayed `applied: false` ("dependent privileges exist"), the `REVOKE` was retried every 30
    seconds in PostgreSQL's log, and db-operator could no longer log in, because the Secret and PostgreSQL disagreed.
  - A managed role sets the password first. Its membership step fails in the same way, but afterwards. Checked: a
    changed `admin_password` with databases present is applied within seconds (the Cluster's
    `status.managedRolesStatus.passwordStatus.<admin_login>.resourceVersion` follows the Secret's, which is what this
    role waits for), and db-operator logs in with it again.
  - The price is a note that doesn't go away. Once a database exists, the next time CNPG reconciles the roles (a new
    password, a change of the Cluster) the Cluster lists the login under `status.managedRolesStatus.cannotReconcile`
    ("could not perform UPDATE_MEMBERSHIPS on role db-operator", status `pending-reconciliation`), and PostgreSQL's log
    gets three `roles_reconciler` error lines (`REVOKE "<app login>" FROM "db-operator"`, "dependent privileges
    exist") at that moment and none in between (checked for 3 minutes). The Cluster stays `Ready` ("Cluster in healthy
    state") and nothing else is affected. Without a database (no membership) the login shows as `reconciled`. The old
    `cannotReconcile` line stays after the databases are gone, until the managed role is taken out of the Cluster and
    put back; by then it only reads as a leftover.
- **Network and TLS:**
  - Pods that carry the label `autobott-k8s/postgres-client: "true"` reach port 5432 from any namespace (the
    NetworkPolicy `allow-postgres-clients`). db-operator's operator pod carries it, and so do the apps' pods (see
    "Each app reaches only its own database" for what that label does and doesn't guard).
  - `pg_hba`: db-operator's login has a rule of its own, first: `host all <admin_login> all scram-sha-256`. It has to
    reach every database (the app rule after it lets a login reach only the database with its own name).
  - **The server does not enforce TLS for now:** both rules are `host`, not `hostssl`. db-operator 2.45.1 never copies
    the DbInstance's `endpoint.sslConnection` into its `status.mainEndpoint`, and its Database controller reads the SSL
    mode from there, so it always connects with `sslmode=disable`, as its own login and, for the health check of each
    database, as the app's login. Upstream `main` has the same code (checked on 2026-11-05; 2.45.1 is the latest
    release).
  - Why not `hostssl` on the app rule: the health check as the app login is refused ("no encryption"), the `Database`'s
    status turns false, db-operator's next reconcile sets it true and writes it, and that write starts the next
    reconcile. Measured on the VM with `hostssl` there: 280 to 430 reconciles and as many rejections a minute, about 1.1
    cores. With `host` and `DBO_CHECK_FOR_CHANGES` on (see `roles/core/db_operator/About.md`) there are no rejections
    and no reconcile loop.
  - What it costs: the server no longer refuses a connection without TLS. The apps still ask for it (`sslmode=require`;
    Zitadel's connections show `ssl = t` in `pg_stat_ssl`), but db-operator's SQL, including the passwords it sets for
    the app logins, crosses the node's pod network in clear. The passwords of the logins stay safe on the wire only as
    far as SCRAM goes (the password is not sent), and only labelled pods reach the port.
  - `sslConnection` stays on in the DbInstance, without a check of the server's certificate: db-operator's own checks
    of the server use it, and its Database controller will once upstream fixes the bug. Then change both rules back to
    `hostssl`, and check that the rejections are 0 and the loop stays gone (TODO.md, "Report db-operator's SSL bug
    upstream").
- **The server entry:** `DbInstance/<instance>` (cluster-wide), in the version `kinda.rocks/v1`: the password comes
  from the Secret (`valueFrom.secret`; the v1 webhook refuses a plain value) and `v1beta1` doesn't work (see
  `roles/core/db_operator/About.md`). Host `<cluster>-rw.<namespace>.svc`, port 5432, engine postgres. No namespace
  filter (any namespace may ask for a database), no grant rules.
- **A new password** reaches db-operator through the Secret, which it watches: it logs in with the new one at its next
  reconcile (within its reconcile interval, 60 s by default). Until then its logins fail (a few lines in PostgreSQL's
  log), and the entry and the `Database` objects report not ready for a moment; they recover by themselves. The role's
  wait for the entry allows 150 s for that. The wait for CloudNativePG to apply the password reads
  `status.managedRolesStatus.passwordStatus`: re-check this wait when bumping CloudNativePG.
- **Removal:** refused while a `Database` names the entry (see "Removing it" above); `state: absent` deletes the entry
  before the namespace. db-operator's own removal is refused while the entry exists, so remove this server first.
  Deleting the Cluster's namespace doesn't touch the login in PostgreSQL's data (`data_dir` stays).

Checked on the vagrant VM on 2026-11-05 (the failure of the `DatabaseRole` on 2026-11-04):

- **Deploy over the login of an earlier `DatabaseRole`** (deleted by hand, `retain` keeps the login): `make
  vagrant-run TAG=role_k8s_postgres` `failed=0`; the entry is ready; `\du db-operator` "Create role, Create DB"; the
  Cluster shows the login as `reconciled`, with the Secret's `resourceVersion` as its password version.
- **A test database** (`Database/test` in a scratch namespace, `deletionProtected: false`): ready at once; database
  and login `dbo-test-test`; the Secret `test-db` has `POSTGRES_DB`, `POSTGRES_USER`, `POSTGRES_PASSWORD` and
  `CONNECTION_STRING`; no "forbidden" or permission error in db-operator's log (its first reconcile logs `Secret
  "test-db" not found` and goes on, as it makes the Secret). From a labelled pod the app login created a schema and a
  table; the same pod without the label gets "timeout expired".
- **TLS (with `hostssl` on the app rule, before 2026-11-11):** `zitadel` without TLS was refused; that is the rule
  that made the reconcile loop. With `host`, Zitadel's connections all use TLS (`pg_stat_ssl`), because it asks for it.
- **Removal refused:** with the database present, `state: absent` of this role fails and names `dbo-test/test`; the
  same for db-operator's role, which names `Database dbo-test/test, DbInstance postgres`. With no database, a dry run
  of `state: absent` asks for no password, passes the check and plans to delete the entry before the namespace.
- **Password change with a database present** (`vagrantonly-dbo` to `vagrantonly-dbo2`): `failed=0`; the Cluster's
  password version followed the Secret's; the entry was ready again after 9 tries of 5 s (db-operator's next
  reconcile), `Database/test` stayed `true`, a second `Database` created afterwards was ready at once. PostgreSQL
  logged a few failed logins of `db-operator` around the change and, at it, three `REVOKE` errors; the
  `cannotReconcile` note appeared.
- **Clean up:** deleting the `Database` objects dropped their databases and logins (`\l` lists `app postgres template0
  template1 zitadel`), no membership left; Zitadel answered 200 before and after all of this.
- **The login made from nothing:** with `managed` taken out of the Cluster and the login dropped (`DROP ROLE`), one run
  of this role re-applied the Cluster, CNPG made the login with the Secret's password at once (the password wait needed
  no retry), the entry was ready after one retry.
- **Nothing left to change:** `--check --diff` `changed=0`, with databases present and after the clean up; a real run on
  the settled VM changed nothing either (`ok=41 changed=0`).

## Configuration Reference

| Setting (`k8s_postgres.*`) | Default | Purpose |
|----------------------------|---------|---------|
| `state` | `present` | `absent` deletes the server's namespace and PV (`data_dir` and the operator stay); refused while apps are still deployed on it |
| `version` | `18.6-standard-trixie` | image tag of `ghcr.io/cloudnative-pg/postgresql` |
| `uid`, `gid` | `26`, `26` | user and group of PostgreSQL, owner of `data_dir` |
| `data_dir` | `/var/lib/autobott-k8s/postgres` | PostgreSQL's data (the claim `<cluster>-1`) |
| `parameters` | `{}` | postgresql.conf settings, e.g. `max_connections: 200` |
| `resources` | 50m / 256Mi, 1Gi limit | of the PostgreSQL container |
| `instance` | `postgres` | name of the server's entry in db-operator, which the apps' `Database` objects name |
| `admin_login` | `db-operator` | db-operator's login on the server (its password is in the Secret `<admin_login>-login`) |
| `secrets.admin_password` | none, required | password of that login (inventory secrets, `openssl rand -hex 24`) |

The namespace and the cluster's name are `namespace` and `cluster` (both `postgres`); the apps connect to `<cluster>-rw.<namespace>.svc` (db-operator puts it in their Secret as `POSTGRES_HOST`).

| File | Purpose |
|------|---------|
| `files/cnpg-1.30.1.yaml` | CNPG's release manifest, as published |
| `templates/configmap.yaml.j2` | the operator's configuration (in `cnpg-system`) |
| `templates/netpol.yaml.j2` | the apps' and the operator's way in |
| `templates/secret.yaml.j2` | the password of db-operator's login |
| `templates/cluster.yaml.j2` | the shared PostgreSQL, with db-operator's login as a managed role and its `pg_hba` rule |
| `templates/dbinstance.yaml.j2` | the server entry for db-operator |
