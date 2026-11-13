# Sample Content Role — Architecture & Decisions

## Overview

The cluster's front page, in the `samplecontent` namespace: nginx (`nginx-unprivileged`) serving a static page from a
ConfigMap, on the cluster domain itself (`k8s.domain`). The page shows how it was deployed and, with
`show_services`, links to the apps of the other roles. It is also the smallest app role of the repo, the starting point
for new ones: copy it without its service list (`show_services`, `https_port` and the task that lists the apps).

## Decisions

- **On the domain itself:** the apps answer under the domain (`<app>.<domain>`), the front page on it: on the vagrant VM
  `http://k3s.localhost:8083/`, which redirects to `https://k3s.localhost:8446/`. An empty `ingress.host` makes it the
  catch-all instead: no host and the lowest priority, so it answers every request no other Ingress matches.
- **No login:** the front page never sits behind Authelia (its Ingress has no Middleware), and with `show_services` the
  list of apps is public too. On a public host where the names of the apps should stay private, set
  `show_services: false`. Authelia's default rule (`*.<domain>`) doesn't cover the domain itself anyway.
- **NetworkPolicy:** only the ingress controller reaches the page.
- **A new page rolls the pod:** the Deployment carries a checksum of the page, so a changed list shows at once.

## Services

- **Read from the inventory, not from the cluster:** a task of `tasks/main.yaml` lists every app whose role is on
  (`run_role_k8s_<role>`) and present (the role's `state`, and each *arr's own `state` in servarr), with its host
  (`ingress.host`, `apps.<app>.host` in servarr). It merges each role's settings the way the role does
  (`k8s_<role>_defaults` + `k8s_<role>`), so the list doesn't depend on the order of the roles in the play, or on
  which of them run: `-t role_k8s_samplecontent` alone lists them all.
- **A new app role is not listed by itself:** add its app to that task.
- **The list is the inventory's, as of this role's last run:** it shows the apps that are on, whether or not their
  deployment went through. After enabling an app and deploying its role alone (`-t role_k8s_<app>`), run this role too
  (a full run, or `-t role_k8s_samplecontent`).
- **Links over HTTPS:** `https://<host>[:<https_port>]/`, for every app: the apps behind Authelia only work over
  HTTPS, the others work over it too. `https_port` is the port browsers reach Traefik's HTTPS on: by default
  the cluster setting `k8s.ingress.https_port` (443 unless set, then left out of the links; 8446 on the vagrant VM). Transmission links
  its web UI (`/transmission/web/`), Zitadel its console (`/ui/console/`), Authelia its portal (each cookie's
  `authelia_url`, as given).
- **"Authelia login"** marks the apps that ask for the Authelia login first: the *arrs always, transmission, stash and
  xbvr with `sso: true`.

## Configuration Reference

| Setting (`k8s_samplecontent.*`) | Default | Purpose |
|---------------------------------|---------|---------|
| `state` | `present` | `absent` deletes the namespace |
| `namespace`, `nginx_version` | `samplecontent`, `1.30.5-alpine` | namespace, image tag |
| `show_services` | `true` | list the apps of the other roles, with links |
| `https_port` | `k8s.ingress.https_port` (`443`) | port of the links |
| `ingress.host` | `<k8s.domain>` | empty: the catch-all |
