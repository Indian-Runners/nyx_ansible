# nyx_ansible

Ansible description of a NYX instance: it prepares a bare Ubuntu host, lays out
`/data/nyx`, renders every configuration file, brings the Docker Compose stack up
and seeds the applications (Elasticsearch indices, the first administrator, the
configuration bundle, the PostgreSQL databases).

One playbook, one parameter file, nothing hand-edited on the host.

```
inventory/         per-environment inventory (prod, staging, dev)
group_vars/all.yml every knob — including nyx_images, the only place a version is stated
group_vars/vault.yml.example  the secrets contract (encrypt with ansible-vault)
host_vars/energy.yml          what differs on the production instance
playbooks/site.yml   full bring-up (host → layout → TLS → secrets → compose → apps → verify)
playbooks/deploy.yml image bumps + config changes, recreates only what changed
playbooks/verify.yml read-only checks
roles/host            docker CE + compose plugin, sysctl, swap, UFW, timezone
roles/nyx_layout      the /data/nyx tree (logs, camels, jasper, notebooks, grafana …)
roles/tls             Let's Encrypt (certbot) | self-signed | none
roles/nyx_secrets     passwords generated once on the host (0600) or taken from the vault
roles/nyx_compose     templates compose + env files + nginx + Prometheus + Grafana provisioning, runs docker compose
roles/nyx_apps        ES health, ILM bootstrap, core indices, admin account, config bundle, PostgreSQL
roles/nyx_verify      assertions: services running, cluster not red, HTTPS 200, API version
tests/render-compose.yml  renders everything with docker compose config -q (no daemon, no root)
docs/configuration.md     step-by-step guide to prepare inventory, secrets, TLS, modules and validation
docs/aws-deployment.md    copy-paste AWS CLI + Ansible commands, step by step
```

## Quick start

See [docs/aws-deployment.md](docs/aws-deployment.md) for a copy-paste,
step-by-step AWS deployment (create the EC2 instance, deploy, verify, update,
delete). See [docs/configuration.md](docs/configuration.md) for the full
configuration procedure (variable precedence, local inventory, TLS, modules,
secrets, checks, and post-deploy operations).

```bash
pip install ansible-core              # or your distribution's ansible
ansible-galaxy collection install -r requirements.yml

# 1. describe the instance in a local, gitignored inventory
cp inventory/prod.yml inventory/prod.local.yml
$EDITOR inventory/prod.local.yml      # host, domain, TLS, ES sizing, modules

# 2. optional operator secrets (skip if all secrets can be generated on host)
cp group_vars/vault.yml.example group_vars/vault.yml
$EDITOR group_vars/vault.yml          # fill only the keys you need
ansible-vault encrypt group_vars/vault.yml

# 3. validate, rehearse, then run
ansible-inventory -i inventory/prod.local.yml --graph
ansible-playbook playbooks/site.yml -i inventory/prod.local.yml --syntax-check
ansible-playbook tests/render-compose.yml
ansible-playbook playbooks/site.yml -i inventory/prod.local.yml --check --diff
ansible-playbook playbooks/site.yml -i inventory/prod.local.yml
# add --ask-vault-pass to the last two commands when group_vars/vault.yml exists
```

Tags select a slice of the run:

| Tag | Does |
| --- | --- |
| `host` | packages, docker, sysctl, swap, UFW, timezone |
| `layout` | the `/data/nyx` directory tree |
| `tls` | certificate provisioning |
| `secrets` | resolves/generates credentials (always runs) |
| `config` | renders every file, no container change |
| `containers` | `docker compose up -d` (recreates only what changed) |
| `apps` | ES indices, admin account, bundle import, PostgreSQL |
| `verify` | assertions — `ansible-playbook playbooks/verify.yml` |

## Parameters (group_vars/all.yml)

| Variable | Default | Effect |
| --- | --- | --- |
| `nyx_domain` | `nyx.example.org` | certificate + URLs (`OUTPUT_URL`, `DATA_SOURCE_API`) |
| `nyx_base_dir` | `/data/nyx` | everything the containers bind-mount lives under it |
| `nyx_timezone` | `Europe/Paris` | `TZ` of every service |
| `nyx_stack_project` | `nyx` | compose project name (container prefixes) |
| `nyx_manage_ufw`, `nyx_ufw_extra_ports` | `true`, `[]` | UFW allows SSH, 80 and `nyx_https_port`; add extra ports here |
| `nyx_manage_swap`, `nyx_swap_size_mb` | `true`, host RAM (`ansible_memtotal_mb`) | swap file management; swap defaults to the same size as memory, override with a MiB value if needed |
| `nyx_modules.*` | see file | `false` removes the module's services from the compose file |
| `nyx_es_nodes` | 1 master + 3 data | names, roles, heap, memory limit, one data dir each |
| `nyx_images.*` | see file | image tag per service — the single source of truth |
| `nyx_pull_images` | `true` | `pull: always` vs `missing` |
| `nyx_remove_orphans` | `true` | a module switched off has its containers removed |
| `nyx_tls_mode` | `letsencrypt` | `letsencrypt` / `selfsigned` / `none` |
| `nyx_tls_archive_dir`, `nyx_tls_cert_file`, `nyx_tls_key_file` | certbot paths | nginx mounts the archive dir as `/certs` (certbot numbers the files: `fullchain4.pem`…) |
| `nyx_amqc_bind_ip` | `127.0.0.1` | host address the STOMP port 61613 binds to (e.g. a Tailscale address on prod) |
| `nyx_env.*` | see file | non-secret service environment |
| `nyx_admin` | `admin` / `admin@example.org` | first `nyx_user` document created |
| `nyx_config_bundle` | `""` | controller path of a `nyx-config-bundle` JSON to import through `POST /api/v1/config/import?apply=1` |
| `nyx_pg_databases` | `[]` | extra databases created in PostgreSQL |
| `nyx_verify_required_services` | core 7 | asserted running at the end |

### Modules

Mandatory: Elasticsearch, Redis, ActiveMQ, PostgreSQL, nginx and the NYX core
(`nyx_restapi`, `nyx_rest_helper`, `nyx_ui_v3`, `nyx_lambda_1`, `nyx_ws_server`,
`nyx_reportrunner_1`, `nyx_scheduler`, `camelworker1`, `ilm_bootstrap`).
Toggleable: `kibana`, `kibananyx`, `grafana` (with `grafananyx` + `grafana_db_syncer`),
`nodered`, `kaoto` (+ `kaoto_files`), `cerebro`, `jupylab`, `logs`, `controls`,
`prometheus` (with `cadvisor`, `node-exporter`, `elasticsearch_exporter`,
`alertmanager`), `monitor_docker`, `jasper`, `converter`,
`ssh_attacks`, `redis_commander`.

The base install ships a single Camel worker (`camelworker1`, YAML routes under
`camels/camelworker1/routes/`). When `kaoto` is enabled, the seeded console
includes the **Kaoto** external app and a dedicated **Camel** menu with the
**Camel routes** controller screen, whose per-route Kaoto link opens the
worker's `camelworker1.camel.yaml`. The
Node-RED flow collects the worker's `ROUTE_STATUS` publications into
`nyx_route_info-*` for that screen.

A disabled module disappears from `docker-compose.yml`; with
`nyx_remove_orphans: true` its containers are removed. The nginx configuration is
the production file in full — a disabled module's `location` still exists and
answers 502. Gating the `location` blocks per module is the next step.

## Secrets

Never in git. `nyx_secrets` resolves each credential as:

1. `vault_<name>` from the ansible-vault encrypted `group_vars/vault.yml` (if non-empty);
2. otherwise the host store `{{ nyx_base_dir }}/.nyx-secrets.yml` (root, 0600);
3. for `amqc_password`, `pg_password`, `jupyter_token` and `admin_password` a
   random value is generated on first run and then reused **forever** — rotating
   one locks the services out of that credential, the store and
   PostgreSQL/ActiveMQ data keep the old one (the admin password is stored hashed
   in Elasticsearch once applied);
4. the operator-supplied keys (`smtp_password`, `grafana_api_key`,
   S3 keys, OAuth client secrets) default to empty.

The environment files are written 0600 and every task touching a secret runs
with `no_log: true`. Values are never printed — the role only reports which
names it resolved.

## What `nyx_apps` does

1. Waits for `_cluster/health` to answer green or yellow.
2. Runs the `ilm_bootstrap` one-shot (ILM policy for `nyx_apicalls-*` and `nyx_authfail-*`).
3. Creates the missing core indices (`nyx_user`, `nyx_app`, `nyx_indice`,
   `nyx_privilege`, `nyx_filter`, `nyx_translation`, `nyx_datasource`, `nyx_config`),
   seeds the default admin menus/privileges, translations and examples from
   `roles/nyx_apps/files/seed/nyx_default_config.json` (only when a document is
   missing), aligns the Logs/Lambdas menus, seeds the UI stylesheet in
   `nyx_config/_doc/nyx_css` from `roles/nyx_apps/files/nyx_css.css`, and imports
   the example Docker stats Kibana dashboard from
   `roles/nyx_apps/files/kibana/nyx-docker-stats.ndjson` when `kibana` is enabled,
   and seeds the PostgreSQL demo schema/data from
   `roles/nyx_apps/files/postgres/demo_schema.sql`.
4. Creates the first administrator with the generated `admin_password` from
   `nyx_secrets` (`mustResetPassword: true`): the first login with that password
   forces the owner to choose a new one. Retrieve it on the host with
   `sudo grep '^admin_password:' /data/nyx/.nyx-secrets.yml`.
5. When `nyx_config_bundle` is set: mints a one-off admin session in Redis
   (`nyx_tok_<token>`, 10 min), plans the import (dry run), applies it with
   `?apply=1`, then deletes the key. The bundle is the promotable design export
   (`GET /api/v1/config/export` or `nyx_rest/tools/nyx_config.py`); `nyx_user` is
   never portable, which is why step 4 exists.
6. Waits for PostgreSQL and creates `nyx_pg_databases`.

Requests run from a `curlimages/curl` container attached to the compose network,
so nothing is published on the host.

## Verifying without the cluster

```bash
ansible-playbook tests/render-compose.yml
```

renders the compose file, all 16 environment files, nginx, Prometheus and Grafana
provisioning with representative values and validates the result with
`docker compose config -q`. It needs docker CLI but no daemon and no root, and
runs in CI beside `ansible-lint`.

## Limitations / next steps

- **Adopting the existing production host (`energy`) is not a `site.yml` run.**
  Production currently runs the compose project `docker-compose` from
  `/data/nyx`, hand-bumped and ahead of this repository. Start with
  `playbooks/deploy.yml --check --diff`, adopt one service at a time, and note
  that `nyx_stack_project` differs (`docker-compose` there).
- The nginx configuration is not gated per module (see *Modules*).
- Grafana dashboards (`nyx-platform`, `node-exporter-full`) are provisioned
  from `roles/nyx_compose/files/grafana-dashboards/` via the file provider;
  `grafana_db_syncer` mirrors the database into grafananyx for the read-only
  default apps (up to one minute delay).
- `ssh_attacks` needs values that only an operator has (the
  `ssh-attacks/geolite2` GeoIP databases).
- `jupylab` pulls the published `snuids/jupyterlab:v1.1.0`; the production instance still
  runs the older locally built `jupyter-lab-image` until its compose is switched.
