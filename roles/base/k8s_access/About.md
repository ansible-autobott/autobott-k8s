# K8s Access Role — Architecture & Decisions

## Overview

autobott-k8s deploys apps to a Kubernetes cluster that already runs on the host; it never installs Kubernetes, and it
only talks to the cluster's API (see "Only the API"). The cluster-wide software it adds is cert-manager and
db-operator (`roles/core/`), and the CloudNativePG operator behind the shared PostgreSQL (`roles/core/postgres`).

This role and the two in `roles/_helpers/` (only imported, never in the play) are the plumbing every other role
builds on:

| Role | What it does | How it runs |
|------|--------------|-------------|
| `base/k8s_access` (this one) | The cluster settings and the two logins every role reads; checks that the host provides the access autobott-k8s deploys with; creates the `autobott` account the apps are deployed with | First role of the play |
| `_helpers/k8s_namespaces` | For one app: its namespace, the account's access to it and a short-lived token, its host directories; or deletes them (`roles/_helpers/k8s_namespaces/About.md`) | Imported by every app role, and by `core/postgres` |
| `_helpers/k8s_webhooks` | Spells out the default scope of the rules of webhook registrations before they are applied (the header of its `tasks/main.yaml` says why) | Imported by `core/certmanager` and `core/db_operator` |

The other roles don't declare a dependency on this one: they read its defaults, which Ansible shares with every role
of the play, so it has to stay in the play, first.

Its defaults fit the autobott k3s role (`../autobott/roles/k8s/k3s/About.md`), which installs and maintains the
cluster and provides the host side of that access.

## Same inventory as autobott

- The playbook runs with the inventory autobott runs with: same hosts, same connection settings (`ansible_user`,
  `ansible_become_pass` from the sops secrets), same sops key (`<inventory-dir>/sops_key`, `ansible.cfg` enables the
  same `community.sops` vars plugin).
- Ansible connects to the host over SSH, like autobott, and talks to the cluster API from the host itself
  (`https://127.0.0.1:6443`): the API is not reachable from outside (the k3s role firewalls it).
- The play targets `all` without gathering facts. A host is only contacted when a role is enabled on it:
  `run_role_k8s` and every app role default to off.
- **No setting of autobott's is read.** The inventory is shared, but the roles here read only their own settings and
  the cluster settings above (`k8s.*`): `run_role_k8s`, the time zone (`k8s.timezone`) and the cluster's HTTPS port
  (`k8s.ingress.https_port`) are set here, even where autobott has the same value. `make lint` checks it
  (`scripts/role_boundaries.py`, see "Role boundaries" in `AGENTS.md`).
- **Every variable starts with `k8s_`.** autobott's roles read `run_role_<name>` and `<name>` from the same
  `host_vars`: an app role here named `homepage` with `run_role_homepage: true` would also switch on autobott's
  bare-OS homepage on that host. So app roles use `run_role_k8s_<name>`, `k8s_<name>`, `k8s_<name>_defaults`, and
  the tag `role_k8s_<name>`.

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
| An `admin` ClusterRole that reaches nothing running as cluster admin | | yes, `_helpers/k8s_namespaces` checks it |

`tasks/main.yaml` fails early, with a message and before anything changes, when the admin kubeconfig, the deploy user
or the CA copy is missing. For a cluster autobott doesn't install, set `run_role_k8s: true`, provide the deploy user,
the CA copy and the packages yourself, and point the `k8s` settings at them.

## Only the API

autobott-k8s talks to the cluster's API and leaves the host to autobott: the deploy user, the CA copy and the packages
come from autobott's k3s role, the one place that manages the host (its About.md, "Handoff to deploy tools"). This
role hands every role its two logins. Both are defaults derived from the settings (don't set them), used as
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
- **One change:** root creates the app data folders behind the apps' local volumes ("Host directories" in
  `roles/_helpers/k8s_namespaces/About.md`).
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

Ansible never deploys apps with the admin kubeconfig. This role creates the `autobott` account; for each app,
`_helpers/k8s_namespaces` creates the namespace, binds the account to it and mints a 1h token of it, and the app role
applies its manifests as the deploy user with that token (`k8s_deploy_access`). What keeps the account from being root
on the node, and how that was checked: `roles/_helpers/k8s_namespaces/About.md`.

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
`kavita`, `stash`, `xbvr`, `romm`), and the front page's (samplecontent) is the domain itself. An app's own host
setting (`ingress.host`, `apps.<app>.host` in the servarr role) still overrides it, and an empty `ingress.host` in the
front page means "no host":
the catch-all page.

- **One line for a real host:** `k8s: {domain: example.com}` in the host's inventory moves every app to
  `<app>.example.com`. The DNS records (e.g. a wildcard `*.example.com`) are yours: this repo only names the hosts.
- **One domain for all the apps:** a single cookie on the domain can then cover them all, which is what Authelia's
  single sign-on needs. A cookie domain needs a dot (Authelia refuses one without), so the domain needs one too.
- **The default fits the vagrant VM:** browsers and curl resolve every `*.localhost` name to the local machine, so
  `http://<app>.k3s.localhost:8083/` reaches the VM (vagrant forwards 8083 to the same port there, Traefik's HTTP
  port) without DNS. Plain `localhost` would have no dot, hence `k3s.localhost`.
- **`k8s_config` is also a default of this role:** the app roles' defaults read `k8s_config.domain`, and their config
  merge runs before `_helpers/k8s_namespaces` sets `k8s_config` as a fact. As a role default (the same merge of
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
  requests go to whatever else answers the host (a catch-all such as the front page without a host, or Traefik's
  404): the app is unreachable, and nothing says why. So a role whose Ingresses reference the Middleware passes
  `k8s_namespaces_sso: true` to `_helpers/k8s_namespaces` (the servarr role does when an app is present; transmission, xbvr
  and stash with `sso: true`). Before it creates the namespace, root looks the Middleware up (the account can't read Middlewares) and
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
the name of its CloudNativePG cluster (`cluster`, default `postgres`). The `core/postgres` role deploys both and
registers the server with db-operator (`roles/core/db_operator`); its About.md covers the operator, the server, its
limits and how apps reach it. An app that keeps its data in PostgreSQL gets a login and a database there, instead of
a server of its own, and `_helpers/k8s_namespaces` has no part in it any more: the app declares them itself.

- **The app declares its database:** a db-operator `Database` object in its own namespace
  (`templates/database.yaml.j2`, `instance` from its `database.instance` setting, `deletionProtected: true`), applied
  by the deploy user like the rest. The account may do that: db-operator adds `databases` and `dbusers` to `admin`.
  db-operator then makes the database and a login for it on the server, both named `<namespace>-<name>`, and writes
  the connection details into a Secret in the app's namespace. See `roles/webservices/zitadel` for the pattern.
- **The order of the run:** the app applies its NetworkPolicy and the `Database` object first, waits until the object
  reports ready and its Secret exists, and only then the workload, which can't start without that Secret.
- **The app connects** with `POSTGRES_HOST`, `POSTGRES_PORT`, `POSTGRES_DB`, `POSTGRES_USER` and `POSTGRES_PASSWORD`
  from that Secret, asking for TLS (`sslmode=require`; the server's certificate isn't checked: the traffic never
  leaves the node). The server does not enforce TLS for now (see `core/postgres`). The host is `<cluster>-rw.<namespace>.svc` on 5432. The app must support the server's PostgreSQL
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
  `k8s_namespaces_deployer: false`, so root doesn't bind the account there and mints no token, and the role applies
  its manifests as root. db-operator's own login on the server is the server's business (see `core/postgres`).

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
| `defaults/main.yaml` | Cluster settings (`k8s`), `autobott_k8s_version`, the logins `k8s_admin_access` and `k8s_deploy_access`, the namespaces refused to the apps |
| `tasks/main.yaml` | Checks the host's side of the access (admin kubeconfig, deploy user, CA copy) and creates the `autobott` account; first role of the play |
