# Phase 2 — Securing the Application (Handover)

**Goal (from project spec §6.2):** Put WAF in front of the ALB and encrypt data in
transit — browser↔ALB (HTTPS) and app↔RDS (MySQL SSL).

**Naming rule:** every resource name / `Name` tag starts with `enpm818n-`, lowercase +
hyphens only.

**Phase 2 deliverables to prove (spec §6.2):**
1. WAF blocks malicious traffic (SQLi / XSS) — show a blocked request.
2. SSL/TLS certificate serving the site over HTTPS.
3. Encrypted DB connection between the web app and RDS.

---

## ✅ Implementation status (all code is on the `phase-2` branch)

| Item | File(s) | On `terraform apply` |
|---|---|---|
| WAF: managed (Common + SQLi) + custom rate rule (`FORWARDED_IP`) | `terraform/waf.tf` | **Live now** |
| WAF logging → `aws-waf-logs-enpm818n` | `terraform/waf.tf` | **Live now** |
| ACM cert (public + origin SANs) | `terraform/acm.tf` | **Gated** — `enable_https` |
| 443 HTTPS listener + 80→443 redirect | `terraform/alb_asg.tf` | **Gated** — `enable_https` |
| RDS SSL param group (`require_secure_transport`) | `terraform/rds.tf` | **Gated** — `enforce_db_ssl` |
| CA bundle + SSL `connect.php` | `scripts/setup-ami.sh` | Takes effect on next **AMI rebuild** (SSL is opportunistic, safe before enforcement) |

> **Scope note:** RDS **at-rest KMS** encryption and the **CloudWatch IAM instance profile** are owned by
> the `phase1` branch (the Phase 1 owner implemented both). They were removed from `phase-2` to avoid
> duplicate/conflicting resources. Phase 2 = **in-transit** security only (WAF, HTTPS, DB SSL).

### Two feature flags (default **off** so `apply` is safe today)

- **`enable_https`** — turn on once the domain is registered and the Route 53 zone exists.
  Also set `public_hostname`, `origin_hostname`, `route53_zone_id`.
  ```
  terraform apply -var enable_https=true \
    -var public_hostname=enpm818n-shop.click \
    -var origin_hostname=origin.enpm818n-shop.click \
    -var route53_zone_id=<ZONE_ID>
  ```
- **`enforce_db_ssl`** — turn on **after** rebuilding the AMI (so the SSL `connect.php` + CA are baked in),
  or the app loses DB access.
  ```
  terraform apply -var enforce_db_ssl=true
  ```

### Apply-time notes
- **Merge order `phase1 → phase-2 → phase-3`.** At-rest KMS + the IAM profile come from `phase1`;
  `phase-2` no longer touches them, so there are no duplicate-resource conflicts.
- **WAF rate rule uses `FORWARDED_IP`** (`X-Forwarded-For`) so it counts real client IPs behind CloudFront.
- **`SizeRestrictions_BODY`** (Common rule set) blocks bodies >8 KB — **test admin image uploads** after
  deploy; if they 403, uncomment the `rule_action_override` in `waf.tf` to set that sub-rule to `count`.
- **WAF logging** uses a CloudWatch log-resource-policy; adjust if your provider version complains.
- Not yet `terraform validate`'d against AWS — run `terraform plan` before `apply`.

---

## 🚀 Deployer runbook — whoever has AWS access, do in order

**Prereqs:** AWS CLI configured with deploy permissions for VPC/EC2/RDS/WAF/ACM/IAM/CloudWatch/S3;
the `phase-2` branch checked out; working in `terraform/`.

**Step 0 — Register the domain (this is what blocks HTTPS).**
In the shared account: **Route 53 → Registered domains → Register** a cheap domain (spec suggests
`.click`, e.g. `enpm818n-shop.click`). It auto-creates a **hosted zone** — note its **Zone ID**.
Needs the account owner / billing approval. *(Skip only if the team already owns a domain.)*

**Step 1 — Baseline apply** (WAF + RDS KMS + IAM profile go live; HTTPS & DB-SSL stay off):
```
terraform init
terraform plan -out tf.plan      # REQUIRED: this code was not validate'd against AWS
terraform apply tf.plan
```
- Expect the **RDS to be replaced** (KMS can't be added in place) — fine pre-demo, endpoint is unchanged.
- If you get IAM `EntityAlreadyExists`, import the existing profile/role (see Apply-time notes above).

**Step 2 — Rebuild the custom AMI** so instances pick up the SSL `connect.php` + CA bundle:
- Launch a temp Ubuntu instance, run `scripts/setup-ami.sh` as root, then create an image named
  **`enpm818n-ecommerce-ami`** from it (the launch template auto-selects the newest AMI of that name).
- Start an **ASG instance refresh** (or terminate instances) so new ones boot from the new AMI.

**Step 3 — Turn on HTTPS** (now that the domain exists):
```
terraform apply -var enable_https=true \
  -var public_hostname=enpm818n-shop.click \
  -var origin_hostname=origin.enpm818n-shop.click \
  -var route53_zone_id=<ZONE_ID>
```
Then in Route 53 add an **A/ALIAS** record: `enpm818n-shop.click` → the ALB (temporary, for the Phase 2 demo).

**Step 4 — Enforce DB SSL** (AMI now has the SSL `connect.php`):
```
terraform apply -var enforce_db_ssl=true
```
Reboot the RDS instance if prompted so the parameter group takes effect.

**Step 5 — Capture the three proofs** (see next section) and fill in the **Phase 3 inputs** table at the bottom.

> Tip: to keep the flags on across applies, put them in a **`terraform.tfvars`** (already git-ignored)
> instead of repeating `-var` each time.

---

## 📸 Demo proof to capture (the three spec §6.2 deliverables)

Do these **after** deployment. macOS screenshot keys: `Cmd+Shift+4` (region), `Cmd+Shift+4` then `Space` (window).

**1. WAF blocks a SQLi/XSS attack (403)**
- In a browser, hit the live site with a payload:
  `https://enpm818n-shop.click/?id=1' OR '1'='1`  or  `https://enpm818n-shop.click/?q=<script>alert(1)</script>`
  → a **403 Forbidden** page. Screenshot it.
- Console: **WAF & Shield → Web ACLs → `enpm818n-waf` → Sampled requests** (or **CloudWatch → Log groups
  → `aws-waf-logs-enpm818n`**) showing the request with **action = BLOCK**. Screenshot.

**2. HTTPS padlock**
- Open `https://enpm818n-shop.click` → click the **padlock** → "Connection is secure" → view the
  certificate (issued by Amazon). Screenshot the padlock + cert.
- Show `http://enpm818n-shop.click` **redirecting** to `https://` (the 80→443 redirect).

**3. Encrypted DB connection**
- On an EC2 instance (SSH), connect to MySQL and run `SHOW STATUS LIKE 'Ssl_cipher';`
  → a **non-empty cipher** proves SSL. Screenshot the terminal.
- Optionally screenshot the RDS **parameter group** showing `require_secure_transport = 1`.

---

## What Phase 1 already gives you (your starting point)

- ALB `enpm818n-alb` with an **HTTP:80 listener only** → `terraform/alb_asg.tf`
- ALB security group **already allows 443 inbound** → `terraform/security_groups.tf` (no SG change needed)
- RDS MySQL `enpm818n-rds` (private subnets) → `terraform/rds.tf`
- App DB connection file → `app/includes/connect.php` (currently plaintext, no SSL)
- S3 backend + `us-east-1`, provider default tags → `terraform/providers.tf`
- `default_tags.Phase = "phase1"` — **bump to `phase2`** (or override) for new resources.

---

## Reference — what each Phase 2 piece does and how it's built

> The three Task sections below are **reference** (already implemented — see the status table above).
> They explain what each piece does, the design choices, and the proof to capture. You don't need to
> write this code; use them to understand and demo it.

## Task 1 — AWS WAF on the ALB  →  built in `terraform/waf.tf`

- [ ] `aws_wafv2_web_acl` — scope `REGIONAL`, default action `allow`.
- [ ] **Managed rule groups** (AWS Managed Rules):
  - [ ] `AWSManagedRulesCommonRuleSet` (covers XSS + general)
  - [ ] `AWSManagedRulesSQLiRuleSet` (SQL injection)
  - [ ] *(optional)* `AWSManagedRulesKnownBadInputsRuleSet`
- [ ] **At least one custom rule** (spec says "managed **and** custom rules") — e.g. a rate-based
      rule, or a byte-match/SQLi statement blocking a known pattern. Give it a clear name.
- [ ] `aws_wafv2_web_acl_association` → associate with `aws_lb.alb.arn`.
- [ ] **Logging to CloudWatch** (spec: "Monitor blocked requests using CloudWatch Logs"):
  - [ ] `aws_cloudwatch_log_group` named **`aws-waf-logs-enpm818n`** (WAF requires the
        `aws-waf-logs-` prefix) with short retention (1–3 days, cost).
  - [ ] `aws_wafv2_web_acl_logging_configuration` → log group ARN.
  - [ ] Enable `visibility_config` (CloudWatch metrics + sampled requests) on the ACL and each rule.
- [ ] Add outputs: web ACL ARN, log group name.

**Proof for report:** send a request like `?id=1' OR '1'='1` or `<script>alert(1)</script>`
→ get HTTP 403 from WAF; screenshot the blocked request in CloudWatch Logs / WAF sampled requests.

---

## Task 2 — HTTPS / TLS in transit (browser → ALB)

Touches `terraform/alb_asg.tf` (+ a cert, + a domain).

- [ ] **Domain** — register a low-cost domain (spec suggests `.click`) or use one the team
      already has. Needed for ACM DNS validation. **Decide who owns the domain / Route 53 zone.**
- [ ] **Lock two hostnames now** (final architecture: CloudFront is the public front door, ALB is its origin):
  - **Public** → CloudFront, e.g. `enpm818n-shop.click`
  - **Origin** → ALB, e.g. `origin.enpm818n-shop.click`
- [ ] **One cert, two SANs** — issue a single `aws_acm_certificate` (`enpm818n-cert`) in `us-east-1`
      covering **both** names above, `validation_method = "DNS"`. One cert serves the ALB now and
      CloudFront in Phase 3; nothing left to decide later. (Stack is already us-east-1, which is also
      where CloudFront requires its cert — no provider alias needed.)
- [ ] DNS validation records (`aws_route53_record`, one per SAN) + `aws_acm_certificate_validation`.
      *(If the domain isn't in Route 53, validate manually and import — note that in the report.)*
- [ ] **HTTPS:443 listener** on the ALB → `protocol = "HTTPS"`, `ssl_policy` (e.g.
      `ELBSecurityPolicy-TLS13-1-2-2021-06`), `certificate_arn`, forward to existing `enpm818n-tg`.
- [ ] **Redirect HTTP→HTTPS** — change the existing port-80 listener's default action from
      `forward` to a `redirect` (301 → 443). *(SG already allows 443.)*
- [ ] Point the **origin** hostname (`origin.enpm818n-shop.click`) at the ALB (A/ALIAS).
- [ ] For *your* Phase 2 demo, also point the **public** hostname at the ALB temporarily so you can
      show the padlock on `https://enpm818n-shop.click`. **Phase 3 re-points it to CloudFront.**
- [ ] Update `alb_url` output to `https://`.

> **Hostname migration (tell Phase 3):** In Phase 2 the ALB serves the public hostname directly
> (padlock proof). In Phase 3 the **public hostname moves to CloudFront**, and the ALB keeps only
> the **origin** hostname. The two-SAN cert already covers both, so no cert change is needed —
> only the DNS record for the public name flips from ALB → CloudFront.
>
> Spec §6.3 builds the CloudFront *distribution* in Phase 3 — that stays Phase 3. Phase 2 only
> needs HTTPS terminating at the ALB; the cert is provisioned here so Phase 3 just references its ARN.

**Proof:** browser padlock on `https://<domain>`, and HTTP auto-redirects to HTTPS.

---

## Task 3 — Encrypt app → RDS connection (SSL)

Touches `terraform/rds.tf`, `app/includes/connect.php`, and EC2 `user_data` in `alb_asg.tf`.

- [ ] **Force SSL on RDS:** create an `aws_db_parameter_group` (MySQL 8.0 family) with
      `require_secure_transport = 1`, attach it to `aws_db_instance.rds` (`parameter_group_name`).
- [ ] **CA bundle on the instance:** bake the RDS global CA
      (`rds-combined-ca-bundle.pem` / region bundle) into the AMI, or download it in `user_data`
      to a fixed path (e.g. `/etc/enpm818n/rds-ca.pem`).
- [ ] **App code:** update `app/includes/connect.php` to open the mysqli connection with SSL —
      `mysqli_ssl_set($con, null, null, '/etc/enpm818n/rds-ca.pem', null, null)` +
      `mysqli_real_connect(..., MYSQLI_CLIENT_SSL)`. Current file uses a plain `new mysqli(...)`
      with no SSL — that will **break** once `require_secure_transport` is on, so change both together.
      (It still reads host/user/pass from `/etc/enpm818n/db.env` written by user_data.)
- [ ] Verify: `SHOW STATUS LIKE 'Ssl_cipher';` on the app's connection returns a non-empty cipher.

**Proof:** `Ssl_cipher` non-empty, and a non-SSL connection attempt is rejected.

> RDS at-rest KMS encryption is Phase 1's item (check `storage_encrypted` is set on
> `aws_db_instance.rds` — it currently isn't; flag to the Phase 1 owner). Phase 2 = **in transit**.

---

## 📋 Submission requirements — what Phase 2 owes (spec §7 & §8)

Make sure these are covered so the group submission scores well:

- **Terraform IaC — grading 10%.** All `.tf` files are on `phase-2`; merge them into the submission
  branch and put the **GitHub repo link in the report**. Every resource uses the `enpm818n-` prefix.
- **Phase-wise deliverables — Phase 2 (part of the 30% execution).** WAF (managed + custom rule +
  CloudWatch logging), SSL/TLS via ACM (HTTPS + 80→443 redirect), DB encryption in transit (RDS SSL).
  Each must be **deployed and shown working**, not just coded.
- **Report chapter — part of 45%.** Write the Phase 2 section: what was built, the design choices
  (one cert / two SANs, rate-based custom WAF rule, KMS at rest), and the **three screenshots** from
  the Demo-proof section. **Update the architecture diagram** to show WAF → ALB and the TLS paths.
- **Live demo — 15%.** The app must be **running over HTTPS during the presentation**, and you should
  be ready to trigger a WAF block live. Every member presents their own contribution.
- **Cost analysis.** Note the Phase 2 cost adds: **WAF** has a small per-web-ACL + per-request charge;
  **WAF logging** retention is set to 3 days to keep it low; **ACM public certs are free**;
  **KMS** key is ~$1/mo. Mention these in the cost-analysis section (Cost Explorer / Budgets).

### Checklist before submission
- [ ] `phase-2` merged (PR opened + reviewed) and repo link in the report
- [ ] Deployer ran Steps 0–4; app reachable over HTTPS
- [ ] Three proof screenshots captured (WAF 403, padlock, `Ssl_cipher`)
- [ ] Phase 2 written up + architecture diagram updated
- [ ] Phase 3 inputs table below filled in (cert ARN, zone ID, hostnames)

## Decisions locked in Phase 2 (no open questions left for Phase 3)

These are decided here so Phase 3 inherits facts, not choices:

1. **Certs:** one ACM cert in us-east-1 with **two SANs** — public (CloudFront) + origin (ALB). No second cert.
2. **Hostnames:** public = CloudFront front door; origin = ALB. (Fill real names in the table below.)
3. **DB CA bundle:** **fetch in `user_data`** (self-contained; no dependency on the AMI owner).
4. **Custom WAF rule:** _team picks_ — default to a **rate-based rule** unless the team wants a specific pattern.
5. **Apply ordering:** handled in code via `aws_acm_certificate_validation` dependency (not a manual step).

Only true external dependency: **domain registration needs the shared-account owner's approval** (billing).

---

## Phase 3 inputs — hand these over (fill in once built)

| Input | Value | Where Phase 3 uses it |
|---|---|---|
| Public hostname | `enpm818n-shop.click` *(confirm)* | CloudFront alias + SNS-verified domain |
| Origin hostname | `origin.enpm818n-shop.click` *(confirm)* | CloudFront ALB origin (HTTPS) |
| Route 53 hosted zone ID | `________` | Add CloudFront alias A/ALIAS record |
| **ACM cert ARN (us-east-1)** | `arn:aws:acm:us-east-1:…` | Attach to the CloudFront distribution |
| ALB DNS name | `enpm818n-alb-….elb.amazonaws.com` | Fallback origin reference |
| WAF web ACL ARN | `arn:aws:wafv2:…` | (Optional) if WAF is also fronted on CloudFront |

**Phase 3 action after handover:** flip the **public** hostname's DNS record from ALB → CloudFront
(origin record stays on the ALB). Cert already covers both names — no cert work in Phase 3.
