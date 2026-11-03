# Zitadel Role — Architecture & Decisions

## Overview

Deploys Zitadel (`ghcr.io/zitadel/zitadel`), an identity provider: users and organizations, with OIDC and SAML for the
apps that sign in with it. Its login UI (`ghcr.io/zitadel/zitadel-login`) runs next to it, in the `zitadel` namespace. A
standalone app with its own login: it never sits behind Authelia, which stays the cluster's single sign-on in front of
the protected apps. Its data stays in the cluster's shared PostgreSQL (`roles/db-base/postgres`), in a database and
with a login of its own.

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
  (creating the user and the database, granting) are left out, because root created both. A new `version` migrates on
  its first start, and `Recreate` keeps one version on the database at a time. The very first start takes a minute or
  two; the run waits up to 10 minutes for each pod.
- **Database:** the shared PostgreSQL (`roles/db-base/postgres`). Root gives Zitadel a login and a database there,
  both named after the namespace (`zitadel`), the database owned by the login, with `secrets.db_password` as the
  login's password (the k8s role's `tasks/namespace.yaml`, `k8s_namespace_postgres`). A new `db_password` reaches
  PostgreSQL with the next run, and restarts Zitadel with it. Zitadel connects to `k8s_postgres_host` over TLS
  (`require`: the traffic never leaves the node), and its login reaches no other database. The shared PostgreSQL's
  major version must stay in Zitadel's range: 14 to 18.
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
  - `secrets.db_password`, in a second configuration file in the Secret `zitadel`: the ConfigMap holds no secret. Root
    also keeps it next to the shared PostgreSQL, which sets the login's password from it;
  - the login UI signs its session cookie with a secret derived from the masterkey (sha256): it stays the same
    between runs, without a setting of its own.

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
  PostgreSQL through that one's NetworkPolicy, which lets in the namespaces that root gave a database.
- **No usage reports:** Zitadel's service ping to zitadel.com is off.
- **Not set up:** email. Zitadel sends verification and password-reset emails only once an SMTP server is set in the
  console. No Redis cache (Zitadel's default).
- **Removing it:** `state: absent` deletes the namespace, with the pods, the Secrets and the login UI's key. Its login
  and its database stay in the shared PostgreSQL: deployed again with the same masterkey, Zitadel finds its instance.

## Configuration Reference

| Setting (`k8s_zitadel.*`) | Default | Purpose |
|---------------------------|---------|---------|
| `state` | `present` | `absent` deletes the namespace (the database stays in the shared PostgreSQL) |
| `namespace` | `zitadel` | also the name of its login and database on the shared PostgreSQL |
| `version` | `v4.20.0` | image tag of Zitadel and of the login UI |
| `secrets.masterkey`, `secrets.db_password` | `""` | required, inventory secrets; the masterkey exactly 32 characters, `db_password` the password of its login on the shared PostgreSQL |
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
| `templates/secret.yaml.j2` | `zitadel` (masterkey, database password, first instance), `login` (key, cookie secret) |
| `templates/deployment.yaml.j2` | `zitadel` (with its init container) and `login` |
| `templates/service.yaml.j2`, `templates/ingress.yaml.j2` | `zitadel:8080` (h2c), `login:3000`; the Ingress |
| `templates/netpol.yaml.j2` | the NetworkPolicies |
