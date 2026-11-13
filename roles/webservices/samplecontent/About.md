# Sample Content Role — Architecture & Decisions

## Overview

The cluster's front page, in the `samplecontent` namespace: nginx (`nginx-unprivileged`) serving a static page from a
ConfigMap. The page shows how it was deployed and, with `show_services`, links to the apps of the vhosts list. It is
also the smallest app role of the repo, the starting point for new ones: copy it without its service list
(`show_services`, `https_port` and the task that lists the apps).

## Decisions

- **No Ingress here:** its address is its own entry in `k8s_vhosts.entries` (`roles/web-base/vhosts`), with
  `namespace: samplecontent`, `link: false` (it doesn't list itself) and, as a rule, the bare domain of the apps as its host:
  on the vagrant VM `http://k3s.localhost:8083/`, which redirects to `https://k3s.localhost:8446/`. With `hosts: []`
  it is the catch-all instead: no host and the lowest priority, so it answers every request no other Ingress
  matches.
- **No login:** the front page is not behind Authelia unless its entry says `authelia: true`, and with
  `show_services` the list of apps is public too. On a public host where the names of the apps should stay private,
  set `show_services: false`. An Authelia rule on `*.<domain>` doesn't cover the bare domain anyway.
- **NetworkPolicy:** only the ingress controller reaches the page.
- **A new page rolls the pod:** the Deployment carries a checksum of the page, so a changed list shows at once.

## Services

- **Read from the inventory, not from the cluster:** a task of `tasks/main.yaml` lists the entries of the vhosts list
  (`k8s_vhosts.entries`, see `roles/web-base/vhosts`) that are enabled, have a host and `link: true`: one link per
  entry, to its first host and its `link_path`, named by its `title`, marked "Authelia login" when `authelia: true`.
  It merges the list with vhosts' defaults the way vhosts does and fills in each entry with vhosts' entry defaults
  (`k8s_vhosts_entry_defaults`; the title is the name, capitalized), so the list doesn't depend on the order of the
  roles in the play, or on which of them run: `-t role_k8s_samplecontent` alone lists them all. Without
  `run_role_k8s_vhosts` the list is empty. The catch-all entry (`hosts: []`) has no host: not listed.
- **A new app is listed by its vhosts entry:** nothing to add here; `link: false` keeps it off the page.
- **Every enabled entry is linked, also when its app is off:** the page reads the entries, not the apps' switches.
  vhosts skips an entry whose app has no namespace, but its link stays on the page and leads nowhere. When you turn
  an app off, set `enabled: false` on its entry or take the entry out.
- **The list is the inventory's, as of this role's last run:** it shows the entries, whether or not their apps'
  deployments went through. After adding an entry and deploying its app alone (`-t role_k8s_<app>`), run this role
  too (a full run, or `-t role_k8s_samplecontent`).
- **Links over HTTPS:** `https://<host>[:<https_port>]<link_path>`, for every app: the apps behind Authelia only work
  over HTTPS, the others work over it too. `https_port` is the port browsers reach Traefik's HTTPS on: by default
  the cluster setting `k8s.ingress.https_port` (443 unless set, then left out of the links; 8446 on the vagrant VM).
  Transmission links its web UI and Zitadel its console through their entries' `link_path`.

## Configuration Reference

| Setting (`k8s_samplecontent.*`) | Default | Purpose |
|---------------------------------|---------|---------|
| `state` | `present` | `absent` deletes the namespace |
| `namespace`, `nginx_version` | `samplecontent`, `1.30.5-alpine` | namespace, image tag |
| `show_services` | `true` | list the apps of the vhosts entries, with links |
| `https_port` | `k8s.ingress.https_port` (`443`) | port of the links |
