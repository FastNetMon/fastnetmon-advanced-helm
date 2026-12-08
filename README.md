# FastNetMon Advanced Helm Chart

Deploy FastNetMon Advanced and its supporting services on Kubernetes (including k3s).

> **Chart status:** This chart is intended for operators who can manage Kubernetes networking, persistent storage and Secrets. Review [`values.yaml`](values.yaml) before deployment. Container versions and available options are defined by the chart.

## Release name, namespace and secrets directory

Set these shell variables before running the commands below:

```bash
export RELEASE=fnm
export NAMESPACE=fastnetmon
export SECRETS_DIR="$PWD/secrets"
```

- `RELEASE` is the **Helm release name**, not the application or chart name. Kubernetes objects and default Secret names use it as a prefix, e.g. `${RELEASE}-mongodb-auth` and `${RELEASE}-fastnetmon`.
- `NAMESPACE` is the **Kubernetes namespace** where the release and its Secrets are installed. `fastnetmon` is just an example; it does not need to match the release name.
- `SECRETS_DIR` is the directory for locally generated passwords. Using an absolute path keeps the Secret creation commands valid even after changing directories.

Run these `export` commands in the terminal session **before copying any of the commands below**. When using another shell/session, set them again. A local chart checkout is **not** required when installing from GHCR.

Choose the chart source (the default is the published OCI chart):

```bash
export CHART=oci://ghcr.io/fastnetmon/charts/fastnetmon-advanced
```

To install from a local checkout instead, run `cd` into the chart repository and set `export CHART=.`. The OCI address will work once the first public chart release is published.

## Components

**Enabled by default:** FastNetMon Advanced, MongoDB, ClickHouse, and FastNetMon Web API v2 (LiveView). With the default `values.yaml`, the initial installation deploys this core stack; no additional `--set` flags are required.

| Component                         | Default     | Purpose / notes                                                                                              |
| --------------------------------- | ----------- | ------------------------------------------------------------------------------------------------------------ |
| **FastNetMon Advanced**           | **Enabled** | Traffic collection, detection and mitigation. FastNetMon-related containers share `Chart.yaml` `appVersion`. |
| **MongoDB**                       | **Enabled** | Default persistent configuration and metadata database; required for LiveView.                               |
| **ClickHouse**                    | **Enabled** | Persistent metrics and traffic data.                                                                         |
| **FastNetMon Web API / LiveView** | **Enabled** | Web interface in a separate Pod; uses FastNetMon gRPC and shared configuration.                              |
| FerretDB                          | Disabled    | Optional MongoDB alternative; **LiveView is not supported** with FerretDB.                                   |
| TrafficDB                         | Disabled    | Traffic-data service over UDP/8100; enable when needed for its data/graphs.                                  |
| GoBGP                             | Disabled    | BGP mitigation; internal gRPC TCP/50051, external BGP TCP/179 as configured.                                 |
| Grafana                           | Disabled    | ClickHouse dashboards with persistent data and optional provisioning.                                        |

The enabled state of optional components is controlled by `values.yaml`; review the file for your chart revision before installing.  

## Prerequisites

- Working Kubernetes cluster with `kubectl` and Helm 4 access (tested during development on single-node k3s).
- A default `StorageClass` or explicit storage classes in `values.yaml`. The example installation uses persistent volumes for databases, Grafana and FastNetMon.
- Network access to required container image registries; if behind a proxy, configure the proxy Secret as described below.
- FastNetMon Advanced license and outbound connectivity to the licensing service as required for your installation.
- Routes/firewall rules that allow collectors to receive traffic. Kubernetes `NodePort` and GoBGP `hostPort` exposure are configurable; verify actual settings in `values.yaml`.

**Storage note:** `ReadWriteOnce` PVCs can be shared by multiple Pods on the *same node*, but this is not a portable multi-node architecture. The shared FastNetMon configuration PVC is mounted by FastNetMon and components that read its generated configuration (such as GoBGP and Web API). For multi-node deployments, use a suitable shared storage design and explicit scheduling constraints. This chart's original deployment target is single-node k3s.

## MongoDB image selection and upgrades

Starting with chart version **0.2.0**, Percona Server for MongoDB 8.3 is used by default instead of the Docker Official MongoDB image.

Both images use MongoDB-compatible interfaces, but they are different distributions with different container users and file ownership requirements.

**Existing installations should not switch MongoDB distributions automatically during a Helm upgrade.** Back up the database and review the selected image before upgrading.

### Keep the Docker Official MongoDB image

For installations originally deployed with the Docker Official MongoDB image, we recommend keeping that image explicitly configured during upgrades:

```bash
helm upgrade "$RELEASE" "$CHART" -n "$NAMESPACE" \
  --set mongodb.image.repository=mongo \
  --set mongodb.image.tag=8.3 \
  --set mongodb.podSecurityContext.fsGroup=999
```

Adjust the image tag to match your currently installed MongoDB version. Do not downgrade the database version.

For persistent configuration, these overrides can also be placed in a custom Helm values file.

### Migrating an existing MongoDB installation to Percona

Changing the container image does not migrate or convert database files. While an in-place transition may work for compatible database versions, it should be treated as a database migration rather than a routine Helm upgrade.

The Docker Official MongoDB image typically stores database files owned by UID `999`, while the Percona image runs MongoDB as UID `1001`.

The chart provides the following settings:

```yaml
mongodb:
  podSecurityContext:
    fsGroup: 1001
    fsGroupChangePolicy: OnRootMismatch

  volumePermissions:
    enabled: false
    image: busybox:1.37
    uid: 1001
    gid: 1001
```

`fsGroup` provides group-based volume access, but does not change file ownership UID. Existing MongoDB data files may still require an ownership change.

For a planned migration:

1. Back up the MongoDB database and verify that the source and target versions are compatible.
2. Enable `mongodb.volumePermissions.enabled=true` for the migration.
3. Upgrade the release using the Percona image.
4. Verify MongoDB readiness, authentication, existing data and FastNetMon connectivity.
5. Disable `mongodb.volumePermissions.enabled` after successful migration.

Example migration upgrade:

```bash
helm upgrade "$RELEASE" "$CHART" -n "$NAMESPACE" \
  --set mongodb.image.repository=percona/percona-server-mongodb \
  --set mongodb.image.tag=8.3 \
  --set mongodb.podSecurityContext.fsGroup=1001 \
  --set mongodb.volumePermissions.enabled=true
```

The optional `volume-permissions` init container recursively changes the ownership of `/data/db` to UID/GID `1001:1001`. It runs before MongoDB starts and may take additional time on large databases.

**If the MongoDB StatefulSet is already stuck after an unsuccessful image upgrade**, Kubernetes may not automatically replace the failed Pod when the corrected configuration is applied. After verifying that the updated StatefulSet contains the init container, it may be necessary to delete the failed Pod:

```bash
kubectl -n "$NAMESPACE" delete pod "${RELEASE}-mongodb-0"
```

The StatefulSet controller will recreate it using the updated Pod template and the existing PVC. Do not delete the PVC.

See the [Kubernetes StatefulSet forced rollback documentation](https://kubernetes.io/docs/concepts/workloads/controllers/statefulset/#forced-rollback) for details.

After verifying a successful migration, disable the init container:

```bash
helm upgrade "$RELEASE" "$CHART" -n "$NAMESPACE" \
  --reuse-values \
  --set mongodb.volumePermissions.enabled=false
```

The ownership migration option is disabled by default to avoid unnecessary recursive operations on every Pod startup. It is intended for exceptional maintenance and migration scenarios, not normal operation.

Switching repeatedly between MongoDB distributions on the same PVC is not recommended. Use database backups and a controlled migration procedure when changing distributions.

## Choose a database backend

Exactly one backend must be enabled. MongoDB is the default:

```yaml
mongodb:
  enabled: true
ferretdb:
  enabled: false
```

To select FerretDB:

```bash
helm upgrade --install "$RELEASE" "$CHART" -n "$NAMESPACE" --create-namespace \
  --set mongodb.enabled=false \
  --set ferretdb.enabled=true \
  --set fastnetmon_web_api.v2=false
```

FerretDB is a MongoDB-compatible alternative, **not a migration mechanism**. Switching databases does not move data from one backend to another. Old StatefulSet PVCs are normally retained and should not be deleted without a backup. **LiveView currently requires MongoDB**. Because Web API v2 / LiveView is enabled by default, disable it explicitly when selecting FerretDB, as shown above.

## Kubernetes Secrets

The chart automatically generates the credentials required by enabled services when the corresponding Kubernetes Secrets do not already exist. **No manual password generation is required for a default installation.**

Generated credentials are preserved across Helm upgrades. When an optional component is enabled later, its missing credentials are generated automatically.

After installation, Helm displays instructions for retrieving newly generated user-facing credentials, such as the LiveView password.

For production environments, you can provide externally managed Kubernetes Secrets using the existing `*.auth.existingSecret` settings. The chart will use those Secrets without modifying them.

**Important:** Back up generated Secrets securely. Deleting a Secret and allowing Helm to generate a replacement does not update passwords already stored inside an initialized database.

### Viewing generated credentials

Automatically generated credentials are stored in Kubernetes Secrets and can be retrieved at any time, including after a failed installation or subsequent Helm upgrades.

List Secrets in the release namespace:

```bash
kubectl -n "$NAMESPACE" get secrets
```

Retrieve a specific password, for example the LiveView / Web API administrator password:

```bash
kubectl -n "$NAMESPACE" get secret "${RELEASE}-web-api-auth" \
  -o go-template='{{ index .data "web_api_admin_password" }}' | base64 -d; echo
```

Other generated Secrets use the same release prefix:

| Secret                               | Password key                  |
| ------------------------------------ | ----------------------------- |
| `${RELEASE}-mongodb-auth`            | `mongo_password`              |
| `${RELEASE}-clickhouse-auth`         | `clickhouse_password`         |
| `${RELEASE}-web-api-auth`            | `web_api_admin_password`      |
| `${RELEASE}-grafana-auth`            | `grafana_admin_password`      |
| `${RELEASE}-clickhouse-grafana-auth` | `clickhouse_grafana_password` |

Only Secrets for enabled components are generated.

You can also view the current Helm installation notes:

```bash
helm get notes "$RELEASE" -n "$NAMESPACE"
```

**Important:** Do not delete generated Secrets while retaining their database volumes. Regenerating a password does not update credentials already stored in an initialized database.

## Manual Kubernetes Secrets management (optional)

### Generate local passwords

No chart checkout is required to generate Secrets. From any working directory, download the [password generator](https://github.com/FastNetMon/fastnetmon-advanced-helm/blob/main/files/init_secrets.sh) and run it there:

```bash
curl -fsSLo init_secrets.sh \
  https://raw.githubusercontent.com/FastNetMon/fastnetmon-advanced-helm/main/files/init_secrets.sh
sh init_secrets.sh "$SECRETS_DIR"
```

The script creates `$SECRETS_DIR` and the required password files (mode `600`), including a Web API v2-compatible password. **Keep this directory private.** To store credentials elsewhere, change `SECRETS_DIR` before running the generator; the Kubernetes Secret commands below will use the same path automatically. The generator preserves existing password files on reruns; it must not silently rotate credentials already used by the running databases.

The download URL is available only once the GitHub repository is public. If you are working with a private checkout, copy `files/init_secrets.sh` to your chosen working directory and run `sh init_secrets.sh "$SECRETS_DIR"` there, or invoke it using its absolute path with `"$SECRETS_DIR"` as the argument.

### Important: Web API v2 password complexity

FastNetMon Web API (with v2 enabled) passwords must satisfy **all** these requirements:

- Length: **8–24 characters**.
- At least one digit (`0–9`).
- At least one Latin letter (`a–z` or `A–Z`).
- At least one uppercase Latin letter (`A–Z`).
- At least one special character from `!@#$%&*()-_+=[]{};:,.<>?/|~`.

Do not commit password files. Ensure `.gitignore` includes `/secrets/` and any proxy environment files containing credentials.

### Add passwords to Kubernetes Secrets

Helm consumes **existing** Kubernetes Secrets; creating local password files does not automatically create resources in the cluster. The commands below use the `${RELEASE}`, `${NAMESPACE}` and `${SECRETS_DIR}` variables defined at the top.

Create the namespace before creating Secrets:

```bash
kubectl create namespace "$NAMESPACE" --dry-run=client -o yaml | kubectl apply -f -
```

Create the Secrets used by enabled services (depending on which components you enable):

```bash
kubectl -n "$NAMESPACE" create secret generic "${RELEASE}-mongodb-auth" \
  --from-file=mongo_password="$SECRETS_DIR/mongo_password"

kubectl -n "$NAMESPACE" create secret generic "${RELEASE}-clickhouse-auth" \
  --from-file=clickhouse_password="$SECRETS_DIR/clickhouse_password"

kubectl -n "$NAMESPACE" create secret generic "${RELEASE}-clickhouse-grafana-auth" \
  --from-file=clickhouse_grafana_password="$SECRETS_DIR/clickhouse_grafana_password"

kubectl -n "$NAMESPACE" create secret generic "${RELEASE}-grafana-auth" \
  --from-file=grafana_admin_password="$SECRETS_DIR/grafana_admin_password"

kubectl -n "$NAMESPACE" create secret generic "${RELEASE}-web-api-auth" \
  --from-file=web_api_admin_password="$SECRETS_DIR/web_api_admin_password"
```

| Kubernetes Secret                    | Required key                                                             | Consumer                            | When needed                        |
| ------------------------------------ | ------------------------------------------------------------------------ | ----------------------------------- | ---------------------------------- |
| `${RELEASE}-mongodb-auth`            | `mongo_password`                                                         | MongoDB / FastNetMon                | MongoDB backend                    |
| `${RELEASE}-clickhouse-auth`         | `clickhouse_password`                                                    | ClickHouse / FastNetMon / TrafficDB | ClickHouse enabled                 |
| `${RELEASE}-clickhouse-grafana-auth` | `clickhouse_grafana_password`                                            | ClickHouse / Grafana                | Grafana with ClickHouse datasource |
| `${RELEASE}-grafana-auth`            | `grafana_admin_password`                                                 | Grafana                             | Grafana enabled                    |
| `${RELEASE}-web-api-auth`            | `web_api_admin_password`                                                 | FastNetMon / Web API                | Web API enabled                    |
| `${RELEASE}-proxy`                   | `HTTP_PROXY`, `HTTPS_PROXY`, `http_proxy`, `https_proxy` (as applicable) | FastNetMon                          | Only when using an outbound proxy  |

The Secret names in the table are patterns based on `RELEASE`. The chart allows overriding Secret names through `*.auth.existingSecret` and the corresponding key names in `values.yaml`. For example, `clickhouse.auth.existingSecret` is independent of `clickhouse.auth.grafanaExistingSecret`.

**Do not store passwords in `values.yaml` or commit generated Kubernetes Secret manifests.** Secret values are also visible to appropriately privileged cluster administrators; apply normal access control and backup precautions.

To update an existing Secret safely, use client-side generation with `apply` rather than running `kubectl create` again:

```bash
kubectl -n "$NAMESPACE" create secret generic "${RELEASE}-web-api-auth" \
  --from-file=web_api_admin_password="$SECRETS_DIR/web_api_admin_password" \
  --dry-run=client -o yaml | kubectl apply -f -
```

After changing a Secret, **restart the affected workload if it reads passwords from environment variables or at startup**. Some mounted Secret files update automatically, but running processes do not necessarily reload them. Database password rotation also requires the password inside the database to match; replacing a Kubernetes Secret alone does not rotate an established database user's password.

### Optional outbound proxy

Create a local `proxy.env` file such as:

```dotenv
HTTP_PROXY=http://proxy.example.net:3128
HTTPS_PROXY=http://proxy.example.net:3128
http_proxy=http://proxy.example.net:3128
https_proxy=http://proxy.example.net:3128
```

**Never surround values with quotes** when using `kubectl --from-env-file`:

```dotenv
# WRONG — quotation marks become part of the stored value
HTTPS_PROXY="http://proxy.example.net:3128"

# CORRECT
HTTPS_PROXY=http://proxy.example.net:3128
```

Kubernetes does **not** strip shell-style quotes from env-file values in this workflow. A quoted URL can lead to errors such as `bad uri.scheme: '"http'` when the proxy is used.

Create the proxy Secret:

```bash
kubectl -n "$NAMESPACE" create secret generic "${RELEASE}-proxy" \
  --from-env-file=proxy.env
```

The proxy Secret name defaults to `${RELEASE}-proxy`. To use an existing Secret with a different name, set `fastnetmon.proxy.existingSecret` in `values.yaml`. The chart automatically constructs `NO_PROXY` and `no_proxy` from `fastnetmon.proxy.noProxy` and the enabled internal services. You do not need to list those service names manually.

## Configure and install the chart

### values.yaml

Edit `values.yaml` (or provide a separate overrides file). Important options include:

- `global.image.repository` and `Chart.yaml: appVersion`: FastNetMon image repository and the **shared, pinned** FastNetMon application version.
- `mongodb.enabled` (**true by default**) / `ferretdb.enabled` (**false by default**): mutually exclusive database backends. FerretDB does not support LiveView.
- `fastnetmon.enabled` (**true by default**) and `fastnetmon.persistence.*`: data, logs, cache and shared configuration PVCs.
- `fastnetmon.service.*`: sFlow/NetFlow exposure; check configured node ports and UDP protocols.
- `gobgp.enabled` and GoBGP host-port settings: BGP peering TCP/179 and internal gRPC TCP/50051.
- `fastnetmon_web_api.enabled`: Web API / LiveView (**enabled by default**). Its HTTP listener is separate from FastNetMon's gRPC API service.
- `trafficdb.enabled`: TrafficDB and its UDP service.
- `grafana.enabled`, `grafana.service.*`, `grafana.dashboards.enabled`: Grafana and dashboards.
- `clickhouse.enabled` (**true by default**): persistent metrics database.
- `*.persistence.storageClass`: leave empty to use the cluster default if that is how the template is implemented; explicitly select a class when needed.

Check the actual names and default values in your revision of `values.yaml` before deploying.

If using a **local chart checkout** (`CHART=.`), validate the default and an alternative backend before installation:

```bash
helm lint .
helm template "$RELEASE" . -n "$NAMESPACE" > /tmp/fnm-rendered.yaml

helm lint . --set mongodb.enabled=false --set ferretdb.enabled=true --set fastnetmon_web_api.enabled=false
helm template "$RELEASE" . -n "$NAMESPACE" \
  --set mongodb.enabled=false --set ferretdb.enabled=true --set fastnetmon_web_api.enabled=false \
  > /tmp/fnm-ferretdb.yaml
```

### FastNetMon version

The FastNetMon version is controlled by `appVersion` in `Chart.yaml`. The published chart deploys the application version defined by that chart release.

When installing from a **local checkout**, you can change `appVersion` before installation:

```bash
# Chart.yaml
appVersion: "2.0.385"
```

This version is shared by all FastNetMon components (FastNetMon Advanced, Web API, TrafficDB, and GoBGP), ensuring they use matching container image tags.

You cannot override `appVersion` with `helm --set`. When installing from OCI, use `helm show chart "$CHART" --version <chart-version>` to inspect the bundled app version; use `--version <chart-version>` when installing a specific published chart release. To change `appVersion` directly, use a local checkout.

### Install

Install the selected chart source:

```bash
helm upgrade --install "$RELEASE" "$CHART" -n "$NAMESPACE" --create-namespace --wait --timeout 10m
kubectl -n "$NAMESPACE" get pods,svc,pvc
```

`helm upgrade` is declarative, but it does **not** migrate data or automatically orchestrate a safe backend change. Check StatefulSet readiness, existing PVCs and application logs.

## Network ports and service exposure

| Service                  | Port/protocol | Exposure                                         |
| ------------------------ | ------------- | ------------------------------------------------ |
| FastNetMon sFlow         | UDP/6343      | ClusterIP or configurable NodePort               |
| FastNetMon NetFlow/IPFIX | UDP/2055      | ClusterIP or configurable NodePort               |
| FastNetMon gRPC API      | TCP/50052     | Internal Service for Web API                     |
| GoBGP gRPC               | TCP/50051     | Internal Service for FastNetMon                  |
| GoBGP BGP peering        | TCP/179       | Node `hostPort` when enabled                     |
| MongoDB / FerretDB       | TCP/27017     | Internal Service                                 |
| ClickHouse native client | TCP/9000      | Internal Service                                 |
| TrafficDB                | UDP/8100      | Internal Service                                 |
| FastNetMon Web API       | TCP/10007     | Optional external HTTP Service / NodePort        |
| Grafana                  | TCP/3000      | Optional NodePort, configurable in `values.yaml` |

**Kubernetes Service selectors matter:** the internal FastNetMon gRPC Service (TCP/50052) targets the FastNetMon Pod; the Web API HTTP Service (TCP/10007) targets the separate Web API Pod. Do not combine them into a single Service with one selector.

For BGP, decide how external neighbors reach TCP/179 on the Kubernetes node. `hostPort` is appropriate for the original single-node lab, but needs deliberate scheduling and networking for multi-node installations.

## Verify the installation

```bash
kubectl -n "$NAMESPACE" get pods,svc,deployments,pvc
kubectl -n "$NAMESPACE" exec  deployment/${RELEASE}-fastnetmon -- fcli show fastnetmon_version
kubectl -n "$NAMESPACE" exec  deployment/${RELEASE}-fastnetmon -- fcli show license
kubectl -n "$NAMESPACE" logs deployment/${RELEASE}-fastnetmon  --timestamps --tail=100
```

Check FastNetMon counters:

```bash
kubectl -n "$NAMESPACE" exec deployment/${RELEASE}-fastnetmon -- \
  fcli show system_counters
```

## Operations and troubleshooting

### Applying FastNetMon configuration changes

In Kubernetes, instead of running fcli commit, restart the FastNetMon Deployment to apply configuration changes:

```bash
kubectl -n "$NAMESPACE" rollout restart deployment/"$RELEASE"-fastnetmon
kubectl -n "$NAMESPACE" rollout status deployment/"$RELEASE"-fastnetmon
```

Depending on the changes, the Web API and GoBGP, if they enabled, deployments may also need to be restarted to pick up the updated configuration:

```bash
# Web API / LiveView (if enabled)
kubectl -n "$NAMESPACE" rollout restart deployment/"$RELEASE"-fastnetmon-web-api

# GoBGP (if enabled)
kubectl -n "$NAMESPACE" rollout restart deployment/"$RELEASE"-gobgp
```

### `fastnetmon_client` fails with `panic: invalid dimensions`

With `kubectl exec -it`, terminal dimensions may initially be `0 0`. For an interactive session, wait until a valid terminal size has arrived:

```bash
kubectl -n "$NAMESPACE" exec -it deployment/${RELEASE}-fastnetmon -- \
  sh -c 'sleep 2; fastnetmon_client'
```

## Upgrades, backups and uninstall

- Pin FastNetMon application images using `Chart.yaml: appVersion`; avoid `latest` for production.
- Back up MongoDB/FerretDB, ClickHouse, Grafana and FastNetMon persistent data before major upgrades.
- Back up generated Secrets securely. Kubernetes Secrets are **not** a password manager; losing them can prevent services from connecting to existing databases.
- Be careful with changes to the shared `/etc/fastnetmon` configuration PVC, which multiple components consume.
- Helm does not automatically restart every component when another Deployment restarts. Applications should tolerate temporary dependency outages and reconnect.

Upgrade:

```bash
helm lint .  # Only when working from a local chart checkout
helm upgrade "$RELEASE" "$CHART" -n "$NAMESPACE"
kubectl -n "$NAMESPACE" get pods,pvc
```

### Uninstallation and persistent data

Uninstall the Helm release:

```bash
helm uninstall "$RELEASE" -n "$NAMESPACE"
```

**Uninstalling the chart does not remove all persistent data.** Generated Kubernetes Secrets are retained using Helm's `keep` resource policy, and StatefulSet PVCs are retained by default to prevent accidental data loss.

Inspect remaining resources:

```bash
kubectl -n "$NAMESPACE" get pvc,secrets
```

If you no longer need the installation or its data, manually delete the remaining PVCs and application Secrets. **Deleting PVCs may permanently destroy database contents and other persistent data**, depending on the storage provider's reclaim policy.

If the namespace is dedicated exclusively to this release, deleting the namespace after uninstalling the chart is another way to remove namespaced resources. Do not do this in shared namespaces.

## References

- [FastNetMon Advanced documentation](https://fastnetmon.com/docs-fnm-advanced/)
- [FastNetMon Advanced Docker Compose reference](https://github.com/FastNetMon/fastnetmon-advanced-docker-compose)
- [Helm documentation](https://helm.sh/docs/)
- [Kubernetes Secrets](https://kubernetes.io/docs/concepts/configuration/secret/)
- [Kubernetes StatefulSets](https://kubernetes.io/docs/concepts/workloads/controllers/statefulset/)
