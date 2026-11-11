# K8s Role — Architecture & Decisions

## Overview

autobott-k8s deploys apps to a Kubernetes cluster that already runs on the host; it never installs Kubernetes, and it
only talks to the cluster's API (see "Only the API"). The cluster-wide software it adds is cert-manager and
db-operator (`roles/core/`), and the CloudNativePG operator behind the shared PostgreSQL (`roles/db-base/postgres`).
The `k8s` role is about reaching the API:
- the settings;
- a check that the host provides the access autobott-k8s deploys with;
- the `autobott` account that the apps are deployed with (`tasks/main.yaml`);
- for every app role, the app's namespace and a short-lived token of that account (`tasks/namespace.yaml`).

Its defaults fit the autobott k3s role (`../autobott/roles/k8s/k3s/About.md`), which installs and maintains the
cluster and provides the host side of that access.

## Same inventory as autobott

- The playbook runs with the inventory autobott runs with: same hosts, same connection settings (`ansible_user`,
  `ansible_become_pass` from the sops secrets), same sops key (`<inventory-dir>/sops_key`, `ansible.cfg` enables the
  same `community.sops` vars plugin).
- Ansible connects to the host over SSH, like autobott, and talks to the cluster API from the host itself
  (`https://127.0.0.1:6443`): the API is not reachable from outside (the k3s role firewalls it).
- The play targets `all` without gathering facts. A host is only contacted when a role is enabled on it:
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
| Deploy user: no password, no SSH keys, no sudo, `nologin` | `deploy_user: kubeans` | yes (k3s role) |
| Public copy of the API server's CA, readable by the deploy user | `ca_cert: /etc/rancher/k3s/server-ca.crt` | yes (k3s role) |
| `python3-kubernetes` 24.2 or newer (Debian 13) and `acl` on the host | | yes (k3s role) |
| API server, reached from the host | `api_host: https://127.0.0.1:6443` | yes |
| Ingress controller with its CRDs (Traefik `Middleware`) | `ingress: traefik` (pods `app.kubernetes.io/name: traefik` in `kube-system`) | k3s default |
| NetworkPolicy enforcement (the apps' NetworkPolicies) | | yes (Calico) |
| Pod Security admission (the namespace labels) | | built into Kubernetes |
| An `admin` ClusterRole that reaches nothing running as cluster admin | | yes, `namespace.yaml` checks it |

`tasks/main.yaml` fails early, with a message and before anything changes, when the admin kubeconfig, the deploy user
or the CA copy is missing. For a cluster autobott doesn't install, set `run_role_k8s: true`, provide the deploy user,
the CA copy and the packages yourself, and point the `k8s` settings at them.

## Only the API

autobott-k8s talks to the cluster's API and leaves the host to autobott: the deploy user, the CA copy and the packages
come from autobott's k3s role, the one place that manages the host (its About.md, "Handoff to deploy tools"). The
`k8s` role hands every role its two logins. Both are defaults derived from the settings (don't set them), used as
`module_defaults` (`group/kubernetes.core.k8s: "{{ k8s_deploy_access }}"`):

- **`k8s_admin_access`**: the admin kubeconfig, as root, for the setup work. That covers the app namespaces, the
  `autobott` account and its rights, the volumes, and the operators.
- **`k8s_deploy_access`**: the API address, the CA copy and a 1h token of the `autobott` account, as the deploy user,
  for the apps' manifests.

`tasks/main.yaml`, before the app roles run:

- **Checks the host's side,** read only: the admin kubeconfig, the deploy user and the CA copy exist. When one is
  missing, the run stops before anything changes and says to run autobott's k3s role first.
- **Creates the `autobott` account** (`deployer`, default `autobott-system/autobott`). Its namespace enforces Pod
  Security `restricted`, and the ServiceAccount mounts no token of its own. It is created synchronously, before any
  app role mints a token for it.
- **Removes the account's former name once.** Until November 2026 it was `autobott-deployer`. The role deletes it,
  with its bindings in the app namespaces, so the old name keeps no rights. Drop that block with the release after
  next.
- **After a k3s reset** (new CA, empty cluster): run autobott's k3s role first, which copies the new CA. Then run the
  whole playbook, or `-t role_k8s` before an app role alone: an app role that runs alone doesn't create the account.

What autobott-k8s still does on the host itself:
- **One change:** root creates the app data folders behind the apps' local volumes ("Host directories" below).
- **A few reads:**
  - the check above;
  - the shared PostgreSQL's check for old data in its folder;
  - the `kubectl` commands that mint the account's tokens and check its rights.

Zitadel's login key is generated on the machine that runs Ansible.

**Planned: a managed cluster** (TODO.md). Ansible would run on the controller: the cluster's inventory entry gets
`ansible_connection: local` and `ansible_become: false`, and these variables override the roles' `become`. The logins
change with the settings: `k8s_admin_access` takes your kubeconfig and context, and `k8s_deploy_access` takes the
cluster's endpoint and CA with the same token. Still open for that:
- storage through the provider's storage classes instead of host folders;
- the `kubectl` commands;
- the checks above.

## App deployment: the `autobott` account

Ansible never deploys apps with the admin kubeconfig:

- **Root builds the room and hands out a key** (`tasks/namespace.yaml`, `k8s_admin_access`):
  - creates the app's namespace, with the label `app.kubernetes.io/managed-by: autobott-k8s` and the Pod Security
    level from `k8s_namespace_pod_security`;
  - binds the `autobott` account to the ClusterRole `admin` in that namespace only;
  - turns off the API token of the namespace's `default` ServiceAccount;
  - mints a 1h token of the account, kept in memory only.
- **The account works inside the room:** the app role switches to the deploy user and applies its manifests with the
  token (`k8s_deploy_access`, see the usage in the `namespace.yaml` header), checking the API server with the CA copy.
- **Removing an app:** `k8s_namespace_state: absent` makes root delete the namespace with everything in it (the
  account cannot delete namespaces). App roles expose it as `k8s_<name>.state: absent`. Turning `run_role_k8s_<name>`
  off only stops managing the app, like in autobott.
- **A namespace without the account:** with `k8s_namespace_deployer: false` root doesn't bind the account to the
  namespace and mints no token; the role applies its manifests with `k8s_admin_access` itself. Only the shared
  PostgreSQL uses it (see "Shared PostgreSQL").

What keeps the account from being root on the node (namespace admin alone would be):

1. Only per-namespace RoleBindings, never a cluster-wide one. It cannot create or relabel namespaces, so it cannot
   switch one to `privileged`.
2. Only namespaces of its own: `namespace.yaml` refuses `default`, `kube-*` and the account's namespace by name, and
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
   `namespace.yaml` refuses to bind the account to it, whichever role asks. Nor in CloudNativePG's operator namespace
   (`cnpg-system`), refused by name: the operator's ServiceAccount reaches every namespace's Secrets and pods. The same
   goes for `cert-manager` and `db-operator`, also refused by name: the ServiceAccounts of both read and write the
   Secrets of every namespace.
   CloudNativePG's resource types aren't in the `admin` ClusterRole either: its manifest adds none of them to it.
   The two newer pieces do add rights to `admin`, on purpose, and only inside the app namespaces:
   - cert-manager's own roles aggregate into `admin` and `edit`, so the account may create and change Certificates,
     Issuers and CertificateRequests there, but no ClusterIssuers;
   - db-operator's ClusterRole `db-operator-app-databases` adds `databases` and `dbusers`, so an app can declare its
     database (see "Shared PostgreSQL"); the servers (`DbInstance`) stay root's.

Why it is built this way:

- The token goes in `module_defaults`, not `environment:`: Ansible puts environment variables on the `sudo … sh -c`
  command line, readable by any local user with `ps`. `kubernetes.core` marks `api_key` as `no_log`, and the mint
  task is `no_log`.
- No kubeconfig file for the deploy user, so no token is kept on disk (but see "Limits": a module file holds it while
  a task runs).
- A fresh token per app role, so a long playbook run never hits an expired one.
- Revoke: delete the ServiceAccount (all its tokens stop working); otherwise they expire after 1h.

Checked on the vagrant VM on 2026-10-18, when autobott's k3s role still set the account up (same model; the account
was then named `autobott-deployer`, the deploy user `kubeops`):

- The deployer token lives 1h (`exp - iat = 3600`) and stays out of the Ansible output (below `-vvv`, see Limits).
- `kubectl auth can-i … --as=system:serviceaccount:autobott-system:autobott-deployer`:
  - `--list -n <app>`: the namespace `admin` set, including `serviceaccounts/token` inside the namespace;
  - `no` for `create helmcharts.helm.cattle.io -n <app>`, tokens in `autobott-system`, anything in `kube-system`,
    `patch namespaces` and `create clusterrolebindings`.
- Refused when tried with a real deployer token: creating a namespace, relabelling the app's namespace to
  `privileged`, a `HelmChart`, a pod mounting `hostPath: /`, a privileged `hostPID` pod, a RoleBinding to
  `cluster-admin`, reading `kube-system` Secrets.
- `kubeops` is locked, `nologin`, no sudo.

Checked on the vagrant VM on 2026-10-24, when this role took the account over from autobott's k3s role:

- The first run only changed the account namespace's `managed-by` label, `kubeops`'s description and the new CA copy
  (the same certificate as k3s's own copy, which the k3s role then deleted); the following full runs changed nothing.
- The account's rights are unchanged (`yes` for deployments in an app namespace; `no` for HelmCharts, namespaces,
  `kube-system` Secrets, tokens in `autobott-system`).
- A dry run of an app pointed at an existing namespace without the `managed-by` label fails with the label message.

Checked on the vagrant VM on 2026-11-03, when autobott's k3s role took the deploy user (now `kubeans`) and the CA copy
back, and the account was renamed `autobott`:

- **First full run** (autobott's k3s role had run first), changed 14 things, all from the rename:
  - the new account, and its binding in each of the 10 app namespaces;
  - the removal of `autobott-deployer` and its bindings;
  - the index page's text.
- **Repeat runs:** a second run and `--check --diff` changed nothing.
- **Bindings:** the account is bound in the app namespaces only, not in `postgres` or `cnpg-system`.
- **Rights:**
  - `yes` for deployments and RoleBindings in an app namespace;
  - `no` for HelmCharts, `kube-system`, `cnpg-system` and `postgres` Secrets, exec into `postgres`, CloudNativePG
    Clusters, namespaces and PVs;
  - `autobott-deployer` gets `no` everywhere.
- **The apps answer:** the index `200`, Zitadel's OIDC discovery `200`, Authelia's portal `200`, and a protected app
  redirects to it.
- **A missing deploy user** (`k8s.deploy_user: nosuchuser`) stops the run at the new check with its message, before
  any change.
- **Zitadel's key** is generated on the machine that runs Ansible, also from inside a block that switches to `kubeans`.
- **No token in the output** of the three runs.

**Planned (not implemented): people.** autobott's k3s role will let people log in to the API (its About.md,
"Planned (not implemented): API access for people"). Which person may work in which app namespace is this repo's
part: root would bind them to `edit` in those namespaces, given as plain RBAC subjects in the inventory, the way it
binds the `autobott` account.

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

- **Root creates the Middleware:** the `autobott` account can't create Traefik Middlewares (Traefik's chart doesn't add
  its resources to the `admin` ClusterRole: `rbac.aggregateTo: []`), so the Authelia role applies it with the admin
  kubeconfig. The account can create Ingresses, which is all a protected app needs.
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
  `sso: true`). Before it creates the namespace, root looks the Middleware up (the account can't read Middlewares) and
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
the name of its CloudNativePG cluster (`cluster`, default `postgres`). The `db-base/postgres` role deploys both and
registers the server with db-operator (`roles/core/db_operator`); its About.md covers the operator, the server, its
limits and how apps reach it. An app that keeps its data in PostgreSQL gets a login and a database there, instead of
a server of its own, and `namespace.yaml` has no part in it any more: the app declares them itself.

- **The app declares its database:** a db-operator `Database` object in its own namespace
  (`templates/database.yaml.j2`, `instance` from its `database.instance` setting, `deletionProtected: true`), applied
  by the deploy user like the rest. The account may do that: db-operator adds `databases` and `dbusers` to `admin`.
  db-operator then makes the database and a login for it on the server, both named `<namespace>-<name>`, and writes
  the connection details into a Secret in the app's namespace. See `roles/webservices/zitadel` for the pattern.
- **The order of the run:** the app applies its NetworkPolicy and the `Database` object first, waits until the object
  reports ready and its Secret exists, and only then the workload, which can't start without that Secret.
- **The app connects** with `POSTGRES_HOST`, `POSTGRES_PORT`, `POSTGRES_DB`, `POSTGRES_USER` and `POSTGRES_PASSWORD`
  from that Secret, asking for TLS (`sslmode=require`; the server's certificate isn't checked: the traffic never
  leaves the node). The server does not enforce TLS for now (see `db-base/postgres`). The host is `<cluster>-rw.<namespace>.svc` on 5432. The app must support the server's PostgreSQL
  major version.
- **What a new host needs:**
  - `run_role_k8s_certmanager: true`, `run_role_k8s_db_operator: true` and `run_role_k8s_postgres: true`;
  - `k8s_postgres.secrets.admin_password` in the inventory secrets, the password of db-operator's login on the server
    (`openssl rand -hex 24`: no spaces, single quotes or backslashes);
  - `k8s_zitadel.secrets.db_password` no longer exists: Zitadel's database password is made by db-operator.
- **Each app reaches only its own database:** the login only gets into the database with its own name (`pg_hba`). The
  shared PostgreSQL's NetworkPolicy lets in the pods that carry the label `autobott-k8s/postgres-client: "true"`, and
  the app labels its pods with it. Anyone who can create pods can set that label, the `autobott` account too, so on the
  network the isolation between apps rests on who may create pods. What guards the data are the logins: an app has the
  password of its own login only, and that login reaches only its own database.
- **Removing the app** (`state: absent`) deletes the namespace and the `Database` object with it, but the database and
  the login stay in PostgreSQL (deletion protection): deploying the app again takes them over, and the app finds its
  data. db-operator has to be running, and the server entry present, while the app is removed: it takes its finalizer
  off the object, and without it the namespace stays in `Terminating`.
- **The `autobott` account never works in the shared PostgreSQL's namespace:** its role passes
  `k8s_namespace_deployer: false`, so root doesn't bind the account there and mints no token, and the role applies
  its manifests as root. db-operator's own login on the server is the server's business (see `db-base/postgres`).

## Host directories: local PersistentVolumes

Apps whose data stays on the host (media libraries, downloads, app state on ZFS) mount it through `local`
PersistentVolumes that root sets up: `tasks/volumes.yaml`, imported by `namespace.yaml` with the input
`k8s_namespace_volumes` (fields in the header of `namespace.yaml`).

- **Root creates them:** the `autobott` account cannot create PersistentVolumes (they are cluster-wide), and Pod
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
- A token of the `autobott` account is admin in every namespace the account is bound to, not only in the app it was
  minted for.
- **The token sits in a module file while a task runs.** Ansible's pipelining is off, so each task's module file,
  token included, is written to Ansible's temporary directory on the host. Only the login user, the deploy user and
  root can read it, and it is deleted when the task ends.
- The Ansible user can still sudo to root: this protects against buggy roles, not against a compromised Ansible
  controller.

## Configuration Reference

| File | Purpose |
|------|---------|
| `defaults/main.yaml` | Cluster settings (`k8s`), `autobott_k8s_version`, the logins `k8s_admin_access` and `k8s_deploy_access`, inputs of `namespace.yaml` |
| `tasks/main.yaml` | Checks the host's side of the access (admin kubeconfig, deploy user, CA copy) and creates the `autobott` account; first role of the play |
| `tasks/namespace.yaml` | Shared by app roles: namespace (only its own), the account's access to it, a 1h token of the account, the Authelia Middleware check; or deletes the namespace |
| `tasks/volumes.yaml` | Imported by `namespace.yaml`: the app's host directories as local PVs reserved for its claims |
| `tasks/webhook_scope.yaml` | Shared by `core/certmanager` and `core/db_operator`: spells out the default scope of the rules of webhook registrations before they are applied |
