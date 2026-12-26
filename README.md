# Microshop: 5 microservices, a gateway, and the deployment that runs them

A small shop split into services on purpose: each one owns its data, they talk over HTTP or a
Redis Stream, and everything enters through a single gateway that authenticates, rate-limits and
routes. It runs two ways: `docker compose` on a laptop, and Kubernetes with secrets injected from
Vault. Same images, same configuration contract.

```
 Browser
    │  HTTP  /  and  /api/*
    ▼
 ┌──────────────┐  serves the SPA · proxies /api/
 │   frontend   │  (nginx)
 └──────┬───────┘
        ▼
 ┌──────────────┐  JWT auth · Redis rate-limit · token revocation
 │   gateway    │──────────────────────────────────────────────┐
 └──┬────┬────┬─┘                                              │
    │    │    │    (x-internal-token + x-user-* headers)        │
    ▼    ▼    ▼                        ▼                        │
 user  product ◄── HTTP ── order   notification                 │
 :3001  :3002   (reserve/release) :3003   :3004                 │
    │      │                        │         ▲                │
    │      │                        │  Redis Stream "events"   │
    └──────┴──── publish events ────┴─────────┘                │
    │      │                        │                          │
 users_db products_db          orders_db   notifications_db     │
    └────────────── Redis: cache · revocation · rate limit · stream ──┘
```

| Service | Responsibility | Data | Redis |
|---|---|---|---|
| **gateway** | Single entry point: JWT verification, routing, rate limiting, revoked-token check, aggregated health | none | rate limit, revocation list |
| **user-service** | Register / login / logout / profile / admin user list | `users_db` | profile cache, token blacklist, login brute-force counter |
| **product-service** | Catalogue, admin CRUD, atomic stock reservation | `products_db` | cache-aside for list and item, invalidated on write |
| **order-service** | Place / list / cancel orders, saga with compensation, idempotency keys | `orders_db` | per-user order cache, idempotency keys |
| **notification-service** | Consumes domain events, creates in-app notifications | `notifications_db` | Redis Streams consumer group, unread-count cache |
| **frontend** | The SPA (vanilla JS, no build step) and the `/api/` proxy | none | none |

Events on the `events` stream: `user.registered`, `order.created`, `order.cancelled`, `product.created`.

## The parts worth reading

**The order saga.** `POST /api/orders` reserves stock in product-service, then writes the order, and
compensates by releasing the stock if the write fails. Stock is decremented with a single
`UPDATE ... WHERE stock >= quantity`, so two concurrent orders cannot both take the last item; the
test suite proves it with 12 concurrent orders against one unit of stock.

**Idempotency.** An `Idempotency-Key` header makes a retried request return the original order
instead of creating a second one.

**The internal token.** Every service refuses any request that does not carry `x-internal-token`,
so the only way in is through the gateway. The gateway strips any incoming `x-user-*` headers before
setting its own, which is why identity cannot be spoofed.

**Events.** Services publish to a Redis Stream rather than pub/sub, because a consumer group
acknowledges what it has processed: notification-service can be restarted or scaled and will not
lose events. That stream shares one Redis with the cache, the rate-limit counters and the token
revocation list - and it is the only one of the four that cannot be regenerated - so Redis runs
with append-only persistence and its data on a volume in every deployment here.

**Caching.** Cache-aside with explicit invalidation on every write, and a `HIT`/`MISS` path the tests
check. Redis being down degrades latency, not correctness.

## Run it with Docker

```bash
git clone https://github.com/youssefzekaa22/microshop.git
cd microshop
cp .env.example .env        # change the secrets for anything that is not your laptop
docker compose up --build
```

Open **http://localhost:8080**. Seed admin account: `admin@shop.local` / `admin123`.

Only the frontend is published. The gateway, the services, Postgres and Redis stay on the compose
network, which is the same shape as the Kubernetes deployment.

To run the tests, expose the data stores first - either uncomment the `ports:` lines in
`docker-compose.yml` or add a `docker-compose.override.yml` mapping `5432:5432` and `6379:6379` -
then:

```bash
./scripts/test.sh
```

## Run it without Docker

Needs Node 20+, PostgreSQL 14+ binaries and `redis-server` on the PATH (run as a non-root user):

```bash
./scripts/run-local.sh           # Postgres(5433), Redis(6380), all services, gateway(8080)
./scripts/run-local.sh --test    # the same, then the API suite
```

In this mode the gateway also serves the SPA itself (`FRONTEND_DIR`), which is why there is no
nginx in the loop.

## Tests

`tests/e2e.test.js` - 21 API/integration tests through the gateway, checking Postgres and Redis
directly: health of every service, frontend serving, gateway bypass, header spoofing, path traversal
to internal routes, roles, registration/login/bcrypt storage, cache HIT/MISS and invalidation,
cross-service ordering, no partial reservation on insufficient stock, idempotency, order isolation
between users, cancel → stock release, no overselling under 12 concurrent orders, notifications via
Redis Streams, logout revocation, rate-limit headers.

`tests/ui.test.js` - 3 headless-browser tests of the real frontend: register → shop → cart → order →
stock updates → notifications → cancel → logout, the admin flow, and a wrong password with no JS
errors.

## Kubernetes

Everything runs in namespace `micro2`, with the secrets coming from Vault through the Agent Injector.
Nothing secret is in this repository.

**Prerequisites** (once per cluster):

1. A cluster with a default StorageClass - `minikube start` is enough.
2. An ingress controller and metrics-server: `minikube addons enable ingress` and
   `minikube addons enable metrics-server`. The second one is what the HorizontalPodAutoscalers
   read; without it they report `<unknown>` for current CPU and never scale.
3. Vault with the Agent Injector, and its Kubernetes auth method configured:

   ```bash
   helm repo add hashicorp https://helm.releases.hashicorp.com
   helm install vault hashicorp/vault --namespace vault --create-namespace \
     --set "server.dev.enabled=true"          # dev mode: in-memory, for local clusters only
   kubectl exec -n vault vault-0 -- \
     vault auth enable kubernetes
   kubectl exec -n vault vault-0 -- sh -c '
     vault write auth/kubernetes/config \
       kubernetes_host="https://$KUBERNETES_PORT_443_TCP_ADDR:443"'
   ```

   For anything beyond a laptop, install Vault properly (TLS, real storage, unsealed) instead of
   `server.dev.enabled`.

**Deploy**, in this order:

```bash
kubectl apply -f namespace.yaml
kubectl apply -f service-accounts.yaml      # the identities the Vault roles are bound to
./mini-vault.sh                             # secrets, policies and roles - before the pods exist
kubectl apply -f configmap.yml
kubectl apply -f postgres-init-configmap.yaml
kubectl apply -f postgres-statefulset.yaml
kubectl apply -f deployment.yml
kubectl apply -f hpa.yaml                    # needs metrics-server, see above
kubectl apply -f ingress.yaml
```

The Vault roles have to exist before the workloads: the injector refuses to admit a pod whose
role it cannot find. `mini-vault.sh` is safe to re-run - it restarts whatever is already there so
the agent re-renders.

`mini-vault.sh` port-forwards Vault and runs `scripts/vault-dev-setup.sh`, which writes
`secret/postgres` and `secret/shared`, the two policies, and the `postgres-access` and `gateway`
Kubernetes auth roles bound to the ServiceAccounts above. It generates the passwords and tokens
itself and prints them once, so the same script reproduces the whole secret path on a new cluster.
Run it on its own with `VAULT_ADDR=... VAULT_TOKEN=... ./scripts/vault-dev-setup.sh`.

Then point the hostname at the cluster and open the site:

```bash
echo "$(minikube ip) microshop.local" | sudo tee -a /etc/hosts
curl http://microshop.local/api/health
```

**What the manifests give you:** startup, readiness and liveness probes on every workload against
the existing `/health` endpoints; CPU and memory requests and limits; a container `securityContext`
that runs non-root with no privilege escalation and all capabilities dropped; a single Ingress in
front of the frontend; and HorizontalPodAutoscalers on the six stateless workloads, scaling on CPU
from 2 to 6 pods at a 70% target. Redis and Postgres are left out of the HPA on purpose - a single
instance on a PersistentVolumeClaim cannot be scaled horizontally. Postgres keeps its default
capabilities on purpose - its entrypoint needs root once, to chown the data directory.

## Helm chart

The same workloads are packaged in `charts/microshop`, which is the cleaner way to deploy them:

```bash
helm install microshop ./charts/microshop --namespace micro2 --create-namespace
```

The chart renders the ConfigMap from `.Values.config`; one Deployment and Service per entry in
`.Values.services`, so adding a service is a values entry rather than a new file; the gateway, the
frontend, and optionally Redis and Postgres; the ServiceAccounts the Vault roles bind to; the
Ingress; and the same probes, limits and non-root securityContext as the raw manifests.

Everything that changes per environment lives in `values.yaml`: registry and image tag, replica
counts, resource sizing, the ingress host, and the Vault role names. `image.tag` is where the
`:latest` problem gets fixed:

```bash
helm upgrade --install microshop ./charts/microshop -n micro2 \
  --set image.tag=sha-6af1228 --set ingress.host=shop.example.com
```

To run without Vault, set `vault.enabled=false` and point `existingSecret` at a Secret holding
`JWT_SECRET` and `INTERNAL_TOKEN`.

`autoscaling.*` controls the HorizontalPodAutoscalers - min and max replicas and the CPU target.
With it on (the default) the Deployments do not set a replica count at all, so the HPA is the only
thing that owns the number; `--set autoscaling.enabled=false` puts fixed replica counts back.

The chart and the raw manifests describe the same system - use one or the other, not both.
`helm lint` and `helm template` are clean, and `--set vault.enabled=false` renders a chart with no
Vault annotations and no command override.

## What is not here yet

Written down rather than hidden, because it is the honest state of the project:

- **Image tags are `:latest`.** Fine for a demo, wrong for anything real; the next step is immutable
  tags or digests plus `imagePullPolicy: Always`.
- **No NetworkPolicy.** Nothing stops a compromised pod from talking to Postgres directly; the
  manifests rely on the internal token instead.
- **One Postgres instance.** Database-per-service is a logical boundary, not a physical one here:
  one StatefulSet, one replica, no failover.
- **No PodDisruptionBudget**, so a node drain can take both replicas of a service at once.
- **Autoscaling is CPU-only.** The HPAs scale on CPU utilisation; latency, queue depth or request
  rate would be better signals for the gateway and the event consumer.
- **No CI.** The tests run by hand; wiring `scripts/test.sh` into a pipeline is the obvious next step.
- **The Vault policies are demo policies** - read-only paths, one hour TTL, no rotation story.
- **The tests need a running stack.** They are integration tests by design, not unit tests.

## API (through the gateway)

| Method | Path | Auth |
|---|---|---|
| POST | `/api/users/register`, `/api/users/login` | public |
| POST | `/api/users/logout` · GET/PATCH `/api/users/me` | user |
| GET | `/api/users` | admin |
| GET | `/api/products`, `/api/products/:id` | public |
| POST/PATCH/DELETE | `/api/products[/:id]` | admin |
| POST | `/api/orders` (optional `Idempotency-Key` header) | user |
| GET | `/api/orders`, `/api/orders/:id` · POST `/api/orders/:id/cancel` | user (own) / admin |
| GET | `/api/notifications`, `/api/notifications/unread-count` | user |
| POST | `/api/notifications/:id/read`, `/api/notifications/read-all` | user |
| GET | `/api/health` | public |

## Project layout

```
docker-compose.yml          the whole stack on Docker
.env.example                every setting, with the secrets blank
frontend/                   index.html · app.js · styles.css (vanilla JS) · nginx.conf
services/<name>/            package.json · Dockerfile · src/index.js · src/lib/
shared/lib/                 log · db · redis (cache + events) · http (app, auth, errors)
scripts/                    run-local.sh · test.sh · sync-shared.sh · vault-dev-setup.sh
tests/                      e2e.test.js · ui.test.js
namespace.yaml              namespace micro2
service-accounts.yaml       one identity per workload (Vault binds its roles to these)
configmap.yml               non-secret configuration
postgres-init-configmap.yaml, postgres-statefulset.yaml
deployment.yml              redis, the five services, the frontend, and their Services
ingress.yaml                microshop.local -> frontend
hpa.yaml                    CPU-based autoscaling, 2 -> 6 pods, for the six stateless workloads
mini-vault.sh               local bootstrap: Vault secrets + roles, then a rollout restart
charts/microshop/           the same workloads as a Helm chart, with values.yaml for overrides
```

Each service ships its own copy of `shared/lib` so it can be built and deployed independently.
Edit `shared/lib/*` then run `./scripts/sync-shared.sh`.
