# Shared PostgreSQL Role — Architecture & Decisions

## Overview

Installs the CloudNativePG operator (CNPG, `ghcr.io/cloudnative-pg/cloudnative-pg`) and runs one PostgreSQL for every
app of the cluster that keeps its data in PostgreSQL. One server instead of one per app means one memory cache and one
set of background processes for all of them. The server is a CNPG `Cluster` named `k8s.postgres.cluster`, in the
namespace `k8s.postgres.namespace` (both `postgres` by default). These are settings of the `k8s` role, which the app
roles read too. Each app gets a login and a database of its own from the `k8s` role's `tasks/namespace.yaml`
(`k8s_namespace_postgres`, see "Shared PostgreSQL" in `roles/k8s/About.md`), and reaches only those. PostgreSQL's data
stays in a host directory, reserved for the server as a local PersistentVolume.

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
  - An admin of `k8s.postgres.namespace` could exec into PostgreSQL and read every app's data, and a token of the
    autobott account is admin in every namespace the account is bound to.
  - So the role bootstraps the namespace with `k8s_namespace_deployer: false` and applies its manifests with the admin
    kubeconfig (`k8s_admin_access`). `namespace.yaml` refuses to bind the account to that namespace for any role.
  - `namespace.yaml` also refuses `cnpg-system` to every app by name (`k8s_postgres_operator_namespace`): the
    operator's ServiceAccount reaches every namespace's Secrets and pods.
  - CNPG's resource types aren't in the `admin` ClusterRole either: its manifest adds none of them to it.
- **A login and a database per app:**
  - Both are named after the app's namespace, and the database is owned by the login. Root creates them through
    `DatabaseRole` and `Database` objects in this namespace, with the password in the Secret `login-<namespace>`
    (`kubernetes.io/basic-auth`). CNPG sets the login's password from it, and again whenever it changes.
  - Both objects use `retain`: deleting them (the app removed) leaves the login and the database in PostgreSQL.
  - The names `postgres`, `template0`, `template1` and `app` are refused (PostgreSQL's, and CNPG's bootstrap database).
- **Each app reaches only its own database:**
  - NetworkPolicies let in only the namespaces that root labelled `autobott-k8s/postgres-client: "true"`, on 5432,
    plus the operator (`app.kubernetes.io/name: cloudnative-pg` in `cnpg-system`) on 8000, the instance manager's
    status port.
  - `pg_hba` comes after CNPG's own rules (its local socket and replication logins): `hostssl sameuser all all
    scram-sha-256`, then `host all all all reject`. TLS is required, and a login reaches only the database with its
    own name. CNPG's default rule (`host all all all`) becomes unreachable.
  - Clients use `sslmode=require` without checking the server's certificate (CNPG's own CA): the traffic never leaves
    the node.
- **No superuser access:** `enableSuperuserAccess: false`, nothing logs in as `postgres`. CNPG manages the logins and
  the databases over the local socket. For a look inside, as root on the host:
  `kubectl exec -n postgres -it postgres-1 -c postgres -- psql`.
- **CNPG's own `app` database:** CNPG's bootstrap creates a database and a login `app` (with the Secret
  `<cluster>-app`). Nothing uses them, and `app` is refused as an app's namespace.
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
  - `state: absent` is refused while an app is still deployed on the server (its `DatabaseRole`). Remove those apps
    first, in an earlier run: this role runs before the apps, so their removal in the same run would come too late.
  - Otherwise it deletes the namespace, with the Cluster and its Secrets, and the PV. `data_dir` stays, and so does
    the operator: deleting CNPG's resource types would delete every CNPG object of the cluster. To remove the
    operator by hand, once no Cluster is left: `kubectl delete -f files/cnpg-1.30.1.yaml`.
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
  (TODO.md).

## Configuration Reference

| Setting (`k8s_postgres.*`) | Default | Purpose |
|----------------------------|---------|---------|
| `state` | `present` | `absent` deletes the server's namespace and PV (`data_dir` and the operator stay); refused while apps are still deployed on it |
| `version` | `18.6-standard-trixie` | image tag of `ghcr.io/cloudnative-pg/postgresql` |
| `uid`, `gid` | `26`, `26` | user and group of PostgreSQL, owner of `data_dir` |
| `data_dir` | `/var/lib/autobott-k8s/postgres` | PostgreSQL's data (the claim `<cluster>-1`) |
| `parameters` | `{}` | postgresql.conf settings, e.g. `max_connections: 200` |
| `resources` | 50m / 256Mi, 1Gi limit | of the PostgreSQL container |

The namespace and the cluster's name are the `k8s` role's `k8s.postgres.namespace` and `k8s.postgres.cluster` (both
`postgres`); the apps connect to `k8s_postgres_host`, derived from them.

| File | Purpose |
|------|---------|
| `files/cnpg-1.30.1.yaml` | CNPG's release manifest, as published |
| `templates/configmap.yaml.j2` | the operator's configuration (in `cnpg-system`) |
| `templates/netpol.yaml.j2` | the apps' and the operator's way in |
| `templates/cluster.yaml.j2` | the shared PostgreSQL |
