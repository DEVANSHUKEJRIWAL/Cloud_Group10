# Phase 4 - Testing and Monitoring (Handover)

**Owner:** Subiksha · **Branch:** `phase-4` (built on top of `phase-3`) · **Spec:** 6.4

**Goal:** Stress test the shop until the ASG scales, watch RDS under heavy queries, put the
key metrics on a CloudWatch dashboard, log security events with CloudTrail, and analyze cost.

Phase 4 code is in **`terraform/monitoring.tf`** and three files in **`scripts/`**. No other
file was changed, so merging this branch won't conflict with anyone else's work.

---

## ✅ What's built

| Spec item | How | Resource(s) / file |
|---|---|---|
| Stress test with JMeter | 100 simulated shoppers for 15 min: home, products, category and brand filters, product details, search | `scripts/enpm818n-load-test.jmx`, `scripts/run-load-test.sh`, `scripts/search-terms.csv` |
| Monitor RDS under heavy queries | Search runs `LIKE '%term%'` on two columns every loop; RDS CPU, connections, IOPS and latency are on the dashboard | JMeter `06 Search` + dashboard |
| CloudWatch dashboard: CPU, error rates, request counts | ASG CPU/memory, instance count, ALB requests, 5xx error rate, response codes, latency, healthy hosts, RDS, WAF, alarm status (+ CloudFront when Phase 3 is on) | `enpm818n-dashboard` |
| CloudTrail | All regions, management events, log file validation; logs to a private encrypted S3 bucket and CloudWatch Logs | `enpm818n-cloudtrail` |
| Cost Explorer | Already enabled; monthly budget emails at 80% actual and 100% forecasted spend | `enpm818n-monthly-budget` ($25) |

**Extras:**
- `enpm818n-security-events` alarm: emails (through Phase 3's `enpm818n-alerts`) on denied
  write API calls or failed console logins, picked up from CloudTrail.
- The JMeter plan sends a random `X-Forwarded-For` IP per request so the Phase 2 rate rule
  doesn't block the test (see notes).

### Feature flag
- **`enable_monitoring`** (default **false**): nothing in `monitoring.tf` is created unless it's
  true, same as `enable_https` and `enable_cdn`.

### Variables (`terraform.tfvars`, already git-ignored)
```hcl
enable_monitoring = true
alert_email       = "<team email>" # same variable Phase 3 uses
```
Optional: `budget_limit_usd` (default 25), `cloudtrail_retention_days` (default 30),
`security_events_threshold` (default 1).

---

## 🚀 Deployer runbook (Phase 4 part)

Run these **after** the Phase 1, 2 and 3 apply, from `terraform/`.

1. `terraform init` then `terraform plan -out tf.plan`. Expect **14 new resources** and no
   changes to existing ones.
2. `terraform apply tf.plan`.
3. Open `terraform output dashboard_url`.

---

## 🔥 Stress test runbook

Needs JMeter 5.6+ (macOS: `brew install jmeter`). Run from the repo root.

1. **Smoke test** (5 users, 1 minute), should show 0% errors:
   ```bash
   bash scripts/run-load-test.sh "$(terraform -chdir=terraform output -raw alb_dns_name)" http 5 60
   ```
2. **Full run** (100 users, 15 minutes):
   ```bash
   bash scripts/run-load-test.sh "$(terraform -chdir=terraform output -raw alb_dns_name)"
   ```
   Use the ALB, not CloudFront, since CloudFront caching keeps load off EC2. With
   `enable_https=true`, use `origin.enpm818n-shop.click https` instead.
3. While it runs, watch the dashboard, `enpm818n-asg` → **Activity**, and the
   `enpm818n-cpu-high` alarm.
4. The HTML report is saved to `~/enpm818n-loadtest/<timestamp>/report/index.html`.

---

## 📸 Proof to capture

1. Dashboard during the load test (CPU spike, requests, instances 1 → 3).
2. `enpm818n-asg` Activity history showing the scale-out.
3. `enpm818n-cpu-high` in **In alarm** during the test.
4. Dashboard RDS widgets under load.
5. JMeter HTML report (errors %, response times, transactions per second).
6. CloudTrail trail details and the `AWSLogs/` files in its S3 bucket.
7. Cost Explorer cost by service, the budget, and the Reservations / Savings Plans recommendation pages.

---

## ⚠️ Notes for other phases

- **Phase 1:** the launch template doesn't have detailed monitoring on, so EC2 reports CPU only
  every 5 minutes and the ASG is slow to scale during the test. Adding this to
  `aws_launch_template.ec2` in `alb_asg.tf` fixes it (about $0.07 per instance per day):
  ```hcl
  monitoring {
    enabled = true
  }
  ```
- **Phase 2:** `enpm818n-rate-limit` counts by `X-Forwarded-For`, which clients can set, so
  rotating fake IPs gets around it (the JMeter plan does this on purpose). Worth a line in
  Lessons Learned.

---

## 💰 Cost notes

- **Dashboard:** free (first 3 dashboards are free).
- **CloudTrail:** the first trail's management events are free; logs expire after 30 days.
- **Security alarm + metric filter:** about $0.40 per month.
- **Budgets:** free.

**RI / Savings Plans recommendations:**
- **RDS Reserved Instance** for the database, since it runs 24/7 and Savings Plans don't cover RDS.
- **Compute Savings Plan** for the 1 baseline EC2 instance; the 2 burst instances stay On-Demand.
- Cost Explorer's own recommendations will likely be empty because the stack is destroyed
  nightly and there isn't enough steady usage history.
