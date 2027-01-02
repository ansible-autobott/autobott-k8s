# AutoBott K8s

> [!WARNING]
> **Deprecated.** This repository is no longer maintained. Its work continues in AutoBott itself, on the
> [`v0.3.0` branch](https://github.com/ansible-autobott/autobott/tree/v0.3.0). Use that instead; this repo is kept
> for reference only.

Ansible playbooks to deploy self-hosted apps to Kubernetes, on the hosts managed by
[AutoBott](https://github.com/ansible-autobott/autobott).

## About:

AutoBott sets up Debian servers, including a single-node k3s cluster. AutoBott-k8s deploys apps onto that cluster:
every role generates Kubernetes manifests and applies them through the cluster API. Nothing is installed on the host,
and the cluster must already be there: AutoBott's k3s role also provides what deploying needs on the host (a deploy
user, a copy of the cluster's CA, two packages).

It runs with the same inventory as AutoBott, so one inventory describes both the hosts and the apps on their
clusters.

## AutoBott-k8s includes:
* a check that the host runs a cluster ready for deployments
* per app: its own namespace, with Pod Security enforced and no API tokens in its pods
* deployments as root with the cluster's admin kubeconfig, each app into its own namespace, claimed for its role
* dry runs with the diff of every changed resource (`--check --diff`)
* self-contained app roles, like Helm charts: from its own settings each one makes its namespace, its addresses
  (Ingresses, each with a TLS certificate), and a login and database of its own on the shared PostgreSQL or MariaDB
  where it needs one; `state: absent` on an app removes it (its data stays)
* single sign-on: one Authelia per cluster in front of the protected apps, for every route with `sso: true`. One
  login opens them all; an app without a login of its own is not routed outside it
* TLS certificates from cert-manager: Let's Encrypt (DNS-01 with Cloudflare) or self-signed
* a shared PostgreSQL, run by the CloudNativePG operator: one server for every app that keeps its data in
  PostgreSQL, each app with a login and a database of its own, which its role asks for
* a shared MariaDB, run by the mariadb-operator, the same way for the apps that keep their data in MariaDB
* a front page on the cluster's domain (the `samplecontent` role), with links to the apps that are on; also the starting point for new roles
* Zitadel, an identity provider (OIDC, SAML) with its own login, its data in the shared PostgreSQL, for the apps that
  sign in with it
* the media apps of AutoBott's servarr roles: the *arrs (sonarr, radarr, lidarr, whisparr, prowlarr) together in the
  `servarr` namespace, and transmission and jellyfin each in a namespace of its own. Their
  data stays in host directories, shared with Samba and between the apps through Unix permissions

### This is for you if:
* you run AutoBott, with its k3s role on at least one host
* you want your self-hosted apps in Kubernetes, configured from the same inventory as the rest of the server

## Usage

```bash
make prepare
source venv/bin/activate

# same inventory as AutoBott
make run INV=../inventory/main.yaml HOST=myhost TAG=role_k8s_samplecontent
```

Try it on AutoBott's k3s vagrant VM (needs the autobott repo next to this one):

```bash
make vagrant-up            # start the VM
make vagrant-provision     # install k3s on it with AutoBott
make vagrant-run           # deploy the apps enabled in inventory/host_vars/
```

Then open http://k3s.localhost:8083/, the front page with links to the apps. `make help` lists every command.

## Documentation

Start with [docs/deploy-model.md](docs/deploy-model.md) (deploy model, what the cluster must
provide) and
[AGENTS.md](AGENTS.md) (conventions, adding a role). For AutoBott and its k3s role check the
[documentation](https://ansible-autobott.github.io/docs/).
