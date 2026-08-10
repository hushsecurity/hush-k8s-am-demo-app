# hush-k8s-am-demo-app

Helm chart for validating that a Kubernetes environment and Hush Access Management
setup are operational end-to-end.

The chart deploys:
- Two pods:
  - `postgres` pod: PostgreSQL server seeded with sample data
  - `python-client` pod: Python workload that reads and writes two tables
- Hush access resources for Postgres dynamic credential delivery to the Python client:
  - `AccessCredential` (postgres root credential)
  - `AccessPrivilege` x7 (one per access matrix worth demonstrating; only one can
    be attached to a policy at a time)
  - `AccessPolicy` (injects env vars into the client workload)
- Hush access resources for static secret delivery to the Python client:
  - `AccessCredential` (plaintext static secret)
  - `AccessPolicy` (injects `STATIC_SECRET` env var)

All resources are removed by `helm uninstall`, including both pods, deployments,
service account, configmaps, and Hush resources.

## Prerequisites

- Kubernetes cluster
- Helm 3
- Hush Access Management CRDs installed (`am.hush.security/v1alpha1`)
- Namespace `hush-security` exists (or set `.Values.hush.namespace` to an existing namespace)

## Install

```bash
helm install demo-app oci://ghcr.io/hushsecurity/hush-am-demo-app \
  --namespace demo --create-namespace
```

## Validate

```bash
kubectl logs -n demo -l app.kubernetes.io/component=client -c python-client -f
```

Expected behavior:
- Client logs the injected Postgres username and a masked prefix of the password
- Client logs a masked prefix of the injected `STATIC_SECRET`
- Client reports the Postgres role it connected as, then the outcome of a read and
  a write against each of `orders` and `payments`:

```text
INFO  Connected to goatdb as <injected role>
INFO  read orders: OK rows=12 latest=<role>@08:24:07
INFO  write orders: OK ref=<role>
INFO  read payments: OK rows=7 latest=<role>@08:24:05
INFO  write payments: OK ref=<role>
INFO  Cycle done: 4/4 operations succeeded
```

Restarting the client makes it pick up whatever credential is currently issued. The
dynamic Postgres credential is minted per policy version, not per pod, so a restart
alone does not change it: it changes when the policy is rotated, or when its
credential or attached privileges change. The static secret never changes.

```bash
kubectl rollout restart deployment/hush-am-demo-app -n demo
```

## Install ordering

The Hush UAM API connects to Postgres while applying the `AccessPolicy`, and a
policy that fails to apply is *not* retried by the api-controller — it stays in
`uamStatus: warning`. The chart therefore installs in three phases:

1. **Postgres** — the `Service` and seed `ConfigMap` are `pre-install`/`pre-upgrade`
   hooks. The `Deployment` is `pre-install` only, so an upgrade leaves the running
   database alone. A hook job then waits for Postgres to answer and applies the seed
   script, which is how an upgrade reaches an already-initialized database.
2. **Hush manifests** — the `AccessCredential`, `AccessPrivilege` and
   `AccessPolicy` resources are regular chart resources, so Helm only applies
   them once phase 1 has completed.
3. **Postgres client** — credentials are injected by the admission webhook, so a
   `post-install`/`post-upgrade` hook waits for both policies to reach
   `uamStatus: ok` and then restarts the client deployment.

Because the Postgres resources are Helm hooks they are not tracked in the release,
so a `post-delete` hook removes them on `helm uninstall`.

## Enabling/disabling the policies from the UI

By default the chart does not set `spec.enabled` on the policies, which lets them
be enabled or disabled from the Hush UI (or API/Terraform) without the
api-controller reverting the change.

To manage the state declaratively instead:

```bash
helm upgrade demo-app oci://ghcr.io/hushsecurity/hush-am-demo-app \
  --namespace demo \
  --set hush.managePolicyEnabled=true \
  --set hush.policyEnabled=true
```

With `managePolicyEnabled=true` the operator restores `policyEnabled` whenever it
drifts, so the UI toggle no longer sticks.

## Choosing the privileges from the UI

A policy carries **at most one** privilege, so each privilege spells out a whole
access matrix instead of being combined with others. The chart creates seven and
attaches `hush-am-demo-app-readwrite-all`, so a fresh install reports `4/4`. The
other six are created but left unattached, ready to be swapped in:

| attached privilege | orders | payments | result |
| --- | --- | --- | --- |
| `readwrite-all` | read + write | read + write | `4/4` |
| `read-all` | read | read | `2/4`, both writes denied |
| `write-all` | write | write | `2/4`, both reads denied |
| `orders-read-payments-readwrite` | read | read + write | `3/4`, `write orders` denied |
| `orders-write-payments-readwrite` | write | read + write | `3/4`, `read orders` denied |
| `orders-readwrite-payments-read` | read + write | read | `3/4`, `write payments` denied |
| `orders-readwrite-payments-write` | read + write | write | `3/4`, `read payments` denied |

The last four each deny exactly one of the four operations.

While the chart owns `accessPrivilegeRefs` the api-controller restores it, so a
selection made in the UI is reverted. Hand the binding over first:

```bash
helm upgrade demo-app oci://ghcr.io/hushsecurity/hush-am-demo-app \
  --namespace demo \
  --set hush.managePolicyPrivileges=false
```

The chart then leaves `accessPrivilegeRefs` off the policy and the controller stops
sending the privilege list, so whatever is attached in Hush UAM stays attached. Swap
in one of the other privileges and restart the client:

```bash
kubectl rollout restart deployment/hush-am-demo-app -n demo
```

The restart is required because credentials are bound at pod admission, so a running
client keeps the role it was issued.

Attaching `read-all`, for example, yields:

```text
INFO  read orders: OK rows=12 latest=<role>@08:24:07
ERROR write orders: FAILED permission denied for table orders
INFO  read payments: OK rows=7 latest=<role>@08:24:05
ERROR write payments: FAILED permission denied for table payments
INFO  Cycle done: 2/4 operations succeeded
```

Two things to keep in mind:

- A policy *created* with `managePolicyPrivileges=false` carries no privileges at
  all. Install with the default, then upgrade.
- A later `helm upgrade` that omits the flag takes the binding back and restores
  `readwrite-all`, discarding the UI selection. Keep the flag in a values file
  rather than passing it only on the command line.

## Uninstall

```bash
helm uninstall demo-app -n demo
```

This removes all chart resources and leaves no chart-created workload objects behind.

## Notes

- The chart intentionally uses ephemeral Postgres storage (`emptyDir`) for a no-trace
  test footprint. Because that storage dies with the pod, `helm upgrade` deliberately
  leaves the Postgres `Deployment` alone: the roles Hush mints live inside that
  instance, and Hush re-issues the credential only when the policy's credential or
  privileges change. Replacing the pod would strand the injected credential. An
  upgrade therefore depends on the install-time Postgres still running, and the wait
  job fails the upgrade if it is gone.
- Additive schema changes do reach an existing database, because the wait job
  re-applies the seed script on every upgrade: a new `CREATE TABLE IF NOT EXISTS`, or
  a guarded seed `INSERT`, converges. Anything the script cannot express idempotently
  does not -- dropping a table, or altering an existing one -- because the Postgres
  `Deployment` is an install-time hook, so `docker-entrypoint-initdb.d` never runs
  again. Reach those with `helm uninstall` followed by `helm install`, which also
  re-creates the policy and so mints a fresh role.
- If the Postgres pod is replaced anyway, the client logs
  `password authentication failed` and Postgres logs `Role ... does not exist`.
  Rotate the policy so Hush re-creates the role, then restart the client.
- The client appends a row per table per cycle and never prunes. A write that deleted
  or updated selectively would have to read a column first, and Postgres requires
  `SELECT` for that, so write access would stop being revocable on its own.
