# K8s Role — Architecture & Decisions

## Overview

autobott-k8s deploys apps to a Kubernetes cluster that already runs on the host; it never installs Kubernetes. All it
takes from the cluster is the admin kubeconfig (and kubectl). The only cluster-wide software it adds is the
CloudNativePG operator, behind the shared PostgreSQL (`roles/db-base/postgres`). How it logs in to deploy is this repo's business: the
`k8s` role sets up the deploy user, the robot account and a copy of the cluster's CA (`tasks/main.yaml`), and, for
every app role, prepares the app's namespace and hands out a short-lived deployer token (`tasks/namespace.yaml`). Its
defaults fit the autobott k3s role (`../autobott/roles/k8s/k3s/About.md`, which installs and maintains the cluster).

## Same inventory as autobott

- The playbook runs with the inventory autobott runs with: same hosts, same connection settings (`ansible_user`,
  `ansible_become_pass` from the sops secrets), same sops key (`<inventory-dir>/sops_key`, `ansible.cfg` enables the
  same `community.sops` vars plugin).
- Ansible connects to the host over SSH, like autobott, and talks to the cluster API from the host itself
  (`https://127.0.0.1:6443`): the API is not reachable from outside (the k3s role firewalls it).
- The play targets `all` without gathering facts (the `k8s` role only reads the Debian release). A host is only
  contacted when a role is enabled on it:
  `run_role_k8s` defaults to autobott's `run_role_k3s`, and every app role defaults to off.
- **Every variable starts with `k8s_`.** autobott's roles read `run_role_<name>` and `<name>` from the same
  `host_vars`: an app role here named `homepage` with `run_role_homepage: true` would also switch on autobott's
  bare-OS homepage on that host. So app roles use `run_role_k8s_<name>`, `k8s_<name>`, `k8s_<name>_defaults`, and
  the tag `role_k8s_<name>` (the index's tag is `k8s_index`).

## What the cluster must provide

| Piece | Default (`k8s.*`) | On autobott's k3s |
|-------|-------------------|-------------------|
| Admin kubeconfig, root-only, with the API server's CA in it | `admin_kubeconfig: /etc/rancher/k3s/k3s.yaml` | yes |
| kubectl on the host | `kubectl: /usr/local/bin/kubectl` | yes (k3s symlink) |
| API server, reached from the host | `api_host: https://127.0.0.1:6443` | yes |
| Ingress controller with its CRDs (Traefik `Middleware`) | `ingress: traefik` (pods `app.kubernetes.io/name: traefik` in `kube-system`) | k3s default |
| NetworkPolicy enforcement (the apps' NetworkPolicies) | | yes (Calico) |
| Pod Security admission (the namespace labels) | | built into Kubernetes |
| An `admin` ClusterRole that reaches nothing running as cluster admin | | yes, `namespace.yaml` checks it |

`tasks/main.yaml` fails early, with a message, when the admin kubeconfig is missing or holds no CA. For a cluster
autobott doesn't install, set `run_role_k8s: true` and point the `k8s` settings at it.

## What this role sets up

`tasks/main.yaml`, as root with the admin kubeconfig, before the app roles run:

- **Packages:** `python3-kubernetes` for the `kubernetes.core` modules (Debian 13 or newer: bookworm's 22.6 is older
  than the required 24.2, so the role fails early there) and `acl`, which Ansible needs to switch from its login user
  to another unprivileged user.
- **Deploy user** (`deploy_user`, default `kubeops`): system user, no password, no SSH keys, no sudo, `nologin`.
- **Copy of the API server's CA** (`ca_cert`, default `/etc/autobott-k8s/server-ca.crt`): the deploy user can't read
  the root-only admin kubeconfig, so it checks the API server with this public copy. It is read from the admin
  kubeconfig on every run, so a new cluster CA reaches it with the next run.
- **Robot account** (`deployer`, default `autobott-system/autobott-deployer`): its namespace enforces Pod Security
  `restricted`, and the ServiceAccount mounts no token of its own. Created synchronously, before any app role mints
  a token for it.
- After a k3s reset (new CA, empty cluster), run the whole playbook, or `-t role_k8s` before an app role alone: an
  app role that runs alone sets none of this up.

## App deployment: the deployer robot account

Ansible never deploys apps with the admin kubeconfig:

- **Root builds the room and hands out a key** (`tasks/namespace.yaml`, admin kubeconfig): creates the app's
  namespace (label `app.kubernetes.io/managed-by: autobott-k8s`, Pod Security level from
  `k8s_namespace_pod_security`), binds the robot to the ClusterRole `admin` in that namespace only, turns off the API
  token of the namespace's `default` ServiceAccount, and mints a 1h token for the robot, kept in memory only.
- **The robot works inside the room:** the app role switches to the deploy user and applies its manifests with the
  token (`module_defaults`, see the usage in the `namespace.yaml` header), checking the API server with the CA copy.
- **Removing an app:** `k8s_namespace_state: absent` makes root delete the namespace with everything in it (the robot
  cannot delete namespaces). App roles expose it as `k8s_<name>.state: absent`. Turning `run_role_k8s_<name>` off
  only stops managing the app, like in autobott.
- **A namespace without the robot:** with `k8s_namespace_robot: false` root binds no robot to the namespace and mints
  no token; the role applies its manifests with the admin kubeconfig itself. Only the shared PostgreSQL uses it (see
  "Shared PostgreSQL").

What keeps the robot from being root on the node (namespace admin alone would be):

1. Only per-namespace RoleBindings, never a cluster-wide one. It cannot create or relabel namespaces, so it cannot
   switch one to `privileged`.
2. Only namespaces of its own: `namespace.yaml` refuses `default`, `kube-*` and the robot's namespace by name, and
   any other existing namespace without its `managed-by` label (the cluster's own namespaces, or another tool's),
   without having to know their names. With `absent`, root only deletes namespaces that autobott-k8s created.
3. App namespaces enforce Pod Security `baseline` (or `restricted`): no privileged pods, `hostPath` volumes, host
   network/PID. `namespace.yaml` refuses `privileged`.
4. Nothing in reach that runs as cluster admin: k3s's helm-controller installs `HelmChart` resources with full admin,
   and the `admin` ClusterRole doesn't include `helm.cattle.io`. `namespace.yaml` checks that (`kubectl auth can-i`)
   before it hands out a token. Charts go through the `kubernetes.core.helm` modules as the deploy user instead.
5. Host data (e.g. media on ZFS) goes through PersistentVolumes created by root; the app only claims them (see "Host
   directories" below).
6. Pods in app namespaces get no API token unless they ask for one: `automountServiceAccountToken: false` on the
   namespace's `default` ServiceAccount.
7. Never in the shared PostgreSQL's namespace: admin there could exec into PostgreSQL and read every app's data.
   `namespace.yaml` refuses to bind the robot to it, whichever role asks. Nor in CloudNativePG's operator namespace
   (`cnpg-system`), refused by name: the operator's ServiceAccount reaches every namespace's Secrets and pods.
   CloudNativePG's resource types aren't in the `admin` ClusterRole either: its manifest adds none of them to it.

Why it is built this way:

- The token goes in `module_defaults`, not `environment:`: Ansible puts environment variables on the `sudo … sh -c`
  command line, readable by any local user with `ps`. `kubernetes.core` marks `api_key` as `no_log`, and the mint
  task is `no_log`.
- No kubeconfig file for the deploy user, so no live token on disk.
- A fresh token per app role, so a long playbook run never hits an expired one.
- Revoke: delete the ServiceAccount (all its tokens stop working); otherwise they expire after 1h.

Checked on the vagrant VM on 2026-10-18, when autobott's k3s role still set the robot up (same model):

- The deployer token lives 1h (`exp - iat = 3600`) and stays out of the Ansible output (below `-vvv`, see Limits).
- `kubectl auth can-i … --as=system:serviceaccount:autobott-system:autobott-deployer`:
  - `--list -n <app>`: the namespace `admin` set, including `serviceaccounts/token` inside the namespace;
  - `no` for `create helmcharts.helm.cattle.io -n <app>`, tokens in `autobott-system`, anything in `kube-system`,
    `patch namespaces` and `create clusterrolebindings`.
- Refused when tried with a real deployer token: creating a namespace, relabelling the app's namespace to
  `privileged`, a `HelmChart`, a pod mounting `hostPath: /`, a privileged `hostPID` pod, a RoleBinding to
  `cluster-admin`, reading `kube-system` Secrets.
- `kubeops` is locked, `nologin`, no sudo.

Checked on the vagrant VM on 2026-10-24, when this role took the robot over from autobott's k3s role:

- The first run only changed the robot namespace's `managed-by` label, `kubeops`'s description and the new CA copy
  (the same certificate as k3s's own copy, which the k3s role then deleted); the following full runs changed nothing.
- The robot's rights are unchanged (`yes` for deployments in an app namespace; `no` for HelmCharts, namespaces,
  `kube-system` Secrets, tokens in `autobott-system`).
- A dry run of an app pointed at an existing namespace without the `managed-by` label fails with the label message.

**Planned (not implemented): people.** autobott's k3s role will let people log in to the API (its About.md,
"Planned (not implemented): API access for people"). Which person may work in which app namespace is this repo's
part: root would bind them to `edit` in those namespaces, given as plain RBAC subjects in the inventory, the way it
binds the robot.

## App manifests

- Kubernetes manifests are Jinja templates in the app role's `templates/`, without `namespace:` (the task sets it).
- They are rendered with the template lookup and applied one resource per loop item, so the output shows which
  resource changed, and `--check --diff` is a dry run that shows the diffs
  (`make vagrant-run EXTRA_ARGS="--check --diff"`). The module's own `template:` option is not used: in
  kubernetes.core 6.5 and 6.6 it triggers an ansible-core 2.23 deprecation warning.
- Server-side apply with the field manager `autobott-k8s` and `force_conflicts`: fields removed from a template are
  removed from the cluster, and changes made by hand are taken back.
- **No pruning:** a resource removed from a template stays in the cluster. Delete it by hand, or remove the app
  (`state: absent`) and deploy it again.

## Domain

`k8s.domain` (default `k3s.localhost`) is the domain the apps answer under: the default Ingress host of every app
role is `<app>.<domain>` (`zitadel`, `sonarr`, `radarr`, `lidarr`, `whisparr`, `prowlarr`, `transmission`, `jellyfin`,
`kavita`, `stash`, `xbvr`, `romm`), and the index's is the domain itself. An app's own host setting (`ingress.host`,
`apps.<app>.host` in the servarr role) still overrides it, and an empty `ingress.host` in the index means "no host":
the catch-all page.

- **One line for a real host:** `k8s: {domain: example.com}` in the host's inventory moves every app to
  `<app>.example.com`. The DNS records (e.g. a wildcard `*.example.com`) are yours: this repo only names the hosts.
- **One domain for all the apps:** a single cookie on the domain can then cover them all, which is what Authelia's
  single sign-on needs. A cookie domain needs a dot (Authelia refuses one without), so the domain needs one too.
- **The default fits the vagrant VM:** browsers and curl resolve every `*.localhost` name to the local machine, so
  `http://<app>.k3s.localhost:8083/` reaches the VM (vagrant forwards 8083 to the same port there, Traefik's HTTP
  port) without DNS. Plain `localhost` would have no dot, hence `k3s.localhost`.
- **`k8s_config` is also a default of this role:** the app roles' defaults read `k8s_config.domain`, and their config
  merge runs before `tasks/namespace.yaml` sets `k8s_config` as a fact. As a role default (the same merge of
  `k8s_defaults` and `k8s`) it resolves in an app role that runs alone (`-t role_k8s_<app>`), when no task of this
  role has run.

## Single sign-on

`k8s.sso` says where the cluster's single sign-on lives: the namespace of its Authelia (`namespace`, default
`authelia`) and the name of the Traefik forwardAuth Middleware in it (`middleware`, default `forwardauth`). The
`web-base/authelia` role deploys both (its About.md covers users, rules and cookies); app roles put their Ingresses
behind the Middleware.

- **Root creates the Middleware:** the deployer robot can't create Traefik Middlewares (Traefik's chart doesn't add
  its resources to the `admin` ClusterRole: `rbac.aggregateTo: []`), so the Authelia role applies it with the admin
  kubeconfig. The robot can create Ingresses, which is all a protected app needs.
- **A protected app's Ingress** carries the annotation
  `traefik.ingress.kubernetes.io/router.middlewares: {{ k8s_sso_middleware_ref }}`. `k8s_sso_middleware_ref` is a
  default of this role, derived from `k8s.sso`: `authelia-forwardauth@kubernetescrd`, the name Traefik gives the
  Middleware. Don't set it: one setting read by the Authelia role and by the app roles keeps them in agreement, also
  when an app role runs alone.
- **Traefik asks Authelia about every request** of such a route and passes it on only when Authelia approves; a
  browser that isn't logged in goes to Authelia's portal. One login covers every app under the cookie's domain, by
  default `k8s.domain`.
- **No protected app without the Middleware:** Traefik doesn't build a route whose Middleware doesn't exist, and its
  requests go to whatever else answers the host (a catch-all such as the index without a host, or Traefik's
  404): the app is unreachable, and nothing says why. So a role whose Ingresses reference the Middleware passes `k8s_namespace_sso: true` to
  `tasks/namespace.yaml` (the servarr role does when an app is present; transmission, xbvr and stash with
  `sso: true`). Before it creates the namespace, root looks the Middleware up (the robot can't read Middlewares) and
  fails the run when it's missing: deploy Authelia first (`run_role_k8s_authelia: true`, tag `role_k8s_authelia`).
- **Isolated before it starts:** an app behind Authelia (its own login off) applies its NetworkPolicy and its
  Ingress before its workload. Otherwise its first pods (a new namespace has no NetworkPolicy) would answer any pod of
  the cluster, and pods rolled out before their Ingress gets the Middleware would answer through Traefik, without
  Authelia. An app with an `sso` switch (transmission, xbvr, stash) applies its NetworkPolicy first either way, and
  orders its Ingress and Deployment by the switch's current value: with `sso: true`, the Ingress first, so turning
  SSO on never runs a login-less pod behind an Ingress without the Middleware; with `sso: false`, the Deployment
  first, so turning SSO off brings the app's own login back, where the role sets one (transmission's RPC login,
  xbvr's `ui`), before the Middleware goes.
- **HTTPS:** Authelia's session cookie only travels over HTTPS, so the protected apps are used at
  `https://<app>.<domain>/`: on the vagrant VM `https://<app>.k3s.localhost:8446/` (vagrant forwards 8446 to the
  same port there, Traefik's HTTPS port), with Traefik's self-signed certificate. Where the cluster redirects HTTP
  to HTTPS (autobott's `k3s.https_redirect`, on for the vagrant VM), plain HTTP gets there too; without the redirect
  Authelia refuses it (`400`).
- The Middleware is a resource of Traefik's CRDs (`middlewares.traefik.io`, `traefik.io/v1alpha1`), which k3s
  installs with Traefik.

## Shared PostgreSQL

`k8s.postgres` says where the cluster's shared PostgreSQL lives: its namespace (`namespace`, default `postgres`) and
the name of its CloudNativePG cluster (`cluster`, default `postgres`). The `db-base/postgres` role deploys both (its
About.md covers the operator, the server and its limits). An app that keeps its data in PostgreSQL gets a login and a
database there, instead of a server of its own.

- **One input:** the app role passes `k8s_namespace_postgres: true` and `k8s_namespace_postgres_password` (from the
  app's inventory secrets) to `tasks/namespace.yaml`. Before it creates the namespace, root looks the shared cluster
  up, and fails the run when it's missing or its namespace isn't one autobott-k8s created (the password never goes
  to another tool's server): deploy it first (`run_role_k8s_postgres: true`, tag `role_k8s_postgres`).
- **Root creates the login and the database,** both named after the app's namespace, the database owned by the login:
  CloudNativePG `DatabaseRole` and `Database` objects next to the cluster, and the password in a Secret
  `login-<namespace>` there, from which CloudNativePG sets it (again whenever it changes). Root waits until both exist
  before the app deploys. `postgres`, `template0`, `template1` and `app` are refused as namespaces of such an app:
  PostgreSQL and CloudNativePG use these names.
- **The app connects** to `k8s_postgres_host` (`<cluster>-rw.<namespace>.svc`, port 5432), with its namespace as the
  database and the user, and TLS required (`sslmode=require`; the server's certificate isn't checked: the traffic
  never leaves the node). Like `k8s_sso_middleware_ref`, `k8s_postgres_host` is a default of this role, derived from
  `k8s.postgres`: don't set it.
- **Each app reaches only its own database:** root labels the app's namespace `autobott-k8s/postgres-client: "true"`
  (the robot can't change namespaces), the shared PostgreSQL's NetworkPolicy only lets in labelled namespaces, and
  its `pg_hba` lets a login into the database with its own name only.
- **Removing the app** (`state: absent`), or dropping `k8s_namespace_postgres`: root deletes the two objects, the
  password's Secret and the label. The login and the database stay in PostgreSQL (`retain`): deploying the app again
  takes them over, and the app finds its data. Root finds the objects by the label or by the login's object, so a
  namespace deleted by hand doesn't leave them behind.
- **The robot never works in the shared PostgreSQL's namespace:** its role passes `k8s_namespace_robot: false`, so
  root binds no robot there and mints no token, and the role applies its manifests as root.

## Host directories: local PersistentVolumes

Apps whose data stays on the host (media libraries, downloads, app state on ZFS) mount it through `local`
PersistentVolumes that root sets up: `tasks/volumes.yaml`, imported by `namespace.yaml` with the input
`k8s_namespace_volumes` (fields in the header of `namespace.yaml`).

- **Root creates them:** the deployer robot cannot create PersistentVolumes (they are cluster-wide), and Pod
  Security (`baseline` and `restricted`) forbids `hostPath` volumes in app pods. A `local` PV lets a pod mount a host
  directory that root chose, and only that one.
- **Pre-bound to one claim:** each volume becomes a PV named `<namespace>-<name>`, whose `claimRef` names the claim
  `<name>` of the app's namespace. The app role creates that claim with `volumeName: <namespace>-<name>` and
  `storageClassName: ""`. A claim with the same name in another namespace doesn't match the `claimRef` and stays
  `Pending`: an app only gets the directories root reserved for its namespace.
- **A shared directory gets one PV per namespace:** a PV binds a single claim, so a directory that several namespaces
  use (downloads: the *arrs and transmission; media: the *arrs, jellyfin, ...) has a PV in each of them, all pointing
  at it.
- **Node:** every PV has a `nodeAffinity` on the node that holds the directories, so the app's pods run there:
  `k8s.storage_node`, or the cluster's only node when it is empty. On a cluster with several nodes it must be set.
- **State directories and shared directories:**
  - a volume with `owner` is a state directory (app config, databases): root creates it and its `subdirs` with that
    owner, group and mode (default `0750`), and keeps them so;
  - a volume without `owner` is shared data: it must already exist, and root never changes it. A missing one fails
    the run, naming the volume and the path, instead of leaving the pod stuck in `ContainerCreating`;
  - a volume with `owner` and `create: true` is shared data that root creates when it is missing (the app roles'
    `create: true`: `uid:gid`, mode `2770`). An existing one is never changed, so two namespaces can declare it
    with different users;
  - a state directory belongs to one volume of one namespace. The run fails if another volume, or a PV of another
    namespace, already uses it (e.g. after renaming a role's namespace): two apps on one SQLite database corrupt it.
- **Lifecycle** (PVs use `Retain`: deleting a PV or a claim never deletes host data):
  - the PVs of the namespace that the role no longer lists are deleted; a bound one goes once the app's claim is
    gone;
  - a `Released` PV (its claim was deleted: app removed, claim deleted by hand) still carries the old claim's uid,
    so no claim can bind it. The role deletes it and creates it again: a new claim binds it and finds the old data;
  - a PV's path can't change (its volume source is immutable): the run fails and says how to recover, by removing
    the app (`state: absent`) and deploying it again, or by deleting its claim and the PV by hand;
  - `k8s_namespace_state: absent` deletes the namespace, then its PVs. Host directories are never touched.
- **No `fsGroup`:** the kubelet would chown every file of the volume to it, whole media libraries included. Pods run
  as the uid/gid that owns the directories instead (`runAsUser`/`runAsGroup`), and apps share files the Unix way:
  a common group, setgid directories, a umask that keeps files group-writable.

## Limits

- **`-vvv` prints the deployer token.** kubernetes.core's action plugin copies the raw task arguments, `api_key`
  included, into the task result, and the default callback shows that from `-vvv` on (`make run-verbose`,
  `make vagrant-run-verbose`). Below `-vvv` it is dropped. The token expires after 1h.
- A deployer token is admin in every namespace bound to the robot, not only in the app it was minted for.
- The Ansible user can still sudo to root: this protects against buggy roles, not against a compromised Ansible
  controller.

## Configuration Reference

| File | Purpose |
|------|---------|
| `defaults/main.yaml` | Cluster settings (`k8s`), `autobott_k8s_version`, inputs of `namespace.yaml` |
| `tasks/main.yaml` | Sets up deploying (packages, deploy user, CA copy, robot account), first role of the play |
| `tasks/namespace.yaml` | Shared by app roles: namespace (only its own), robot access to it, 1h deployer token, the app's login and database on the shared PostgreSQL; or deletes the namespace |
| `tasks/volumes.yaml` | Imported by `namespace.yaml`: the app's host directories as local PVs reserved for its claims |
