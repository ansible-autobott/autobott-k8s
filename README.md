# AutoBott K8s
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
* deployments as an unprivileged user with a short-lived token that is admin in the app namespaces only:
  never with the cluster admin key
* dry runs with the diff of every changed resource (`--check --diff`)
* one list of the services in the inventory (the `base/k8s_provision` role), like AutoBott's vhosts: per service its
  namespace, its addresses (one Ingress per service), and a login and database of its own on the shared PostgreSQL
  where it asks for one. The app roles only install the apps, each into the namespace of its own setting, which they
  check first; `state: absent` on a service, with its app role off, removes its app
* single sign-on: one Authelia per cluster in front of the protected apps, through a Traefik forwardAuth
  Middleware that a service of that list asks for. One login opens them all; an app without a login of its own is not
  routed outside it
* cert-manager, for the roles that build on it
* a shared PostgreSQL, run by the CloudNativePG operator: one server for every app that keeps its data in
  PostgreSQL, each app with a login and a database of its own, from its service in that list
* a front page on the cluster's domain (the `samplecontent` role), with links to the apps that are on; also the starting point for new roles
* Zitadel, an identity provider (OIDC, SAML) with its own login, its data in the shared PostgreSQL, for the apps that
  sign in with it
* the media apps of AutoBott's servarr roles: the *arrs (sonarr, radarr, lidarr, whisparr, prowlarr) together in the
  `servarr` namespace, and transmission, jellyfin, kavita, stash, xbvr and romm each in a namespace of its own. Their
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

Start with [roles/base/enroll/About.md](roles/base/enroll/About.md) (deploy model, what the cluster must
provide) and
[AGENTS.md](AGENTS.md) (conventions, adding a role). For AutoBott and its k3s role check the
[documentation](https://ansible-autobott.github.io/docs/).
