# VVI AWS Cloud Day Bolivia 2026 — Storefront and Agent Evaluation Demo

This runbook delivers a 20–25 minute live demonstration using the
OpenTelemetry Astronomy Shop storefront included in this repository. The
audience will:

1. Browse the storefront and complete a successful purchase.
2. Inspect the purchase across services, traces, logs, and dashboards.
3. Break the payment service with a controlled feature flag.
4. Reproduce a failed checkout.
5. Find the failing service and error in OpenSearch Dashboards.
6. Turn off the fault and prove that purchases work again.
7. Show LLM-as-judge helpfulness scores attached to AI agent traces.

## Why `docker compose up -d` did not create the storefront

The storefront and LLM evaluator are intentionally optional. In a fresh
checkout, their include lines are commented. For this combined demo, `.env`
must contain:

```env
INCLUDE_COMPOSE_EXAMPLES=docker-compose.examples.yml
INCLUDE_COMPOSE_OTEL_DEMO=docker-compose.otel-demo.yml
INCLUDE_COMPOSE_AGENT_EVAL_LLM=docker-compose.agent-eval-llm.yml
```

The examples overlay is required because the LLM evaluator scores recent
travel-planner, weather-agent, and events-agent traces. It does not evaluate
storefront purchases.

The storefront adds approximately 1.9 GB of container memory, and the LLM
evaluator has a 512 MB limit. Allocate at least 8 GB of RAM to Docker Desktop
for the combined stack.

## Demo story

> A customer buys an item from an online store. The request crosses the
> frontend, cart, checkout, payment, shipping, currency, email, Kafka, and
> accounting services. We then force every payment charge to fail. The
> storefront reports a failed checkout, and OpenSearch shows where the failure
> originated and how it propagated. We restore the payment service and verify a
> successful purchase with a fresh trace.

## Architecture

```text
Customer browser
      |
      v
frontend-proxy :8080
      |
      v
frontend
      |
      +--> product-catalog --> PostgreSQL
      +--> recommendation
      +--> cart -------------> Valkey
      +--> currency
      +--> shipping ---------> quote
      |
      v
checkout
      |
      +--> cart
      +--> currency
      +--> product-catalog
      +--> shipping
      +--> payment       <---- controlled incident
      +--> email
      +--> Kafka --> accounting / fraud-detection

All instrumented services
      |
      +-- OTLP --> OpenTelemetry Collector
                       |
                       +--> Data Prepper --> OpenSearch
                       |                       |
                       |                       +--> Traces
                       |                       +--> Logs
                       |                       +--> Application Map
                       |
                       +--> Cortex metrics
```

## Suggested timing

| Section | Time |
|---|---:|
| Storefront and architecture | 3 minutes |
| Successful purchase | 4 minutes |
| Observability walkthrough | 6 minutes |
| Break payment and diagnose | 7 minutes |
| Fix and prove recovery | 4 minutes |
| Optional agent evaluation | 2 minutes |

---

## 1. Enable the storefront and LLM evaluator

Run commands from the repository root:

```bash
cd /Users/rberoj/Code/GitHub/opensearch/opensearch-observability-stack
```

### 1.1 Confirm `.env`

Keep all three include lines enabled:

```env
INCLUDE_COMPOSE_EXAMPLES=docker-compose.examples.yml
INCLUDE_COMPOSE_OTEL_DEMO=docker-compose.otel-demo.yml
INCLUDE_COMPOSE_AGENT_EVAL_LLM=docker-compose.agent-eval-llm.yml
```

The current checkout is already configured this way. Do not disable
`INCLUDE_COMPOSE_EXAMPLES`; the LLM evaluator only targets traces from those
agent services.

Do not run `source .env`. This is a Docker Compose environment file, not a
shell script.

### 1.2 Export AWS credentials for the Bedrock judge

The LLM evaluator uses Amazon Bedrock and requires AWS credentials with
permission to invoke the configured judge model. The Compose service does not
mount `~/.aws`; export credentials into the terminal that starts Compose:

```bash
eval "$(aws configure export-credentials --profile default --format env)"
export AWS_REGION=us-west-2
aws sts get-caller-identity
```

Do not write AWS access keys or session tokens into `.env` or commit them.

Set the tested judge model in `.env`:

```env
EVAL_JUDGE_MODEL=global.anthropic.claude-sonnet-4-6
```

The repository's older fallback,
`us.anthropic.claude-sonnet-4-20250514-v1:0`, may be listed as `ACTIVE` but
Bedrock can reject invocation because the provider now classifies the
underlying model as legacy.

### 1.3 Verify Bedrock model access

First list the active Anthropic inference profiles visible to the current
identity:

```bash
aws bedrock list-inference-profiles \
  --profile default \
  --region us-west-2 \
  --type-equals SYSTEM_DEFINED \
  --query "inferenceProfileSummaries[?status=='ACTIVE' && contains(inferenceProfileId, 'anthropic')].[inferenceProfileId,inferenceProfileName,status]" \
  --output table
```

An `ACTIVE` result only confirms that the profile is discoverable. It does not
guarantee that the current identity can invoke it. Test the exact model with a
small request:

```bash
MODEL_ID=global.anthropic.claude-sonnet-4-6

aws bedrock-runtime converse \
  --profile default \
  --region us-west-2 \
  --model-id "$MODEL_ID" \
  --messages '[{"role":"user","content":[{"text":"Reply only OK"}]}]' \
  --inference-config '{"maxTokens":4,"temperature":0}' \
  --query 'output.message.content[0].text' \
  --output text
```

Expected output:

```text
OK
```

This request can incur a very small Bedrock charge. Common failures:

| Error | Meaning |
|---|---|
| `AccessDeniedException` | IAM, SCP, model-access, or region policy prevents invocation |
| `ResourceNotFoundException` mentioning `Legacy` | The model is discoverable but retired for new or inactive use; choose a current profile |
| `ValidationException` | The selected model requires a different model or inference-profile ID |
| Credential expiration | Export fresh credentials and recreate the evaluator container |

Do not bulk-invoke every listed profile to test access; that creates unnecessary
model calls and cost. Test only the judge model you plan to use.

### 1.4 Verify that Compose sees both workloads

Before starting containers:

```bash
docker compose config --services \
  | grep -E '^(frontend-proxy|frontend|cart|checkout|payment|flagd|flagd-ui|load-generator|example-travel-planner|example-agent-eval-canary-llm)$'
```

Expected services include:

```text
cart
checkout
frontend
frontend-proxy
load-generator
payment
flagd
flagd-ui
example-travel-planner
example-agent-eval-canary-llm
```

If those names do not appear, confirm that the
`INCLUDE_COMPOSE_OTEL_DEMO`, `INCLUDE_COMPOSE_EXAMPLES`, and
`INCLUDE_COMPOSE_AGENT_EVAL_LLM` lines are enabled and spelled exactly as
shown.

### 1.5 Start the complete stack

The first run downloads many images, so do this well before the presentation:

```bash
docker compose pull
docker compose up -d --build
```

The Cart service is built locally as
`observability-stack-cart:2.2.0-valkey`. The build fetches the exact upstream
OpenTelemetry Demo 2.2.0 commit and applies the repository's Valkey wording
patch. Consequently, the first build also requires access to GitHub and NuGet.

Run this in the same terminal where the AWS credentials were exported. If the
temporary credentials expire, export fresh credentials and recreate the
evaluator:

```bash
eval "$(aws configure export-credentials --profile default --format env)"
export AWS_REGION=us-west-2
docker compose up -d --force-recreate example-agent-eval-canary-llm
```

Do not use `docker compose down -v`; that would delete stored OpenSearch,
Cortex, Alertmanager, and feature-flag data.

### 1.6 Wait for the services

```bash
docker compose ps \
  frontend-proxy frontend cart checkout payment flagd flagd-ui load-generator \
  example-travel-planner example-agent-eval-canary-llm
```

Wait until all are running. Kafka and the Java services can take longer during
their first startup.

Test the public routes:

```bash
http --check-status --ignore-stdin --body GET http://localhost:8080/ >/dev/null \
  && echo "Storefront is ready"

http --check-status --ignore-stdin --body GET http://localhost:8080/feature >/dev/null \
  && echo "Feature Flags is ready"

http --check-status --ignore-stdin --body GET http://localhost:8080/loadgen/ >/dev/null \
  && echo "Load Generator is ready"
```

If the storefront is not ready:

```bash
docker compose logs --tail=100 frontend-proxy frontend
docker compose logs --tail=100 checkout payment
docker compose logs --tail=100 kafka
```

Check the LLM evaluator:

```bash
docker compose logs --tail=100 example-agent-eval-canary-llm
```

Expected startup messages include:

```text
LLM eval canary started
OpenSearch is ready
```

It may initially report `No recent traces`; the agent canary will generate
eligible traces.

### 1.7 Confirm background traffic

The load generator starts automatically with five simulated users:

```bash
docker compose logs --tail=30 load-generator
```

Open its UI:

```text
http://localhost:8080/loadgen/
```

Background traffic ensures that the dashboards and Application Map are already
populated before the live demonstration.

### 1.8 Resource check

```bash
docker stats --no-stream
```

If containers are being killed or continuously restarted, increase Docker
Desktop memory to at least 8 GB.

---

## 2. Prepare the presentation

### 2.1 Open these browser tabs

1. Storefront — `http://localhost:8080/`
2. Feature Flags — `http://localhost:8080/feature`
3. Load Generator — `http://localhost:8080/loadgen/`
4. OpenSearch Dashboards — `http://localhost:5601`
5. APM Services
6. Application Map
7. Discover Traces
8. Discover Logs
9. Agent Traces
10. Observability Pipeline Health dashboard

### 2.2 Find the generated OpenSearch workspace

The workspace ID is generated at initialization. Print the current overview
URL:

```bash
docker compose logs --no-color opensearch-dashboards-init 2>&1 \
  | sed -n 's/.*OpenSearch Dashboards: //p' \
  | tail -1 \
  | sed $'s/\033\\[[0-9;]*m//g'
```

Retrieve the login values from `.env` before screen sharing:

```bash
grep -E '^OPENSEARCH_(USER|PASSWORD)=' .env
```

Do not expose the password to the audience.

Inside the Observability workspace, pre-open:

- **Observability** → **Application Monitoring** → **Services**
- **Observability** → **Application Monitoring** → **Application Map**
- **Discover** → **Traces**
- **Discover** → **Logs**
- **Agent Traces**
- **Dashboards** → **Observability Pipeline Health**
- **Dashboards** → **OpenSearch Cluster Health**

Set the time range to **Last 15 minutes** and enable auto-refresh at about 10
seconds where available.

### 2.3 Reset the faults before the demo

Open:

```text
http://localhost:8080/feature
```

Set all of these flags to **off**:

- `cartFailure`
- `paymentFailure`
- `paymentUnreachable`

`cartFailure` deliberately makes Cart use an unreachable storage address. If
it remains enabled, an otherwise healthy Valkey container can coexist with
the expected Cart error `Wasn't able to connect to Valkey`.

The feature UI writes to:

```text
docker-compose/opentelemetry-demo/src/flagd/demo.flagd.json
```

Flag state can survive container restarts because this directory is mounted
into both `flagd` and the feature UI. Always confirm the flags before presenting.

### 2.4 Warm up the dashboards

Leave the load generator running for at least three to five minutes. The raw
traces arrive quickly, but Application Map and service RED metrics are
windowed and may take longer to populate.

Confirm telemetry ingestion:

```bash
docker compose logs --tail=30 otel-collector
docker compose logs --tail=30 data-prepper
```

### 2.5 Verify the LLM evaluator

```bash
docker compose ps example-agent-eval-canary-llm
docker compose logs --tail=100 example-agent-eval-canary-llm
```

The evaluator polls recent travel-planner, weather-agent, and events-agent
traces. It emits one `helpfulness` evaluation span per eligible trace and
deduplicates traces it has already scored.

The deterministic evaluator from the examples overlay also remains enabled.
It adds `span_coverage`, `error_free`, `tool_call_success_rate`, and
`tool_diversity` scores without calling Bedrock.

---

## 3. Demonstrate the healthy storefront

### 3.1 Introduce the application

Open:

```text
http://localhost:8080/
```

Suggested narration:

> This is the OpenTelemetry Astronomy Shop, a polyglot microservices
> application. The purchase journey crosses services written in several
> languages. Every request emits traces, metrics, and logs through the same
> OpenTelemetry pipeline into OpenSearch.

### 3.2 Complete a successful purchase

1. Select any product on the home page.
2. Select **Add to Cart**.
3. Open the cart.
4. Select **Checkout**.
5. Complete any required customer, address, and payment fields.
6. Select **Place Order**.
7. Keep the order confirmation visible.

Point out that this is a real distributed transaction, not a static page or
pre-recorded telemetry.

### 3.3 Explain the business path

```text
Browser
  → frontend-proxy
  → frontend
  → cart
  → checkout
      → product-catalog
      → currency
      → shipping
      → payment
      → email
      → Kafka
```

The business question is simple: **Can a customer complete a purchase?**

---

## 4. Show the healthy transaction in OpenSearch

Allow approximately 10–30 seconds for batching and indexing, then refresh the
OpenSearch pages.

### 4.1 APM Services

Open **Application Monitoring** → **Services**.

Show:

- the storefront service catalog;
- throughput for the active services;
- average P99 latency;
- failure ratio;
- runtime languages in the service attributes.

Select `checkout` and show its:

- **Overview** KPIs;
- **Operations**;
- **Dependencies**;
- correlated spans and logs.

Suggested narration:

> The Services view summarizes RED signals: request rate, errors, and duration.
> We can start from customer impact and drill into an operation or dependency
> without knowing the trace ID in advance.

### 4.2 Application Map

Open **Application Monitoring** → **Application Map**.

Locate:

```text
frontend → checkout → payment
```

Select the `checkout` and `payment` nodes to show:

- request volume;
- P50, P90, and P99 latency;
- errors and faults;
- links to traces and service details.

### 4.3 Discover Traces

Open **Discover** → **Traces**.

Use this PPL query to focus on the critical purchase path:

```text
source=otel-v1-apm-span-*
| where serviceName = 'checkout' OR serviceName = 'payment'
| fields startTime, traceId, spanId, parentSpanId, serviceName, name,
         `status.code`, durationInNanos
| sort - startTime
| head 100
```

Open a recent successful checkout trace and show:

- the end-to-end trace waterfall;
- the parent/child service calls;
- checkout calling payment;
- successful span status;
- operation duration.

### 4.4 Discover Logs

From the trace details, use **View related logs** if available. This preserves
the trace context automatically.

Alternatively, use:

```text
source=logs-otel-v1-*
| where `resource.attributes.service.name` = 'checkout'
| fields `@timestamp`, severityText, body,
         `resource.attributes.service.name`, traceId, spanId
| sort - `@timestamp`
| head 100
```

### 4.5 Platform health

Briefly open:

- **Observability Pipeline Health**
- **OpenSearch Cluster Health**

Explain that the observability platform is healthy before the application
incident. This lets the audience distinguish an application failure from a
telemetry-pipeline failure.

### 4.6 Optional: show an LLM-as-judge agent evaluation

This is a separate companion demonstration. The LLM evaluator scores agent
traces, not storefront purchase traces.

Set the agent traffic to a clean scenario:

```bash
http --check-status --ignore-stdin --body POST http://localhost:8085/config \
  preset=all_clean enabled:=true \
  | python3 -m json.tool
```

Generate a fresh agent trace:

```bash
http --check-status --ignore-stdin --body POST http://localhost:8003/plan \
  destination="La Paz" origin="Santa Cruz" \
  | python3 -m json.tool
```

Watch the evaluator until it reports a scored trace:

```bash
docker compose logs -f example-agent-eval-canary-llm
```

Stop following logs with `Control-C` after a message similar to:

```text
Scored <trace-id> → <score> <label>
```

The polling interval defaults to 60 seconds. Then open **Agent Traces** and
inspect the new travel-planner trace. The `helpfulness` evaluation span should
appear as a child of the evaluated `invoke_agent` span.

To query the score directly:

```text
source=otel-v1-apm-span-*
| where `attributes.gen_ai.operation.name` = 'evaluation'
| where `attributes.gen_ai.evaluation.name` = 'helpfulness'
| fields startTime, traceId, parentSpanId,
         `attributes.gen_ai.evaluation.score.value`,
         `attributes.gen_ai.evaluation.score.label`,
         `attributes.gen_ai.evaluation.explanation`
| sort - startTime
| head 100
```

Suggested narration:

> Infrastructure observability tells us whether the agent was fast and
> error-free. The evaluation span adds a quality signal: whether an LLM judge
> considered the final response helpful. Both signals are attached to the same
> trace and stored in OpenSearch.

---

## 5. Break the payment service

The repository includes purpose-built OpenFeature/flagd failure controls. Use
`paymentFailure` rather than killing a container: the service stays
instrumented and records the exact failure, producing a better diagnostic
trace.

### 5.1 Enable a 100% payment failure

Open:

```text
http://localhost:8080/feature
```

Find `paymentFailure`, select the **100%** variant, and apply or save the change
if prompted.

Do not enable `paymentUnreachable` at the same time. Keeping one fault active
makes the root cause unambiguous.

Suggested narration:

> We are introducing a controlled production incident. The payment service
> will reject every charge, while the rest of the storefront and the
> observability pipeline remain available.

### 5.2 Reproduce customer impact

Return to the storefront:

1. Add a product to the cart.
2. Proceed to checkout.
3. Select **Place Order**.
4. Show that checkout fails instead of displaying an order confirmation.
5. Repeat once if needed to make the audience-visible behavior clear.

The background load generator also exercises checkout, so failed traces will
continue to accumulate while the flag is enabled.

### 5.3 State the incident

> Customers can browse and add products to their carts, but they cannot
> complete purchases. We need to determine which service is failing and why.

Wait approximately 10–30 seconds, then refresh Discover Traces. APM aggregates
and the Application Map can take longer than raw trace data.

---

## 6. Find the error

### 6.1 Detect the affected services

Open **Application Monitoring** → **Services**.

1. Set the time range to **Last 5 minutes**.
2. Refresh.
3. Inspect **Top services by fault rate**.
4. Look for increased failures in `checkout` and `payment`.
5. Open `checkout`.
6. Check the **Dependencies** tab for the payment dependency.

If the aggregate view has not updated yet, continue immediately with raw
traces.

### 6.2 Find error spans

Open **Discover** → **Traces** and run:

```text
source=otel-v1-apm-span-*
| where `status.code` = 2
| where serviceName = 'checkout' OR serviceName = 'payment'
| fields startTime, traceId, spanId, parentSpanId, serviceName, name,
         `status.code`, durationInNanos
| sort - startTime
| head 100
```

Select the newest failed checkout and copy its `traceId`.

### 6.3 Reconstruct the failed transaction

Replace `<TRACE_ID>`:

```text
source=otel-v1-apm-span-*
| where traceId = '<TRACE_ID>'
| fields startTime, spanId, parentSpanId, serviceName, name,
         kind, `status.code`, durationInNanos
| sort startTime
```

Open the trace detail waterfall and follow the failing branch:

```text
frontend
  → checkout
      → payment
```

Inspect the payment span details for:

- error status;
- exception event;
- exception type;
- exception message;
- RPC or network attributes;
- feature-flag attributes, when emitted by the service.

### 6.4 Correlate the logs

From the failed trace, select **View related logs**, or run:

```text
source=logs-otel-v1-*
| where traceId = '<TRACE_ID>'
| fields `@timestamp`, severityText, body,
         `resource.attributes.service.name`, traceId, spanId
| sort `@timestamp`
```

If no log is attached to that exact trace, query recent payment errors:

```text
source=logs-otel-v1-*
| where `resource.attributes.service.name` = 'payment'
| where severityText = 'ERROR'
| fields `@timestamp`, severityText, body, traceId, spanId
| sort - `@timestamp`
| head 100
```

### 6.5 Confirm visually in the Application Map

Open **Application Map** and:

1. Set the time range to the incident window.
2. Refresh.
3. Filter **Fault Rate (5xx)** to the highest available bucket if applicable.
4. Select `checkout`.
5. Inspect the dependency path to `payment`.
6. Use **View traces** to return to the failing spans.

The map is generated in windows and can lag behind Discover Traces. Treat the
raw trace as the immediate source of truth.

### 6.6 Present the diagnosis

```text
Customer symptom: Checkout cannot complete
Entry service:     frontend
Failed workflow:   checkout
Root cause:        payment charge failure
Evidence:          payment error span and correlated checkout trace/logs
Platform status:   Collector, Data Prepper, OpenSearch, and Dashboards healthy
```

Suggested narration:

> The frontend is only where the customer observes the error. The trace shows
> that checkout called payment, payment failed the charge, and checkout
> propagated that failure. We found the root cause without searching every
> container independently.

The demo alert rules included with this repository are tuned as pipeline
canaries and can fire during normal traffic. Do not use their firing state as
proof of this specific incident; use the failed customer journey, traces,
service RED signals, and logs.

---

## 7. Fix the issue

### 7.1 Restore payment

Return to:

```text
http://localhost:8080/feature
```

Set `paymentFailure` back to **off**. Confirm that `paymentUnreachable` also
remains **off**.

Suggested narration:

> We have identified the payment fault and rolled back the faulty behavior.
> Now we need to validate recovery from the customer's perspective and in
> telemetry.

### 7.2 Prove customer recovery

Return to the storefront:

1. Add a product to the cart.
2. Proceed to checkout.
3. Place the order.
4. Confirm that an order confirmation is displayed.

Customer success is the primary recovery signal.

### 7.3 Prove telemetry recovery

After approximately 10–30 seconds:

1. Refresh **Discover Traces**.
2. Open the newest checkout trace.
3. Confirm the checkout and payment spans are successful.
4. Compare the successful trace with the failed incident trace.
5. Refresh the `checkout` service details.
6. Confirm that new requests are healthy.

Historical error traces remain visible until they leave the selected time
range. This is expected and preserves the incident record. Compare timestamps
or narrow the time range when showing recovery.

Suggested closing statement:

> We started from a real failed purchase, used service health to identify the
> affected workflow, followed one distributed trace to payment, inspected the
> error and related logs, restored the service, and proved recovery with a
> successful order and a clean trace.

---

## 8. Backup incident if the Feature Flags UI is unavailable

Use this only as a fallback. Stopping the payment container simulates a hard
service outage:

```bash
docker compose stop payment
```

Attempt checkout, then diagnose the checkout client span that reports the
unreachable payment dependency.

Restore the service:

```bash
docker compose start payment
docker compose ps payment
```

Wait for it to start, then complete another purchase. The feature-flag scenario
is preferred because the payment service remains instrumented and produces
richer evidence.

---

## 9. Troubleshooting

### Storefront does not exist after `docker compose up -d`

```bash
grep '^INCLUDE_COMPOSE_OTEL_DEMO=' .env
docker compose config --services | grep frontend-proxy
```

The first command must show:

```env
INCLUDE_COMPOSE_OTEL_DEMO=docker-compose.otel-demo.yml
```

### Storefront returns 503

```bash
docker compose ps frontend-proxy frontend
docker compose logs --tail=100 frontend-proxy frontend
```

Wait for frontend dependencies to finish starting, then retry.

### Checkout fails before the planned incident

1. Set `cartFailure` to **off**.
2. Set `paymentFailure` to **off**.
3. Set `paymentUnreachable` to **off**.
4. Check `checkout`, `payment`, `cart`, and `shipping`.

```bash
docker compose ps checkout payment cart shipping
docker compose logs --tail=100 checkout payment
```

### Cart says it cannot connect even though Valkey is healthy

First prove that the actual Valkey service is available:

```bash
docker compose ps cart valkey-cart
docker compose exec -T valkey-cart valkey-cli PING
```

Expected response:

```text
PONG
```

Then check `cartFailure` in `http://localhost:8080/feature`. When that flag is
**on**, Cart intentionally connects to `badhost:1234`; the connection error is
the simulated incident, not evidence that `valkey-cart` is down. Set the flag
to **off** to restore normal Cart operations.

In **Discover** → **Logs**, start with all Cart errors instead of assuming the
bad endpoint in advance:

```text
source=logs-otel-v1-*
| where `resource.attributes.service.name` = 'cart'
| where `severityText` = 'Error'
| fields time, severityText, body, `attributes.valkeyEndpoints`, traceId, spanId
| sort - time
| head 100
```

Locate the Valkey connection error in the results. Its message template remains
in `body`; the actual endpoint is stored in `attributes.valkeyEndpoints`.

Copy the `traceId` from that log result, open **Discover** → **Traces**, replace
`<TRACE_ID>`, and run:

```text
source=otel-v1-apm-span-*
| where traceId = '<TRACE_ID>'
| where like(name, "%EmptyCart%") OR like(name, "%ResolveBoolean%")
| fields startTime, serviceName, name, `status.code`, spanId, parentSpanId, events
| sort startTime
```

If the trace is not present yet, wait up to approximately two minutes and
refresh. Trace ingestion has a longer processing delay than log ingestion.

In the trace detail or waterfall, follow the failed Checkout
`oteldemo.CartService/EmptyCart` span into the failed Cart
`POST /oteldemo.CartService/EmptyCart` span. Expand the Cart span's **Events**:

- `feature_flag.evaluation` should show `cartFailure`, variant `on`, and value
  `true`.
- `exception` should show `Grpc.Core.RpcException`, `FailedPrecondition`, and
  `Can't access cart storage`. New traces from the rebuilt Cart image may also
  include `badhost:1234`.
- The `flagd.evaluation.v1.Service/ResolveBoolean` child span shows where Cart
  evaluated the flag.

This connects the symptom to its cause: the log identifies the bad endpoint,
while the trace proves that the enabled feature flag selected the deliberate
Cart failure path.

If an older Cart container still says `Wasn't able to connect to redis`,
rebuild the locally patched image and replace only Cart:

```bash
docker compose build cart
docker compose up -d --no-deps --force-recreate cart
docker compose logs --tail=100 cart
```

Verify the new image and messages:

```bash
docker inspect cart --format '{{.Config.Image}}'
docker compose logs --tail=200 cart \
  | grep -E 'Successfully connected to Valkey|Wasn.t able to connect to Valkey'
```

Expected image:

```text
observability-stack-cart:2.2.0-valkey
```

The application still uses the `StackExchange.Redis` client library because
Valkey is protocol-compatible. That internal dependency name does not mean the
runtime data store is Redis.

### Feature flag does not take effect

```bash
docker compose logs --tail=100 flagd flagd-ui
docker compose restart flagd
```

Refresh the storefront and reproduce the transaction again.

### Traces are not visible

```bash
docker compose logs --tail=100 otel-collector
docker compose logs --tail=100 data-prepper
docker compose logs --tail=30 load-generator
```

Then:

1. Verify the dashboard time range includes now.
2. Wait 10–30 seconds.
3. Refresh Discover Traces.
4. Use raw traces before waiting for Application Map aggregation.

### LLM evaluator is not producing helpfulness scores

```bash
docker compose ps example-agent-eval-canary-llm
docker compose logs --tail=200 example-agent-eval-canary-llm
```

If the logs show `No recent traces`, confirm the agent examples are running and
send the travel-planner request from section 4.6.

If the logs show `eval_err`, verify:

1. The AWS credentials have not expired.
2. The identity can invoke the configured Bedrock model.
3. `AWS_REGION` is set to a supported region.
4. The model ID is available to the account.

If the logs show:

```text
eval_err:ResourceNotFoundException
```

run the invocation test from section 1.3. If Bedrock reports that the model is
marked `Legacy`, confirm `.env` contains:

```env
EVAL_JUDGE_MODEL=global.anthropic.claude-sonnet-4-6
```

Refresh temporary credentials and recreate only the evaluator:

```bash
eval "$(aws configure export-credentials --profile default --format env)"
export AWS_REGION=us-west-2
aws sts get-caller-identity
docker compose up -d --force-recreate example-agent-eval-canary-llm
```

Verify recovery:

```bash
docker compose logs --tail=100 example-agent-eval-canary-llm
```

Successful cycles report `Scored <trace-id>` instead of
`eval_err:ResourceNotFoundException`.

### Storefront and agent services both appear in Application Map

This is expected because both workloads are intentionally enabled. Use the
service search or filters to focus on `frontend`, `checkout`, and `payment`
during the storefront incident. Use **Agent Traces** for the agent evaluation
segment.

### Containers restart due to memory pressure

Allocate at least 8 GB to Docker Desktop, then:

```bash
docker compose up -d
docker stats --no-stream
```

---

## 10. End-of-demo checklist

- [ ] `cartFailure` is **off**
- [ ] `paymentFailure` is **off**
- [ ] `paymentUnreachable` is **off**
- [ ] Payment container is running
- [ ] Load generator is running
- [ ] A final purchase succeeds
- [ ] A new successful checkout trace is visible
- [ ] Agent fault panel is set to **All Clean**
- [ ] Agent LLM evaluator is running
- [ ] Bedrock judge-model preflight returned `OK`
- [ ] At least one `helpfulness` evaluation span is visible
- [ ] AWS credentials were exported only to the shell, not written to `.env`
- [ ] OpenTelemetry Collector and Data Prepper are healthy
- [ ] The stack remains running for audience questions
