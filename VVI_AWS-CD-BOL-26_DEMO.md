# VVI AWS Cloud Day Bolivia 2026 — Short Storefront Demo

This is a focused 12–15 minute demonstration:

1. Complete a successful storefront purchase.
2. Show the healthy application dashboard.
3. Break Cart with the `cartFailure` feature flag.
4. Prove that Valkey is healthy while Cart reports a connection failure.
5. Use service health and dashboard logs to find the misconfiguration.
6. Disable the flag and prove recovery.
7. Run a short load test and watch the health signals.

## Run the guided Gum wizard

For the live presentation, run:

```bash
./VVI_AWS-CD-BOL-26_DEMO.sh
```

This reuses the existing Cart image. Rebuild Cart only after changing its
Dockerfile or Valkey wording patch:

```bash
./VVI_AWS-CD-BOL-26_DEMO.sh --rebuild-cart
```

The wizard opens each application page, pauses for presenter actions, runs the
safe terminal checks, displays the Cart log query, and tracks progress through
the complete demo. Before every stage and at every manual checkpoint, it asks
whether to continue or end gracefully. Graceful exit checks the failure flags,
offers final Cart and Valkey health checks, and leaves the stack running.

## 1. Prepare the demo

Run commands from the repository root:

```bash
cd /Users/rberoj/Code/GitHub/opensearch/opensearch-observability-stack
```

Confirm that `.env` enables the storefront:

```bash
grep '^INCLUDE_COMPOSE_OTEL_DEMO=' .env
```

Expected:

```text
INCLUDE_COMPOSE_OTEL_DEMO=docker-compose.otel-demo.yml
```

Start the stack and reuse the existing Cart image:

```bash
docker compose up -d
```

Rebuild only after changing the Cart Dockerfile or Valkey wording patch.
Building an image does not replace an already-running container, so use:

```bash
docker compose build cart
docker compose up -d --no-deps --force-recreate cart
```

Verify the required services:

```bash
docker compose ps \
  frontend-proxy frontend cart valkey-cart checkout flagd flagd-ui \
  load-generator opensearch-dashboards
```

Verify the public pages:

```bash
http --check-status --ignore-stdin --body GET http://localhost:8080/ >/dev/null \
  && echo "Storefront is ready"
http --check-status --ignore-stdin --body GET http://localhost:8080/feature >/dev/null \
  && echo "Feature Flags is ready"
http --check-status --ignore-stdin --body GET http://localhost:8080/loadgen/ >/dev/null \
  && echo "Load Generator is ready"
```

Open these tabs:

1. Storefront — `http://localhost:8080/`
2. Feature Flags — `http://localhost:8080/feature`
3. Load Generator — `http://localhost:8080/loadgen/`
4. OpenSearch Dashboards — `http://localhost:5601`

Before presenting, set these flags to **off**:

- `cartFailure`
- `paymentFailure`
- `paymentUnreachable`

Use **Last 15 minutes** and enable auto-refresh in OpenSearch Dashboards.

## 2. Show a healthy purchase

Open the storefront:

```text
http://localhost:8080/
```

1. Select a product.
2. Select **Add to Cart**.
3. Open the cart.
4. Select **Checkout**.
5. Complete the customer, address, and payment fields.
6. Select **Place Order**.
7. Show the order confirmation.

Suggested narration:

> This is a real distributed purchase. The request crosses the frontend,
> Cart, Checkout, Product Catalog, Currency, Shipping, Payment, Email, and
> Kafka services. OpenTelemetry records the complete transaction.

## 3. Show healthy application telemetry

Allow 10–30 seconds for telemetry batching, then open OpenSearch Dashboards.

### Application service health

Open **Observability** → **Application Monitoring** → **Services**.

Show:

- request rate;
- error or failure ratio;
- P99 latency;
- the `cart` and `checkout` services;
- Cart operations and dependencies.

Open **Application Monitoring** → **Application Map** and locate the path:

```text
frontend → cart
frontend → checkout → cart
```

### Storefront dashboard

Open **Dashboards** → **Astronomy shop - service telemetry**.

Filter **Service name** to:

```text
cart
checkout
frontend
```

Show that the dashboard currently has traffic with no Cart incident:

- request and span volume;
- error log count;
- top error operations;
- recent service logs;
- latency.

Suggested narration:

> We have a healthy customer transaction and a healthy observability pipeline.
> This is our baseline before introducing an application fault.

## 4. Break Cart

Open:

```text
http://localhost:8080/feature
```

Set `cartFailure` to **on**. Leave the payment flags **off**.

The feature flag does not stop the Cart or Valkey containers. It deliberately
makes Cart's `EmptyCart` operation use the unreachable address
`badhost:1234`.

Return to the storefront and attempt another purchase:

1. Add a product.
2. Open the cart.
3. Proceed to checkout.
4. Select **Place Order**.
5. Show that the purchase does not complete normally.

Cart operations before checkout may still work. The fault is exercised when
Checkout asks Cart to empty the purchased cart.

## 5. Diagnose the incident

### 5.1 Start with service health

Wait 10–30 seconds, then open **Application Monitoring** → **Services**.

1. Change the time range to **Last 5 minutes**.
2. Refresh.
3. Look for an increased fault rate on `cart` and its callers.
4. Open the `cart` service.
5. Inspect **Overview**, **Operations**, and related traces.

If the aggregate service view has not updated, continue to logs immediately.

### 5.2 Prove that Valkey itself is healthy

Run:

```bash
docker compose ps cart valkey-cart
docker compose exec -T valkey-cart valkey-cli PING
```

Expected:

```text
PONG
```

Check the actual Cart environment:

```bash
docker inspect cart --format '{{range .Config.Env}}{{println .}}{{end}}' \
  | grep '^VALKEY_ADDR='
```

Expected:

```text
VALKEY_ADDR=valkey-cart:6379
```

This establishes an important diagnostic fact: the real Valkey service and
the normal Cart configuration are healthy.

### 5.3 Find the failure in dashboard logs

Return to **Astronomy shop - service telemetry** and filter **Service name** to
`cart`.

Show the increase in:

- error logs;
- failed operations;
- recent Cart log entries.

Then open **Discover** → **Logs** and run:

```text
source=logs-otel-v1-*
| where `resource.attributes.service.name` = 'cart'
| where `severityText` = 'Error'
| fields time, severityText, body, `attributes.valkeyEndpoints`, traceId, spanId
| sort - time
| head 100
```

The result should show:

```text
body: Wasn't able to connect to Valkey endpoint(s): {valkeyEndpoints}
attributes.valkeyEndpoints: badhost:1234
```

This query first finds every Cart error instead of assuming the endpoint in
advance. Locate the Valkey connection error in the results. The .NET logger
keeps the message template in `body` and records the actual endpoint as the
structured `attributes.valkeyEndpoints` field.

Suggested investigation:

1. The Services view identifies Cart as unhealthy.
2. The Cart logs identify the failed endpoint as `badhost:1234`.
3. `valkey-cli PING` proves that the real Valkey service is healthy.
4. `VALKEY_ADDR` proves the normal address is `valkey-cart:6379`.
5. The enabled `cartFailure` flag explains the contradiction: the failure path
   overrides the healthy address with `badhost:1234`.

Suggested diagnosis:

> This is not a Valkey outage. Cart was instructed to use a deliberately bad
> storage endpoint. The logs identify the failing dependency, while the Valkey
> health check and feature-flag state reveal the misconfiguration.

### 5.4 Follow the log into the trace

Copy the `traceId` from one of the Cart error-log results. In **Discover** →
**Traces**, replace `<TRACE_ID>` and run:

```text
source=otel-v1-apm-span-*
| where traceId = '<TRACE_ID>'
| where like(name, "%EmptyCart%") OR like(name, "%ResolveBoolean%")
| fields startTime, serviceName, name, `status.code`, spanId, parentSpanId, events
| sort startTime
```

Traces can arrive after their corresponding logs. If the query returns no
rows, wait up to approximately two minutes and refresh.

Open the trace detail or waterfall and follow this chain:

1. The Checkout client span `oteldemo.CartService/EmptyCart` fails.
2. The Cart server span `POST /oteldemo.CartService/EmptyCart` fails.
3. A child span calls `flagd.evaluation.v1.Service/ResolveBoolean`.
4. Expand **Events** on the Cart server span.
5. The `feature_flag.evaluation` event shows:
   - `feature_flag.key`: `cartFailure`
   - `feature_flag.result.variant`: `on`
   - `feature_flag.result.value`: `true`
6. The `exception` event shows `Grpc.Core.RpcException`,
   `FailedPrecondition`, and `Can't access cart storage`. A trace created by
   the rebuilt Cart image may also include `badhost:1234`.

The log tells you which endpoint failed. The trace explains why Cart used it:
the `cartFailure` feature flag selected the deliberate failure path during
`EmptyCart`.

## 6. Fix and prove recovery

Return to the Feature Flags page and set `cartFailure` to **off**.

Confirm that Valkey remains reachable:

```bash
docker compose exec -T valkey-cart valkey-cli PING
```

Complete another storefront purchase and show the order confirmation.

After 10–30 seconds:

1. Refresh the `cart` service page.
2. Refresh **Astronomy shop - service telemetry**.
3. Confirm that new Cart operations succeed.
4. Confirm that new error volume stops increasing.

Historical errors remain visible inside the selected time range. Narrow the
time range or compare timestamps to distinguish recovery traffic from the
incident.

## 7. Run a short load test

Keep `cartFailure`, `paymentFailure`, and `paymentUnreachable` **off**.

Open:

```text
http://localhost:8080/loadgen/
```

The repository normally starts five background users automatically. For the
live load test:

1. Stop the existing run if the Locust UI already shows active users.
2. Start **10 users** with a spawn rate of **2 users per second**.
3. Keep the configured host unchanged.
4. Run for two to three minutes.
5. Watch requests, failures, and response times in Locust.

At the same time, refresh:

- **Application Monitoring** → **Services**;
- **Astronomy shop - service telemetry**;
- the `cart` service details.

Show that:

- request rate increases;
- Cart and Checkout remain available;
- error volume remains stable after the fix;
- latency changes under load without reproducing the Cart failure.

Stop the load test after the demonstration, or return to the default five
background users.

## 8. Final checks

```bash
docker compose ps cart valkey-cart load-generator
docker compose exec -T valkey-cart valkey-cli PING
docker compose logs --tail=50 cart
```

End with:

> We began with a successful purchase and healthy service telemetry. We then
> introduced a Cart configuration fault, used service health and logs to
> identify the Valkey connection symptom, proved Valkey itself was healthy,
> found the bad feature-flag override, fixed it, and validated recovery under
> load.
