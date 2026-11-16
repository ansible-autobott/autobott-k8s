# Shared PostgreSQL Role — Architecture & Decisions

## Overview

Installs the CloudNativePG operator (CNPG, `ghcr.io/cloudnative-pg/cloudnative-pg`) and runs one PostgreSQL for every
app of the cluster that keeps its data in PostgreSQL. One server instead of one per app means one memory cache and one
set of background processes for all of them. The server is a CNPG `Cluster` named `k8s_postgres.cluster`, in the
namespace `k8s_postgres.namespace` (both `postgres` by default), settings of this role: the apps never read them. Each
app gets a login and a database of its own from `base/k8s_provision` (phase databases, right after this role), for its
service with `database: true` (see "Logins and databases"), and reaches only those. PostgreSQL's data stays in a host
directory, reserved for the server as a local PersistentVolume.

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
  - So the namespace is a root namespace: `base/k8s_provision` makes it in its phase namespaces, before this role,
    from an entry of `k8s_provision.root_namespaces` (not the services list). It marks the namespace (label
    `autobott-k8s/deployer=refused`), doesn't bind the account to it, and refuses it to every role that wants the
    account. The other way round, it refuses to make a root namespace of one the account already works in (an app's),
    so whichever comes second fails. A namespace from before the mark gets it on the phase's next run.
  - This role only checks the namespace before it changes anything (the `k8s_deploy_ready` helper, with
    `k8s_deploy_ready_refused: true`): it must exist, carry `app.kubernetes.io/managed-by=autobott-k8s` and the mark.
    A namespace made by hand works the same way, with those two labels (and `pod-security.kubernetes.io/enforce:
    restricted`). Then it reserves its data directory (the `k8s_volumes` helper) and applies its manifests with the
    admin kubeconfig (`k8s_admin_access`).
  - Its namespace is written three times in the inventory: `k8s_postgres.namespace` (this role),
    `k8s_provision.root_namespaces` (which makes it) and `k8s_provision.postgres.namespace` (where the logins and
    databases go). Nothing checks that they agree, like Zitadel's `host` and its service.
  - `base/k8s_provision` also refuses `cnpg-system` to every app by name (`k8s_postgres_operator_namespace`): the
    operator's ServiceAccount reaches every namespace's Secrets and pods. It does the same for `cert-manager`.
  - CNPG's resource types aren't in the `admin` ClusterRole either: its manifest adds none of them to it.
- **A login and a database per app, declared by `base/k8s_provision`, not by this role:** see "Logins and databases".
- **Each app reaches only its own database:**
  - A NetworkPolicy lets in the pods that carry the label `autobott-k8s/postgres-client: "true"`, in any namespace, on
    5432, plus the operator (`app.kubernetes.io/name: cloudnative-pg` in `cnpg-system`) on 8000, the instance manager's
    status port.
  - **That label is not a lock:** anyone who can create pods in a namespace can set it, the `autobott` account
    included. So on the network, the isolation of one app from another rests on who may create pods; every pod that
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
- **Removing it:** set `state: absent` on its entry of `k8s_provision.root_namespaces`, and
  `run_role_k8s_postgres: false`. This role has no `state` setting any more, and fails while the inventory still sets
  `k8s_postgres.state`: ignoring `absent` there would leave the PostgreSQL running.
  - `base/k8s_provision` refuses it, in its phase namespaces and before it deletes anything, while a present service
    still has `database: true`, or while the cluster still holds a CNPG `Database` object with the label
    `autobott-k8s/vhost` in the namespace (left by a service that lost its database or left the list); the message
    names them. Take `database: true` off those services first, in an earlier run: phase databases, which deletes those
    objects, runs after the namespaces phase, so the change in the same run would come too late.
  - Otherwise it deletes the namespace, with the Cluster and its Secrets, and the PV. `data_dir` stays, and so does the
    operator: deleting CNPG's resource types would delete every CNPG object of the cluster. To remove the operator by
    hand, once no Cluster is left: `kubectl delete -f files/cnpg-1.30.1.yaml`.
  - Deploying it again is refused while `data_dir` holds the old data (next point).
- **Upgrading from `k8s_postgres.state`:** before this change the role made its own namespace and had a `state`
  setting. Remove `k8s_postgres.state` from the inventory and add the namespace to `k8s_provision.root_namespaces`
  (`- name: postgres`). The namespace this role made before already carries both labels, so the role keeps working on
  it even before the entry is added; the entry is what makes it on a new host.
- **Refused, not handled: a new cluster over existing data.** This happens after a k3s reset, on a reinstalled host, or
  when deploying again after its namespace was deleted. CNPG has no supported way to adopt a data directory: a new
  Cluster moves `data_dir/pgdata` aside (`pgdata_<time>`) and starts an empty server, so every app would come back to an
  empty database (checked on the VM). So when the Cluster doesn't exist but `data_dir/pgdata` does, the role fails the
  run before it changes anything, and the data stays where it is. The apps on it stay down until someone brings the data
  back by hand. TODO.md, "Shared PostgreSQL", tracks this with the backup and restore strategy. Until then the outline
  is:
  - move `data_dir/pgdata` out of `data_dir`, and deploy the shared PostgreSQL alone: it starts empty;
  - load the old databases into it, with `pg_dumpall` from a temporary PostgreSQL (same major version) started on the
    moved directory;
  - then run `base/k8s_provision`: it takes the logins and databases over, with new passwords.

  To start empty instead, move `data_dir/pgdata` away.
- **No backups yet.** Copying `data_dir` while PostgreSQL runs may not restore. The options for later are CNPG's
  backups to S3-style storage (its Barman Cloud plugin), or a nightly dump into a host directory that the host
  backups pick up.
- **Dry runs:** on a host where the operator isn't installed yet, `--check` fails at the operator's install: its
  namespace doesn't exist in a dry run, nor do CNPG's resource types later on. Like the other first dry runs
  (TODO.md).

## Logins and databases

`base/k8s_provision` makes them in its phase databases, after this role and before the apps run, for each of its
present services with `database: true`, as CNPG objects next to the server, applied by root (see
`roles/base/k8s_provision/tasks/databases.yaml`):

- a `DatabaseRole` `<namespace>-<name>`: a login that can log in and nothing more, with the password of the Secret
  `<namespace>-<name>-login` next to it. `base/k8s_provision` makes the password once and reads it back on the next runs;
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
`base/k8s_provision` gives it too, so `base/k8s_provision` takes it and its login over (the database's owner becomes the login). Then, by hand:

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
| `namespace`, `cluster` | `postgres`, `postgres` | the server's namespace (made before this role: `k8s_provision.root_namespaces`, or by hand) and name; `base/k8s_provision` has its own copy (`k8s_provision.postgres`) |
| `version` | `18.6-standard-trixie` | image tag of `ghcr.io/cloudnative-pg/postgresql` |
| `uid`, `gid` | `26`, `26` | user and group of PostgreSQL, owner of `data_dir` |
| `data_dir` | `/var/lib/autobott-k8s/postgres` | PostgreSQL's data (the claim `<cluster>-1`) |
| `parameters` | `{}` | postgresql.conf settings, e.g. `max_connections: 200` |
| `resources` | 50m / 256Mi, 1Gi limit | of the PostgreSQL container |

The apps connect to `<cluster>-rw.<namespace>.svc` (`base/k8s_provision` puts it in their Secret as `POSTGRES_HOST`).

| File | Purpose |
|------|---------|
| `files/cnpg-1.30.1.yaml` | CNPG's release manifest, as published |
| `templates/configmap.yaml.j2` | the operator's configuration (in `cnpg-system`) |
| `templates/netpol.yaml.j2` | the apps' and the operator's way in |
| `templates/cluster.yaml.j2` | the shared PostgreSQL, with its `pg_hba` rules |
