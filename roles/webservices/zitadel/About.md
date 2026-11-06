# Zitadel Role — Architecture & Decisions

## Overview

Deploys Zitadel (`ghcr.io/zitadel/zitadel`), an identity provider: users and organizations, with OIDC and SAML for the
apps that sign in with it. Its login UI (`ghcr.io/zitadel/zitadel-login`) runs next to it, in the `zitadel` namespace. A
standalone app with its own login: it never sits behind Authelia, which stays the cluster's single sign-on in front of
the protected apps. Its data stays in the cluster's shared PostgreSQL (`roles/db-base/postgres`), in a database and
with a login of its own, which db-operator (`roles/core/db_operator`) makes from a `Database` object of this role.

## Decisions

- **Two Deployments:**
  - `zitadel`: the API, the console (`/ui/console/`) and the OIDC and SAML endpoints;
  - `login`: Zitadel's login UI (v2, Next.js) under `/ui/v2/login`, the login of new Zitadel 4 instances. Zitadel
    releases it with the API under the same tag, so both run `version`.
- **HTTPS only, one host:** one Ingress on `ingress.host`, on Traefik's `websecure` entry point only, like Authelia's
  portal. `/ui/v2/login` goes to the login UI, the rest to Zitadel. Traefik talks h2c to Zitadel (an annotation on its
  Service), so gRPC clients work through the ingress too. On the vagrant VM: `https://zitadel.k3s.localhost:8446/`.
- **Its URLs:** Zitadel builds every URL from `ingress.host` and `https_port` (its `ExternalDomain`, `ExternalPort`
  and `ExternalSecure: true`). The OIDC issuer is `https://<host>[:<https_port>]`, without the port on 443.
  `https_port` must be the port browsers use: by default autobott's `k3s.https_port` (8446 on the VM). A new host or
  port takes effect on Zitadel's next start, which moves the instance to it.
- **`init zitadel`, then `start-from-setup`, on every start:** an init container creates or checks Zitadel's schemas
  and tables in its database; then Zitadel migrates them to its version, creates the first instance on an empty
  database, and serves. Both run with Zitadel's own login: the steps of `zitadel init` that need a PostgreSQL admin
  (creating the user and the database, granting) are left out, because db-operator created both. A new `version`
  migrates on its first start, and `Recreate` keeps one version on the database at a time. The very first start takes
  a minute or two; the run waits up to 10 minutes for each pod.
- **Database:** the shared PostgreSQL (`roles/db-base/postgres`), declared by this role itself. `templates/database.yaml.j2`
  is a db-operator `Database` object (`kinda.rocks/v1beta1`) in the `zitadel` namespace, applied by the deploy user like
  the rest. It names the shared PostgreSQL's server entry (`database.instance`, `postgres`: the one `db-base/postgres`
  registers) and the Secret `zitadel-database`. From it db-operator makes the database and a login for it on the server,
  both named `<namespace>-<name>`, so `zitadel-zitadel`, and writes the connection details into that Secret:
  `POSTGRES_DB`, `POSTGRES_USER` and `POSTGRES_PASSWORD` (a password db-operator makes itself: nobody sets it), and
  `POSTGRES_HOST` and `POSTGRES_PORT`, which the object's two credential templates add (`{{ .Hostname }}` and
  `{{ .Port }}`, Go templates that db-operator fills in: the template file wraps them in `{% raw %}`, so that Ansible
  leaves them alone). The shared PostgreSQL's major version must stay in Zitadel's range: 14 to 18.
  - **The order of the run:** the NetworkPolicies and the Database first; then the role waits until the object reports
    `status.status: true` and the Secret exists (30 tries, 5 seconds apart; not in check mode); only then the rest,
    because Zitadel's pod can't start without that Secret.
  - **How Zitadel gets it:** as environment variables, on the init container and on Zitadel itself, from one list in
    `templates/deployment.yaml.j2` (`ZITADEL_DATABASE_POSTGRES_HOST`, `_PORT`, `_DATABASE`, `_USER_USERNAME`,
    `_USER_PASSWORD`). They win over the configuration file, which keeps only the TLS mode of the login
    (`User.SSL.Mode: require`: the server takes app logins over TLS only, and the traffic never leaves the node, so the
    certificate isn't checked). The pod `zitadel` (not the login UI, which never talks to PostgreSQL) carries the label
    `autobott-k8s/postgres-client: "true"` that the shared PostgreSQL's network rule asks for.
  - **Who owns what:** db-operator owns the database (`db-operator` is its owner in `\l`); Zitadel's login has all rights
    on it and creates its own schemas and tables, so `init zitadel` needs no admin. The login reaches no other database.
  - **Deletion protection** (`deletionProtected: true`): removing the app deletes the Database object but not the
    database or the login on the server, as before (see "Removing it").
  - **The Secret is db-operator's,** not this role's: the role doesn't make it and leaves it out of the pod's
    `checksum/config`. db-operator keeps the password in it; it makes a new one (and sets it on the login) only when the
    Secret is gone, e.g. after the namespace was deleted. Zitadel reads it at start.
- **Switching from the old per-app database:** until this version, root gave Zitadel a login and a database named
  `zitadel` (the k8s role's `tasks/namespace.yaml`, with `secrets.db_password`). The first run of this version removes
  those objects from the `postgres` namespace and the label from Zitadel's namespace, as that file does for any app that
  stops asking; the login and the database `zitadel` stay on the server. Zitadel then starts on a new, empty database,
  `zitadel-zitadel`, and creates a new instance. On the test VM that is the intention: the old data was dropped by hand
  (`DROP DATABASE zitadel`, `DROP ROLE zitadel`). A real host that already runs Zitadel has to copy `zitadel` into
  `zitadel-zitadel` (`pg_dump`, `pg_restore`) before Zitadel first starts on the new, empty database, or its users and
  settings stay behind in the old one. Not run here.
- **The login UI's key:** the login UI calls Zitadel's API as the system user `login-client` (role
  `IAM_LOGIN_CLIENT`), with JWTs signed by an RSA key, and Zitadel checks them with the public half (`SystemAPIUsers`,
  in the ConfigMap). That is how Zitadel's Helm chart connects them, instead of the token file that Zitadel writes once,
  when it creates its first instance: no file to share between the pods, and it works on any database. The role
  generates the key once with `openssl` on the host and keeps it in the Secret `login`, where it reads it back on every
  run, so it needs no setting. A new key (after `state: absent`, or a deleted Secret) only restarts both pods. Zitadel
  logs three warnings for each of these calls (`authz: verify access token`, ...): it tries the JWT as a user's token
  before the system user's, which then passes. Expected, not an error.
- **Secrets,** from the inventory secrets into Kubernetes Secrets:
  - `secrets.masterkey` encrypts the keys in Zitadel's database. Exactly 32 characters, and keep it: Zitadel can't read
    a database encrypted with another one. Zitadel reads it from a file (`--masterkeyFile`), not from the pod spec;
  - the login UI signs its session cookie with a secret derived from the masterkey (sha256): it stays the same
    between runs, without a setting of its own.

  The database login is not among them: db-operator makes it, in its own Secret (see "Database"), so the inventory has
  no database password for Zitadel any more. The ConfigMap holds no secret either.

  The pods read them at start. The Deployments of Zitadel and of the login UI carry checksums, so a change rolls them.
- **The first instance** (`first_instance`): Zitadel creates it when it starts on an empty database, with the
  organization `org_name`, the first admin (owner of the instance) and the login policy, and keeps them in its database.
  Changing these settings afterwards changes nothing: use the console. The admin's password comes from the inventory,
  so Zitadel doesn't ask for a new one at the first login. The role checks it against Zitadel's default password
  policy before it deploys anything (8 characters or more, a lowercase and an uppercase letter, a digit and a symbol):
  Zitadel would refuse it, and its pod would never get ready. The login name is
  `<username>@<org_name, lowercase>.<host>`, `zitadel-admin@zitadel.zitadel.k3s.localhost` on the VM.
- **Self-registration** (`first_instance.registration`, default `false`) sets `AllowRegister` of the login policy that
  Zitadel gives the first instance. Off, only admins create users, in the console. Like the rest of the first instance,
  later changes go through the console (the instance's login settings).
- **Pod Security `restricted`:** the pods run as non-root users (Zitadel as the image's `1000`, the login UI as the
  image's `1001`), with read-only root filesystems (`/tmp` is an emptyDir) and without API tokens.
  `enableServiceLinks: false`: Zitadel reads every `ZITADEL_*` variable as configuration, and Kubernetes would set
  `ZITADEL_PORT=tcp://...` for the Service `zitadel`.
- **NetworkPolicies, applied first:** the ingress controller reaches Zitadel (8080) and the login UI (3000), and the
  pods of the namespace reach each other (login UI → Zitadel). Nothing else gets in. Zitadel reaches the shared
  PostgreSQL through that one's NetworkPolicy, which lets in the pods that carry the label
  `autobott-k8s/postgres-client`, in any namespace (Zitadel's pod does).
- **No usage reports:** Zitadel's service ping to zitadel.com is off.
- **Not set up:** email. Zitadel sends verification and password-reset emails only once an SMTP server is set in the
  console. No Redis cache (Zitadel's default).
- **Removing it:** `state: absent` deletes the namespace, with the pods, the Secrets and the login UI's key. The Database
  object goes with it, but it is deletion protected: the database `zitadel-zitadel` and its login stay in the shared
  PostgreSQL. Deployed again with the same masterkey, db-operator takes the database over again (the login gets a new
  password, in a new Secret) and Zitadel finds its instance. db-operator has to be running, with its server entry in
  place, while the namespace is deleted: it takes its finalizer off the Database object first, and without it the
  namespace stays in `Terminating`. While the Database object exists, `db-base/postgres` refuses to be removed.

Checked on the vagrant VM on 2026-11-06 (Zitadel switched from the old per-app database `zitadel`):

- **Deploy** (`make vagrant-run TAG=role_k8s_zitadel`): `failed=0`. `Database/zitadel` reports `status.status: true`; the
  Secret `zitadel-database` has `POSTGRES_DB` and `POSTGRES_USER` `zitadel-zitadel`, `POSTGRES_HOST`
  `postgres-rw.postgres.svc`, `POSTGRES_PORT` `5432` (so the Go templates reached the cluster as they were, and
  db-operator filled them in) and `POSTGRES_PASSWORD`. `zitadel` and `login` are `1/1`; the discovery URL answers 200;
  the init container verified its schemas without an admin. `\l` shows `zitadel-zitadel` owned by `db-operator`.
- **The old way is gone:** the same run removed the old `DatabaseRole`, CloudNativePG `Database` and Secret
  `login-zitadel` from `postgres`, and the label `autobott-k8s/postgres-client` from the namespace. The old login and
  database stayed, and were dropped by hand (`DROP DATABASE zitadel`, `DROP ROLE zitadel`).
- **Removal guard:** with `Database/zitadel` present, a dry run of `state: absent` for `db-base/postgres` fails with
  "Apps are still deployed on the shared PostgreSQL: their Database objects (zitadel/zitadel) ...".
- **Removed and deployed again keeps the data:** before removal the eventstore held 618 events of the one instance
  `398418598340638992` (plus 363 system events). `state: absent` took 29 s, the namespace was deleted completely (no
  `Terminating`), `\l` still listed `zitadel-zitadel`. After the new deploy: the same instance with the same 618 events
  (995 events in all, up from 981, so nothing was lost), exactly one `instance.added`, `org.added` and
  `user.human.added` event, and the setup only verified its migrations. So the instance came back, not a new one.
  Signing in as the first admin was not tried in that run (it needs a person).
- **Nothing left to change:** `--check --diff` gives `changed=0`.

## Configuration Reference

| Setting (`k8s_zitadel.*`) | Default | Purpose |
|---------------------------|---------|---------|
| `state` | `present` | `absent` deletes the namespace (the database stays in the shared PostgreSQL) |
| `namespace` | `zitadel` | also the first part of the name of its login and database on the shared PostgreSQL (`<namespace>-zitadel`) |
| `version` | `v4.20.0` | image tag of Zitadel and of the login UI |
| `secrets.masterkey` | `""` | required, inventory secrets; exactly 32 characters |
| `database.instance` | `postgres` | the shared PostgreSQL's server entry in db-operator (`k8s_postgres.instance` of `db-base/postgres`) |
| `first_instance.org_name` | `ZITADEL` | organization of the first admin |
| `first_instance.admin` | `username: zitadel-admin` | `{username, password, first_name, last_name, email}`; `password` required, inventory secrets |
| `first_instance.registration` | `false` | self-registration on the login page |
| `https_port` | autobott's `k3s.https_port`, else `443` | port of Zitadel's URLs |
| `ingress.host` | `zitadel.<k8s.domain>` | |
| `resources`, `login_resources` | 50m / 256Mi, 1Gi limit; 10m / 128Mi, 512Mi limit | `resources` also for the init container |

| File | Purpose |
|------|---------|
| `templates/zitadel.yaml.j2` | Zitadel's configuration, without secrets (in the ConfigMap, with the login UI's public key) |
| `templates/steps.yaml.j2` | the first instance, with the admin's password (in the Secret `zitadel`) |
| `templates/secret.yaml.j2` | `zitadel` (masterkey, first instance), `login` (key, cookie secret) |
| `templates/database.yaml.j2` | the `Database` object that db-operator makes Zitadel's database and login from, and the Secret `zitadel-database` |
| `templates/deployment.yaml.j2` | `zitadel` (with its init container; both read the database login from that Secret) and `login` |
| `templates/service.yaml.j2`, `templates/ingress.yaml.j2` | `zitadel:8080` (h2c), `login:3000`; the Ingress |
| `templates/netpol.yaml.j2` | the NetworkPolicies |
