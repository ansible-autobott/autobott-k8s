# Enroll Role — Architecture & Decisions

## Overview

This role enrolls a cluster: on a Kubernetes cluster that already runs on the host, it sets up what the other roles
need to deploy there. It is switched on per host with `run_role_k8s_enroll: true`, and every app role refuses a host
without it.

autobott-k8s deploys apps to a Kubernetes cluster that already runs on the host; it never installs Kubernetes, and it
only talks to the cluster's API (see "Only the API"). The cluster-wide software it adds is cert-manager
(`roles/core/certmanager`), and the CloudNativePG operator behind the shared PostgreSQL (`roles/core/postgres`).

This role, `base/k8s_provision` and the helpers of `roles/base/_helpers` are the plumbing every other role builds on.
The roles import the helpers by their bare names (`roles/base/_helpers` is on the role path, `ansible.cfg`); no role
imports or reads `base/k8s_provision`:

| Role or task file | What it does | How it runs |
|------|--------------|-------------|
| `base/enroll` (this one) | The cluster settings and the two logins every role reads; checks that the host provides the access autobott-k8s deploys with; creates the `autobott` account the apps are deployed with | First role of the play |
| `base/k8s_provision` | The services list (`k8s_provision.services`): the apps' namespaces, the account's access to them, their logins and databases on the shared PostgreSQL, Authelia's Middleware and the Ingresses; and the namespaces only root deploys into (`k8s_provision.root_namespaces`: the shared PostgreSQL's), refused to the account (`roles/base/k8s_provision/defaults/main.yaml`) | Three times: phase `namespaces` right after this role (every namespace), phase `databases` after `core/postgres` (the logins, databases and their Secrets), phase `routes` last (the Middleware and the Ingresses) |
| `base/_helpers/k8s_deploy_ready` | Before a role deploys: checks that its namespace (the role's own setting) is there with the right labels and the account's access, claims it for the role (label `autobott-k8s/owner`: one app role per namespace) and mints a short-lived token | Imported by every app role, and by `core/postgres` (no account, namespace refused to it) |
| `base/_helpers/k8s_volumes` | Turns a role's host directories into local PersistentVolumes reserved for its namespace | Imported after `k8s_deploy_ready` by the app roles with host directories, and by `core/postgres` |
| `base/_helpers/k8s_sso_guard` | Deletes the Ingresses of an app's namespace that reach it without Authelia's Middleware, before the app's own login goes off (see "Single sign-on") | Imported by `servarr/servarr`, and by `servarr/transmission`, `media/stash` and `media/xbvr` with `sso: true` |
| `base/_helpers/k8s_namespace` | Creates or deletes one namespace, either with the account's access (an app's) or marked as refused to it (the shared PostgreSQL's) | Included by `base/k8s_provision`'s phase `namespaces`, once per namespace |
| `base/_helpers/k8s_deploy_token` | Mints the account's short-lived token, read through this role's `k8s_deploy_access` | Imported by `k8s_deploy_ready`, and by `base/k8s_provision`'s phases `databases` and `routes` |

The header of each helper's `tasks/main.yaml` lists its inputs.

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
  `run_role_k8s_enroll` and every app role default to off.
- **No setting of autobott's is read.** The inventory is shared, but the roles here read only their own settings and
  the cluster settings above (`k8s.*`): `run_role_k8s_enroll`, the time zone (`k8s.timezone`) and the cluster's HTTPS port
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
| An `admin` ClusterRole that reaches nothing running as cluster admin | | yes, `base/k8s_provision` checks it |

`tasks/main.yaml` fails early, with a message and before anything changes, when the admin kubeconfig, the deploy user
or the CA copy is missing. For a cluster autobott doesn't install, set `run_role_k8s_enroll: true`, provide the deploy user,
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
  whole playbook, or `-t role_k8s_enroll` before an app role alone: an app role that runs alone doesn't create the account.

What autobott-k8s still does on the host itself:
- **One change:** root creates the app data folders behind the apps' local volumes (the volumes helper,
  `roles/base/_helpers/k8s_volumes/tasks/main.yaml`).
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

Ansible never deploys apps with the admin kubeconfig. This role creates the `autobott` account; for each service,
`base/k8s_provision` (phase namespaces) creates the namespace and binds the account to it. Each app role has its own
namespace setting (`k8s_<app>.namespace`, default the role's name), written again in its service; nothing checks that
they agree. Before it deploys, it checks that namespace with the deploy-ready helper
(`roles/base/_helpers/k8s_deploy_ready`): it exists, autobott-k8s made it, the account is bound to it, and no other app
role owns it. On the first run the helper claims it for the role (label `autobott-k8s/owner=<role>`: one app role per
namespace, a second one fails, since each would delete the other's volumes and NetworkPolicies). It then mints a 1h
token of the account, and the role applies its manifests as the deploy user with that token (`k8s_deploy_access`). A
namespace made by hand with the same labels and RoleBinding works the same way: the app role never reads
`base/k8s_provision`. To remove an app, turn its role off and set `state: absent` on its service; a role left on fails
on its missing namespace and says so. What keeps the account from being root on the node, and how that was checked:
the header of the namespace helper, `roles/base/_helpers/k8s_namespace/tasks/main.yaml`.

## App manifests

- Kubernetes manifests are Jinja templates in the app role's `templates/`, without `namespace:` (the task sets it).
- They are rendered with the template lookup and applied one resource per loop item, so the output shows which
  resource changed, and `--check --diff` is a dry run that shows the diffs
  (`make vagrant-run EXTRA_ARGS="--check --diff"`). The module's own `template:` option is not used: in
  kubernetes.core 6.5 and 6.6 it triggers an ansible-core 2.23 deprecation warning.
- Server-side apply with the field manager `autobott-k8s` and `force_conflicts`: fields removed from a template are
  removed from the cluster, and changes made by hand are taken back.
- **No pruning:** a resource removed from a template stays in the cluster. Delete it by hand, or remove the app
  (`state: absent` on its service, with its role off) and deploy it again. The exceptions are `base/k8s_provision`'s: it owns the Ingresses
  and the database objects by label and deletes the ones no service renders any more.
- **The Ingresses are not in the app roles:** they are in `base/k8s_provision`, whose manifests set `metadata.namespace`
  themselves, because one task applies Ingresses of many namespaces.

## Addresses

There is no cluster domain setting. The address of each app is the `hosts` of its service in
`k8s_provision.services` (`roles/base/k8s_provision`), which you write out. The two apps that also need an address in
their own configuration have their own setting for it: Authelia's `cookies` (the cookie domain and the portal's
`authelia_url`) and Zitadel's `host`. Write the same hosts in their services.

- **A real host:** set the hosts of the services, Authelia's `cookies` and `rules`, and Zitadel's `host` in the
  host's inventory. The DNS records (e.g. a wildcard `*.example.com`) are yours: this repo only names the hosts.
- **One cookie domain for the protected apps:** Authelia's single sign-on covers the apps under a cookie's domain, so
  put them under one (or give Authelia one cookie per domain). A cookie domain needs a dot: Authelia refuses one
  without.
- **The defaults fit the vagrant VM:** browsers and curl resolve every `*.localhost` name to the local machine, so
  `http://<app>.k3s.localhost:8083/` reaches the VM (vagrant forwards 8083 to the same port there, Traefik's HTTP
  port) without DNS. Plain `localhost` would have no dot, hence `k3s.localhost`.
- **`k8s_config` is also a default of this role:** some app roles' defaults read it (e.g. `k8s_config.ingress.https_port`),
  and so do the helpers they import. As a role default (the same merge of `k8s_defaults` and `k8s`) it resolves in an
  app role that runs alone (`-t role_k8s_<app>`), when no task of this role has run.

## Single sign-on

The cluster's single sign-on is split in two. `web-base/authelia` installs Authelia (its About.md covers users, rules
and cookies), in its own namespace (`k8s_authelia.namespace`, default `authelia`). `base/k8s_provision` puts the apps
behind it: a service with `authelia: true` gets the Traefik forwardAuth Middleware, which that role creates in the
namespace of Authelia's service (`authelia` in `k8s_provision.services`) in its phase routes
(`roles/base/k8s_provision/tasks/routes.yaml`). Write the same namespace in both; phase routes fails while Authelia's
Service is missing from the service's namespace. The app roles know nothing about it. There is no cluster setting for
it any more (`k8s.sso` and `k8s_sso_middleware_ref` are gone).

- **Root creates the Middleware:** the `autobott` account can't create Traefik Middlewares (Traefik's chart doesn't add
  its resources to the `admin` ClusterRole: `rbac.aggregateTo: []`), so `base/k8s_provision` applies it with the admin
  kubeconfig. The account can create Ingresses, which is all a protected app needs.
- **Traefik asks Authelia about every request** of a route behind the Middleware and passes it on only when Authelia
  approves; a browser that isn't logged in goes to Authelia's portal. One login covers every app under the cookie's
  domain.
- **No protected app without the Middleware:** Traefik doesn't build a route whose Middleware doesn't exist, and its
  requests go to whatever else answers the host (a catch-all such as the front page without a host, or Traefik's
  404): the app is unreachable, and nothing says why. So `base/k8s_provision` (phase routes) checks that Authelia's
  Service exists before it routes anything, and fails the run when it doesn't: deploy Authelia first (`run_role_k8s_authelia: true`,
  tag `role_k8s_authelia`).
- **No app without a login left open:** an app with no login of its own (the *arrs always; transmission, xbvr and
  stash with `sso: true`) labels its Service `autobott-k8s/sso: required`. `base/k8s_provision` refuses a service that
  routes to such a Service without `authelia: true`: it deletes the service's Ingresses, then fails the run.
- **Isolated before it starts:** the app applies its NetworkPolicy before its workload, so its first pods (a new
  namespace has no NetworkPolicy) never answer any pod of the cluster. Before it applies the workload without its
  login, the app role deletes the Ingresses of its namespace that route to it without the Middleware (left from a run
  before its `sso` was on; the helper `k8s_sso_guard`). Its Ingress comes back last, from
  `base/k8s_provision`'s phase routes, behind Authelia: until then the app has no address, and the check above
  refuses a service without `authelia: true`.
- **HTTPS:** Authelia's session cookie only travels over HTTPS, so the protected apps are used at
  `https://<host>/`: on the vagrant VM `https://<app>.k3s.localhost:8446/` (vagrant forwards 8446 to the
  same port there, Traefik's HTTPS port), with Traefik's self-signed certificate. Where the cluster redirects HTTP
  to HTTPS (autobott's `k3s.https_redirect`, on for the vagrant VM), plain HTTP gets there too; without the redirect
  Authelia refuses it (`400`).
- The Middleware is a resource of Traefik's CRDs (`middlewares.traefik.io`, `traefik.io/v1alpha1`), which k3s
  installs with Traefik.

## Shared PostgreSQL

The `core/postgres` role deploys the cluster's shared PostgreSQL, in its own namespace (`k8s_postgres.namespace` and
`k8s_postgres.cluster`, settings of that role; `base/k8s_provision` has its own copy, `k8s_provision.postgres`); its
About.md covers the operator, the server, its limits and how apps reach it. An app that keeps its data in PostgreSQL
gets a login and a database there, instead of a server of its own, from its service, like its address.

- **The app's service asks for it:** `database: true` on the service (`roles/base/k8s_provision/defaults/main.yaml`, and
  the phase that makes them, `tasks/databases.yaml`). `base/k8s_provision` makes, as root, a login and a database on the
  server, both named `<namespace>-<name>`, as CloudNativePG objects next to it, and writes the connection details into
  the Secret `<name>-database` in the app's namespace. The app role declares nothing. See `roles/webservices/zitadel`
  for the pattern.
- **The order of the run:** `base/k8s_provision`'s phase namespaces makes the shared PostgreSQL's namespace before
  `core/postgres`; its phase databases runs after `core/postgres` and before the apps, and waits until CloudNativePG
  has made the login and the database: the Secret is there when the app role runs.
- **The app connects** with `POSTGRES_HOST`, `POSTGRES_PORT`, `POSTGRES_DB`, `POSTGRES_USER` and `POSTGRES_PASSWORD`
  from that Secret, over TLS (`sslmode=require`; the server's certificate isn't checked: the traffic never leaves the
  node). The server refuses a connection without TLS. The host is `<cluster>-rw.<namespace>.svc` on 5432. The app must
  support the server's PostgreSQL major version.
- **What a new host needs:** `run_role_k8s_postgres: true`, the shared PostgreSQL's namespace in
  `k8s_provision.root_namespaces` (`- name: postgres`), and `database: true` on the app's service. No password to set:
  `base/k8s_provision` makes one per login and keeps it next to the server.
- **Each app reaches only its own database:** the login only gets into the database with its own name (`pg_hba`). The
  shared PostgreSQL's NetworkPolicy lets in the pods that carry the label `autobott-k8s/postgres-client: "true"`, and
  the app labels its pods with it. Anyone who can create pods can set that label, the `autobott` account too, so on the
  network the isolation between apps rests on who may create pods. What guards the data are the logins: an app has the
  password of its own login only, and that login reaches only its own database.
- **Removing the app** (`state: absent` on its service) deletes the namespace with its Secret, and the objects of
  its login and database, but the login and the database stay in PostgreSQL (`retain`): deploying the app again
  takes them over, and the app finds its data.
- **The `autobott` account never works in the shared PostgreSQL's namespace:** it is an entry of
  `k8s_provision.root_namespaces`, so `base/k8s_provision` (phase namespaces) doesn't bind the account there and marks
  the namespace (label `autobott-k8s/deployer=refused`). `core/postgres` checks that mark before it deploys (a
  namespace made by hand must carry it too), mints no token and applies its manifests as root. `base/k8s_provision`
  refuses a marked namespace to every role that wants the account, and refuses the mark on a namespace the account
  already works in. It applies the logins and databases there as root for the same reason.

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
