# nyx_ansible

**Reproducible Ansible installer and lifecycle manager for the NYX platform.**

`nyx_ansible` turns a bare Ubuntu host into a complete, seeded NYX installation:
it prepares the operating system, installs Docker, lays out `/data/nyx`, renders
every configuration file, brings up the Docker Compose stack and seeds the
applications. One playbook, one parameter file, nothing hand-edited on the host.

The repository is part of the [Indian-Runners](https://github.com/Indian-Runners)
NYX project.

## Highlights

- **Complete host bring-up** in one playbook: Docker Engine and Compose plugin,
  sysctl settings, swap, UFW, timezone and TLS certificates.
- **Idempotent configuration rendering**: Compose file, service environment
  files, nginx, Prometheus, Grafana provisioning, Node-RED flows and Camel
  worker configuration are generated from Jinja2 templates.
- **Modular stack**: enable or disable optional services from a single YAML map.
- **Applications seeded automatically**: Elasticsearch index templates and core
  indices, default menus and applications, administrator account, reports,
  notebooks, Kafka/Node-RED/Camel integration and PostgreSQL demo data.
- **Secrets kept out of Git**: ansible-vault overrides or random secrets
  generated once on the host in a root-only `0600` store.
- **Safe upgrades**: index mappings are checked against the templates and
  mismatched indices are rebuilt with their documents preserved.
- **Validated on fresh hosts**: full deployments tested on Ubuntu 24.04 EC2
  instances; render validation runs without Docker daemon or root.
- **Step-by-step AWS guide**: copy-paste commands to create, deploy, verify,
  update and destroy an EC2 test instance.

## Deployment flow

```text
host -> nyx_layout -> tls -> nyx_secrets -> nyx_compose -> nyx_apps -> nyx_verify
```

1. **`host`** installs packages, Docker, kernel parameters, swap, UFW and timezone.
2. **`nyx_layout`** creates the `/data/nyx` directory tree.
3. **`tls`** provisions Let's Encrypt, self-signed or no certificates.
4. **`nyx_secrets`** resolves vault values or generates host secrets.
5. **`nyx_compose`** starts Elasticsearch first, installs index templates, then
   renders and starts the full Compose stack.
6. **`nyx_apps`** creates indices, seeds applications and data, and initializes
   the administrator account.
7. **`nyx_verify`** checks running services, cluster health, HTTPS and API.

## What gets deployed

| Layer | Components |
| --- | --- |
| Edge | OpenResty nginx reverse proxy with TLS termination |
| Data | Elasticsearch 9 cluster, PostgreSQL, Redis, ActiveMQ AMQC |
| NYX core | `nyx_restapi`, `nyx_rest_helper`, `nyx_ui_v3`, `nyx_lambda_1`, `nyx_ws_server`, `nyx_reportrunner_1`, `nyx_scheduler`, `camelworker1`, `ilm_bootstrap` |
| Applications | Kibana, KibanaNYX, Grafana, GrafanaNYX, Cerebro, JupyterLab, Node-RED, Kaoto + `kaoto_files`, Redis Commander, Jasper report creator, Gotenberg converter |
| Monitoring | Prometheus, cAdvisor, node-exporter, Elasticsearch exporter, Alertmanager, `monitor_docker` |
| Console defaults | Admin/configuration screens, Camel routes table and Camel monitor screens with Kaoto links, AMQC and Jupyter apps, Demo menu (Map Demo with its Kibana 3D globe dashboard, LandingPage, Postgres, Calls), Logs, Docker, Activity, Lambdas, Monitoring and example reports |

## Requirements

**Controller**

- Python 3 and `ansible-core` (a virtual environment is recommended)
- Collections listed in [`requirements.yml`](requirements.yml)
- An SSH key that can log in with `sudo` on the target host
- Docker CLI only for `tests/render-compose.yml` (no daemon or root required)

**Target host**

- Fresh Ubuntu 24.04 LTS server with SSH access
- Open TCP ports 22, 80 and 443 in the cloud Security Group
- Internet access to apt repositories and container registries
- A single-node Elasticsearch profile is available for small hosts (tested on
  8 GB/60 GB and 16 GB/60 GB EC2 instances). The default topology expects four
  Elasticsearch nodes with 6 GiB memory limits each; the 16 GB profile in the
  AWS guide uses a single node.

## Quick start

For a complete AWS walkthrough (EC2 creation, inventory, deployment,
verification, admin password, update and cleanup), read
[`docs/aws-deployment.md`](docs/aws-deployment.md). For every configuration
variable, TLS, secrets and local inventory options, read
[`docs/configuration.md`](docs/configuration.md).

```bash
python3 -m venv .venv
source .venv/bin/activate
pip install 'ansible-core>=2.17,<2.20'
ansible-galaxy collection install -r requirements.yml

# 1. Describe the instance in a local, gitignored inventory
cp inventory/prod.yml inventory/prod.local.yml
$EDITOR inventory/prod.local.yml      # host, domain, TLS, ES sizing, modules

# 2. Optional operator secrets (skip if all secrets can be generated on host)
cp group_vars/vault.yml.example group_vars/vault.yml
$EDITOR group_vars/vault.yml          # fill only the keys you need
ansible-vault encrypt group_vars/vault.yml

# 3. Validate, rehearse, then run
ansible-inventory -i inventory/prod.local.yml --graph
ansible-playbook playbooks/site.yml -i inventory/prod.local.yml --syntax-check
ansible-playbook tests/render-compose.yml
ansible-playbook playbooks/site.yml -i inventory/prod.local.yml --check --diff
ansible-playbook playbooks/site.yml -i inventory/prod.local.yml
# add --ask-vault-pass to the last two commands when group_vars/vault.yml exists
```

After deployment, retrieve the generated administrator password on the host:

```bash
ssh ubuntu@<host> "sudo grep '^admin_password:' /data/nyx/.nyx-secrets.yml"
```

## Repository layout

```text
inventory/                     Example inventories (prod, staging, dev)
group_vars/all.yml             Default parameters and image tags (single source of truth)
group_vars/vault.yml.example   Secrets contract (copy to vault.yml and encrypt)
host_vars/energy.yml           Example host-specific overrides
playbooks/site.yml             Full bring-up from bare host to verified stack
playbooks/deploy.yml           Re-apply configuration and image versions
playbooks/verify.yml           Read-only verification of a running stack
roles/host/                    Docker CE, Compose plugin, sysctl, swap, UFW, timezone
roles/nyx_layout/              /data/nyx directory tree
roles/tls/                     Let's Encrypt, self-signed or none
roles/nyx_secrets/             Vault lookup, host secret generation and storage
roles/nyx_compose/             Templates Compose, env files, nginx, Prometheus, Grafana, Node-RED
roles/nyx_apps/                Index templates, seeding, admin account, config bundle, PostgreSQL
roles/nyx_verify/              Running-service and endpoint assertions
tests/render-compose.yml       Render all templates and validate with docker compose config
docs/configuration.md          Detailed configuration reference
docs/aws-deployment.md         Step-by-step AWS CLI and Ansible commands
```

## Roles

| Role | Responsibility |
| --- | --- |
| `host` | Installs base packages and Docker Engine + Compose plugin, configures timezone, sysctl (`vm.max_map_count`, etc.), memory-sized swap and UFW |
| `nyx_layout` | Creates the `/data/nyx` tree for compose, config, logs, reports, notebooks, Grafana, Camel and Elasticsearch data; cleans retired directories |
| `tls` | Obtains or generates certificates according to `nyx_tls_mode` |
| `nyx_secrets` | Resolves `vault_*` variables or generates and persists secrets on the host (`0600`) |
| `nyx_compose` | Renders every configuration file, starts Elasticsearch first to install index templates, then reconciles the Docker Compose stack |
| `nyx_apps` | Applies index templates, detects/rebuilds mismatched mappings, seeds indices/menus/apps/examples, administrator, configuration bundle and PostgreSQL demo data |
| `nyx_verify` | Asserts mandatory services are running, cluster is not red, HTTPS and API respond |

## Playbooks and tags

| Playbook | Purpose |
| --- | --- |
| `playbooks/site.yml` | Full provisioning: host prep, layout, TLS, secrets, compose, apps and verification |
| `playbooks/deploy.yml` | Configuration and image refresh without host preparation |
| `playbooks/verify.yml` | Read-only verification (`verify` tag) |

Tags select a slice of `site.yml`:

| Tag | Scope |
| --- | --- |
| `host` | Packages, Docker, sysctl, swap, UFW, timezone |
| `layout` | `/data/nyx` directory tree |
| `tls` | Certificate provisioning |
| `secrets` | Secret resolution/generation (always runs) |
| `config` | Render files without reconciling containers |
| `containers` | Start/recreate Compose services and reload nginx |
| `apps` | Index templates, seeding, admin account, bundle import, PostgreSQL |
| `verify` | Service and endpoint assertions |

## Configuration

All default parameters live in [`group_vars/all.yml`](group_vars/all.yml);
environment-specific values belong in a gitignored local inventory such as
`inventory/prod.local.yml`.

| Variable | Default | Effect |
| --- | --- | --- |
| `nyx_domain` | `nyx.example.org` | Certificate name and public URLs (`OUTPUT_URL`, `DATA_SOURCE_API`) |
| `nyx_base_dir` | `/data/nyx` | Root directory of all host bind mounts |
| `nyx_timezone` | `Europe/Paris` | Timezone of services and host |
| `nyx_stack_project` | `nyx` | Docker Compose project name and container prefix |
| `nyx_https_port` | `443` | Published HTTPS port |
| `nyx_manage_ufw`, `nyx_ufw_extra_ports` | `true`, `[]` | UFW allows SSH, 80 and `nyx_https_port`; add extra ports when needed |
| `nyx_manage_swap`, `nyx_swap_size_mb` | `true`, host RAM | Creates a swap file sized like memory by default; override with MiB |
| `nyx_modules.*` | see file | Enables/disables optional services in Compose |
| `nyx_es_nodes` | 1 master + 3 data | Elasticsearch node names, roles, heap and memory limits |
| `nyx_images.*` | see file | Image tags — the single source of truth for versions |
| `nyx_pull_images` | `true` | Compose pull policy `always` or `missing` |
| `nyx_remove_orphans` | `true` | Removes containers for disabled modules |
| `nyx_tls_mode` | `letsencrypt` | `letsencrypt`, `selfsigned` or `none` |
| `nyx_amqc_bind_ip` | `127.0.0.1` | Host bind address for STOMP port 61613 |
| `nyx_env.*` | see file | Non-secret service environment (SMTP, URLs, providers, limits) |
| `nyx_admin` | `admin` / `admin@example.org` | First `nyx_user` document |
| `nyx_config_bundle` | `""` | Controller path to a `nyx-config-bundle` JSON imported via `/api/v1/config/import?apply=1` |
| `nyx_pg_databases` | `[]` | Additional PostgreSQL databases |
| `nyx_verify_required_services` | core 7 | Services asserted by `nyx_verify` |

## Modules

**Mandatory:** Elasticsearch, Redis, ActiveMQ, PostgreSQL, nginx and the NYX core
(`nyx_restapi`, `nyx_rest_helper`, `nyx_ui_v3`, `nyx_lambda_1`, `nyx_ws_server`,
`nyx_reportrunner_1`, `nyx_scheduler`, `camelworker1`, `ilm_bootstrap`).

**Toggleable:** `kibana`, `kibananyx`, `grafana` (with `grafananyx` +
`grafana_db_syncer`), `nodered`, `kaoto` (+ `kaoto_files`), `cerebro`,
`jupylab`, `logs`, `prometheus` (with `cadvisor`, `node-exporter`,
`elasticsearch_exporter`, `alertmanager`), `monitor_docker`, `jasper`,
`converter`, `redis_commander`.

The base install ships a single Camel worker (`camelworker1`, YAML routes under
`camels/camelworker1/routes/`). The seeded console includes the **Kaoto**
external app and a dedicated **Camel** menu with two screens: the **Camel
routes** generic table (raw `nyx_route_info-*` documents) and the **Camel
monitor** controller screen (`controller: CamelRoutes`), whose route rows link
to `camelworker1.camel.yaml` in Kaoto. The Node-RED flow collects the worker's
`ROUTE_STATUS` publications into `nyx_route_info-*` for both screens. The
**AMQC** and **Jupyter** external apps are seeded by default too (`jupylab` is
enabled by default); a single `monitor_docker` instance monitors the host's
Docker daemon.

A disabled module disappears from `docker-compose.yml`; with
`nyx_remove_orphans: true` its containers are removed. Some legacy nginx
locations remain in the full production nginx configuration even when their
module is disabled (only Kaoto is currently gated); those paths may answer 502.

## Secrets

Secrets are never stored in Git. `nyx_secrets` resolves each credential in this
order:

1. `vault_<name>` from the ansible-vault encrypted `group_vars/vault.yml` when non-empty;
2. otherwise the root-only (`0600`) host store `{{ nyx_base_dir }}/.nyx-secrets.yml`;
3. for `amqc_password`, `pg_password`, `jupyter_token` and `admin_password`, a
   random value is generated on first run and reused forever;
4. operator-supplied keys (`smtp_password`, `grafana_smtp_password`,
   `grafana_api_key`, S3 keys, GitHub/Entra client secrets) default to empty.

The administrator password is stored hashed in Elasticsearch after it is
applied. Rotating a generated host secret therefore requires updating the
corresponding service too. Environment files are written `0600` and every task
handling a secret uses `no_log: true`.

## What `nyx_apps` does

1. Waits for Elasticsearch health (green or yellow).
2. Installs the base index templates from
   `roles/nyx_apps/files/seed/nyx_index_templates.json`.
3. Compares every template-backed index with its template
   (`roles/nyx_apps/files/index_mapping_diff.py`). Indices with missing fields,
   wrong types or outdated `ignore_above` values are rebuilt safely: documents
   are copied to a temporary index, the index is recreated from the template,
   documents are restored and the temporary index is deleted.
4. Ensures bootstrap indices exist and applies ILM policies for `nyx_apicalls-*`
   and `nyx_authfail-*`.
5. Creates missing core indices (`nyx_user`, `nyx_app`, `nyx_indice`,
   `nyx_privilege`, `nyx_filter`, `nyx_translation`, `nyx_datasource`,
   `nyx_config`), seeds default menus, privileges, translations, applications
   and demo data from `roles/nyx_apps/files/seed/nyx_default_config.json`.
6. Seeds the UI stylesheet in `nyx_config/_doc/nyx_css`, the Docker stats
   Kibana dashboard when `kibana` is enabled, the example lambda notebook,
   the AMQC external app with autologin, the Jupyter external app when
   enabled, and the PostgreSQL demo schema/data.
7. Creates the first administrator account with the generated `admin_password`;
   the first login forces a password reset.
8. When `nyx_config_bundle` is set, mints a short-lived admin session in Redis,
   plans the bundle import as a dry run, applies it with `?apply=1` and removes
   the session key.
9. Creates additional PostgreSQL databases from `nyx_pg_databases`.

All Elasticsearch/PostgreSQL API calls run from containers attached to the
Compose network, so nothing extra is published on the host.

## Verification and CI

Validate templates without a running cluster or Docker daemon:

```bash
ansible-playbook tests/render-compose.yml
```

This renders the Compose file, every environment file, nginx, Prometheus and
Grafana provisioning with representative values and validates them with
`docker compose config -q`.

Verify a running deployment:

```bash
ansible-playbook playbooks/verify.yml -i inventory/prod.local.yml
```

GitHub Actions runs `ansible-lint`, the render test, and a second render with
every optional module disabled.

## Operations

```bash
# Refresh configuration/images on an existing instance
ansible-playbook playbooks/deploy.yml -i inventory/prod.local.yml

# Re-apply the full configuration (idempotent)
ansible-playbook playbooks/site.yml -i inventory/prod.local.yml

# Retrieve the generated admin password from the host
ssh ubuntu@<host> "sudo grep '^admin_password:' /data/nyx/.nyx-secrets.yml"
```

Image versions are changed only in `nyx_images` in `group_vars/all.yml` (or an
inventory override), followed by `playbooks/deploy.yml`.

## Documentation

| Document | Contents |
| --- | --- |
| [`docs/aws-deployment.md`](docs/aws-deployment.md) | Copy-paste AWS CLI and Ansible steps: create an EC2 instance, deploy, verify, update and delete it |
| [`docs/configuration.md`](docs/configuration.md) | Variable precedence, local inventory, TLS, modules, secrets, validation and post-deploy operations |

## Notes and limitations

- **Adopting an existing host is not a `site.yml` run.** Start with
  `playbooks/deploy.yml --check --diff`, adopt one service at a time, and set
  `nyx_stack_project` to match the existing Compose project when needed.
- Grafana dashboards (`nyx-platform`, `node-exporter-full`) are provisioned from
  `roles/nyx_compose/files/grafana-dashboards/` via the file provider;
  `grafana_db_syncer` mirrors the database into `grafananyx` for the read-only
  default apps (up to one minute delay).
- `jupylab` (enabled by default) pulls `snuids/jupyterlab:v1.1.0`; ensure the
  image is available or override `nyx_images.jupylab` for your registry.
- Some legacy nginx locations are not gated per module (see *Modules*).
