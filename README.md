# hush-k8s-am-demo-app

Helm chart for validating that a Kubernetes environment and Hush Access Management
setup are operational end-to-end.

The chart deploys:
- Two pods:
  - `postgres` pod: PostgreSQL server seeded with sample data
  - `python-client` pod: Python workload that reads from Postgres
- Hush access resources for Postgres dynamic credential delivery to the Python client:
  - `AccessCredential` (postgres root credential)
  - `AccessPrivilege` (read access required by the client)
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
- Client reads from the `users` table and reports the Postgres role it connected as

Restarting the client shows credential rotation — the dynamic Postgres credential
is re-issued on every pod admission, while the static secret stays the same:

```bash
kubectl rollout restart deployment/hush-am-demo-app -n demo
```

## Install ordering

The Hush UAM API connects to Postgres while applying the `AccessPolicy`, and a
policy that fails to apply is *not* retried by the api-controller — it stays in
`uamStatus: warning`. The chart therefore installs in three phases:

1. **Postgres** — the Postgres `Deployment`, `Service` and seed `ConfigMap` are
   `pre-install`/`pre-upgrade` hooks, followed by a hook job that blocks until
   Postgres accepts connections and the seed data is present.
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
helm upgrade demo-app ... --set hush.managePolicyEnabled=true --set hush.policyEnabled=true
```

With `managePolicyEnabled=true` the operator restores `policyEnabled` whenever it
drifts, so the UI toggle no longer sticks.

## Uninstall

```bash
helm uninstall demo-app -n demo
```

This removes all chart resources and leaves no chart-created workload objects behind.

## Notes

- The chart intentionally uses ephemeral Postgres storage (`emptyDir`) for a no-trace
  test footprint. A `helm upgrade` recreates the Postgres pod, so the seeded data is
  re-initialized and the client is restarted to pick up fresh credentials.
