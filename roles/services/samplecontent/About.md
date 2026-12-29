# Sample Content Role — Architecture & Decisions

## Overview

The cluster's front page, in its own namespace (`k8s_samplecontent.namespace`, default `samplecontent`): nginx
(`nginx-unprivileged`) serving a static page from a ConfigMap. The page shows how it was deployed and, with
`show_services`, links to the apps of the services list. It is also the smallest app role of the repo, the starting
point for new ones: copy it without its service list (`show_services`, `https_port`, the input
`k8s_samplecontent_links` and the task that lists the apps).

## Decisions

- **Its namespace is its own setting:** `namespace` (default `samplecontent`). The namespace must exist before the role
  runs: `provisioning/namespaces` makes it from the page's service in `k8s_provision.services` (write the same namespace
  there: nothing checks that they agree), or an admin makes it by hand with the labels the deploy-ready helper asks
  for (`roles/foundation/_helpers/k8s_deploy_ready`). The helper checks it, claims it for this role (label
  `autobott-k8s/owner=samplecontent`). To remove the page, turn the role off and set
  `state: absent` on its service: a role left on fails on its missing namespace.
- **The template for new app roles:** `tasks/main.yaml` shows the shape every app role keeps: merge the config,
  `k8s_deploy_ready`, then (for an app with host directories, in a comment here; see `roles/services/jellyfin`)
  `k8s_volumes`, then the deploy block, as root with `k8s_admin_access`.
- **No Ingress here:** its address is its own service in `k8s_provision.services` (`roles/foundation/_helpers/k8s_services`), named
  `samplecontent`, with its `namespace` (`samplecontent`), `link: false` (it doesn't list itself) and, as a rule, the
  bare domain of the apps as its host:
  on the vagrant VM `http://k3s.localhost:8083/`, which redirects to `https://k3s.localhost:8446/`. With `hosts: []`
  it is the catch-all instead: no host and the lowest priority, so it answers every request no other Ingress
  matches.
- **No login:** the front page is not behind Authelia unless its service says `authelia: true`, and with
  `show_services` the list of apps is public too. On a public host where the names of the apps should stay private,
  set `show_services: false`. An Authelia rule on `*.<domain>` doesn't cover the bare domain anyway.
- **NetworkPolicy:** only the ingress controller reaches the page.
- **A new page rolls the pod:** the Deployment carries a checksum of the page, so a changed list shows at once.

## Services

- **An input, passed by the playbook:** the role lists the links of `k8s_samplecontent_links`, each
  `{title, host, path, sso}`: one link per entry, to `https://<host>[:<https_port>]<path>`, named by its `title`,
  marked "Authelia login" when `sso` is true. It never reads another role's settings: the playbook passes it
  `provisioning/databases`'s list, `k8s_provision_links` (`autobott-k8s.yaml`: `vars:` on the role's entry). The playbook
  is the one place that wires roles together.
- **Computed from the inventory, not from the cluster:** `k8s_provision_links` (`roles/foundation/_helpers/k8s_services/vars/main.yaml`)
  holds the services of `k8s_provision.services` that are present, enabled, have a host and `link: true`, each with
  its `title` (default: the name, capitalized), first host and `link_path`, and `sso` from `authelia`. A role var of
  `provisioning`, computed when it is read, so the list doesn't depend on the order of the roles in the play, or
  on which of them run: `-t role_k8s_samplecontent` alone lists them all. Without `run_role_k8s_provision` the list is
  empty. The catch-all service (`hosts: []`) has no host: not listed. Reading the Ingresses from the cluster instead
  would need the page after `provisioning/routes`, which fails on a fresh cluster while an app's Service doesn't exist yet.
- **A new app is listed by its service:** nothing to add here; `link: false` keeps it off the page.
- **The page reads the services, not the apps' switches:** a service whose app role is off still gets its namespace,
  but `provisioning/routes` then fails on its missing Service. When you turn an app off, set
  `enabled: false` on its service (its link goes too), or `state: absent` to remove the app.
- **The list is the inventory's, as of this role's last run:** it shows the services, whether or not their apps'
  deployments went through. After adding a service and deploying its app alone (`-t role_k8s_<app>`), run this role
  too (a full run, or `-t role_k8s_samplecontent`).
- **Links over HTTPS:** `https://<host>[:<https_port>]<link_path>`, for every app: the apps behind Authelia only work
  over HTTPS, the others work over it too. `https_port` is the port browsers reach Traefik's HTTPS on: by default
  the cluster setting `k8s.ingress.https_port` (443 unless set, then left out of the links; 8446 on the vagrant VM).
  Transmission links its web UI and Zitadel its console through their services' `link_path`.

## Configuration Reference

| Setting (`k8s_samplecontent.*`) | Default | Purpose |
|---------------------------------|---------|---------|
| `namespace` | `samplecontent` | the namespace it deploys into (made by `provisioning/namespaces` or by hand) |
| `nginx_version` | `1.30.5-alpine` | image tag |
| `show_services` | `true` | list the apps of `k8s_samplecontent_links`, with links |
| `https_port` | `k8s.ingress.https_port` (`443`) | port of the links |

| Input (set by the playbook) | Default | Purpose |
|-----------------------------|---------|---------|
| `k8s_samplecontent_links` | `[]` | the links, `{title, host, path, sso}` each; the playbook passes `k8s_provision_links` |

Removing the page: turn the role off and set `state: absent` on its service in `k8s_provision.services`, named
`samplecontent` (`roles/foundation/_helpers/k8s_services/defaults/main.yaml`): the namespace goes.
