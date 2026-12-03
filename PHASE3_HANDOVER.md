# Phase 3 — Content Delivery & Performance Optimization (Handover)

**Owner:** Heet · **Branch:** `phase-3` (built on top of `phase-2`) · **Spec:** §6.3

**Goal:** Put CloudFront in front of the site, serve static assets from S3, compress
responses, cache what's safe to cache, and alarm on latency and 5xx errors.

All Phase 3 code is in **`terraform/cdn.tf`**: variables, resources and outputs. No other
file was changed, so merging this branch won't conflict with anyone else's work.

---

## ✅ What's built

| Spec item (§6.3) | How | Resource(s) |
|---|---|---|
| CloudFront caches static assets | `/assets/*` behavior, AWS managed `CachingOptimized` (1 day) | `aws_cloudfront_distribution.cdn` (`enpm818n-cloudfront`) |
| S3 integrated with CloudFront | Private bucket with Origin Access Control (OAC), plus a bucket policy that only allows this distribution; assets uploaded by Terraform | `aws_s3_bucket.static` (`enpm818n-static-<acct>`), `aws_s3_object.static`, `aws_cloudfront_origin_access_control.s3` |
| GZIP compression | `compress = true` on every behavior; gzip + brotli enabled in the cache policies | distribution behaviors |
| Latency alarm > 500 ms | ALB `TargetResponseTime` average > 0.5 s, for 2 of 3 minutes | `enpm818n-latency-alb` |
| 5xx > 1% alarm + email | CloudFront `5xxErrorRate` > 1%, plus the same rule measured at the ALB with metric math; both send to SNS | `enpm818n-errorrates-cloudfront`, `enpm818n-errorrates-alb`, `enpm818n-alerts` |
| Cache policy for dynamic content | `enpm818n-dynamic-cache`: follows the app's Cache-Control headers, 60 s max, cache key = query string + `PHPSESSID` | `aws_cloudfront_cache_policy.dynamic` |

**Extras:**
- `enpm818n-normalize-path` CloudFront Function. Some pages link `./assets//js/...` with a double slash, which S3 would return as a 404; the function collapses `//` to `/`.
- `enpm818n-client-ip` CloudFront Function. It sends the real viewer IP to PHP as `Client-IP`. The cart is keyed by IP, and behind CloudFront the `X-Forwarded-For` header would include a changing edge IP and empty the cart.
- Uploaded images (`/admin/product_images/*`, `/admin/admin_images/*`, `/users_area/user_images/*`) are cached at the edge, but their origin is the ALB because the PHP app saves uploads to the EC2 disk.
- The S3 bucket is encrypted (SSE-S3), blocks all public access and refuses plain-HTTP requests.
- Route 53: `public_hostname` points to CloudFront (A and AAAA records) and `origin_hostname` points to the ALB. Both use `allow_overwrite`, so they take over records that were created by hand.
- `PriceClass_100` (cheapest edge locations) and HTTP/2 + HTTP/3.

### Feature flag
- **`enable_cdn`** (default **false**): nothing in Phase 3 is created unless this is true.
- If `enable_https=false`, CloudFront uses its own `*.cloudfront.net` certificate and connects to the ALB DNS name over HTTP. This mode works before the domain exists.
- If `enable_https=true` (the final setup), CloudFront uses the public hostname with the Phase 2 ACM certificate and connects to the origin hostname over HTTPS only.

### Variables (`terraform.tfvars`, already git-ignored)
```hcl
enable_cdn  = true
alert_email = "<team email for alarm notifications>"
# from Phase 2, for the final setup:
enable_https    = true
public_hostname = "enpm818n-shop.click"
origin_hostname = "origin.enpm818n-shop.click"
route53_zone_id = "<ZONE_ID>"
```
Optional: `cdn_price_class`, `latency_threshold_seconds` (default 0.5), `error_rate_threshold_percent` (default 1).

---

## 🚀 Deployer runbook (Phase 3 part)

Run these **after** the Phase 1 and Phase 2 apply, from `terraform/`.

1. `terraform init` then `terraform plan -out tf.plan`. Expect about 20 new resources and **no changes or replacements** to existing ones.
2. `terraform apply tf.plan`. CloudFront takes **about 5–15 minutes** to deploy.
3. **Confirm the SNS email** ("AWS Notification - Subscription Confirmation"). This has to be done again after every destroy and re-create.
4. Run `terraform output site_url` and open the URL. Check that login, cart and admin all work.
5. Optional: after changing files in `app/assets`, run `terraform apply` again (S3 objects re-upload automatically when their content changes), then invalidate the cache:
   `aws cloudfront create-invalidation --distribution-id $(terraform output -raw cdn_distribution_id) --paths "/assets/*"`

---

## 📸 Proof to capture (Phase 3 report section)

Replace `$SITE` with the output of `terraform output -raw site_url`.

1. **Edge caching:** run `curl -sI $SITE/assets/css/main.css | grep -i x-cache` twice. The first shows `Miss from cloudfront` and the second `Hit from cloudfront`.
2. **GZIP:** `curl -sI -H "Accept-Encoding: gzip" $SITE/assets/css/bootstrap.css | grep -i content-encoding` shows `gzip`.
3. **S3 is private:** opening `https://<bucket>.s3.amazonaws.com/assets/css/main.css` returns **AccessDenied**. The same file loads through CloudFront.
4. **Dynamic pages are not shared:** `curl -sI $SITE/index.php | grep -i x-cache` shows `Miss` (or `RefreshHit`), which proves PHP pages aren't served from cache to other users.
5. **Performance:** compare DevTools → Network load times for the ALB URL and the CloudFront URL, with cache disabled and enabled. Screenshot both.
6. **Alarms:** in CloudWatch → Alarms, screenshot all three `enpm818n-*` Phase 3 alarms. To test the email without breaking anything, run:
   `aws cloudwatch set-alarm-state --alarm-name enpm818n-errorrates-cloudfront --state-value ALARM --state-reason "demo test"`
   Then screenshot the email.
7. **Console screenshots:** the distribution's origins and behaviors, the S3 bucket's objects and policy, and the two CloudFront Functions.

---

## ⚠️ Notes for other phases

- **Phase 2 (WAF):** the `enpm818n-rate-limit` rule counts requests per `IP`. Behind CloudFront, the ALB sees **CloudFront edge IPs**, so many real users share one count. Change it to:
  ```hcl
  rate_based_statement {
    limit              = 2000
    aggregate_key_type = "FORWARDED_IP"
    forwarded_ip_config {
      header_name       = "X-Forwarded-For"
      fallback_behavior = "MATCH"
    }
  }
  ```
- **Phase 2 (WAF):** `AWSManagedRulesCommonRuleSet` → `SizeRestrictions_BODY` blocks request bodies over 8 KB. That will probably block admin product image uploads with a 403. Test it; if it blocks, override that rule to `count`.
- **Phase 2 (WAF):** SQLi/XSS demo payloads still work through CloudFront, because query strings are forwarded to the ALB and blocked there with a 403.
- **Phase 4 (stress test):** run JMeter against `site_url` (CloudFront) **and** the ALB URL. Expect the rate-limit rule to block a single laptop after 2000 requests in 5 minutes, unless it's raised for the test.
- **Phase 4 (dashboard):** add the alarms from `terraform output phase3_alarm_names`, plus CloudFront `Requests`, `BytesDownloaded` and `5xxErrorRate` with dimensions `DistributionId=<cdn_distribution_id>`, `Region=Global`. You can reuse the `alerts_sns_topic_arn` SNS topic.
- **Merge order:** `phase1` → `phase-2` → `phase-3`. Heads up: `phase1` and `phase-2` both changed `terraform/iam.tf` with **different resource names** (`ec2_cw_role` vs `ec2_cw`), so that merge needs one version picked. `alb_asg.tf` on `phase-2` refers to `aws_iam_instance_profile.ec2_cw`.

---

## 💰 Cost notes (for the cost-analysis section)

- **CloudFront:** the free tier covers 1 TB out and 10 M requests per month, so a class demo costs about $0. `PriceClass_100` limits edges to the cheaper regions.
- **CloudFront Functions:** the first 2 M invocations per month are free.
- **S3:** a few KB of assets, so pennies.
- **CloudWatch:** 3 standard alarms cost about $0.10 each per month. The metric-math alarm counts as 3 metrics, so about $0.30. SNS email is free at this volume.
- **Savings:** cache hits never reach the ALB or EC2, which lowers ALB LCU charges and EC2 load. That helps the ASG stay at 1 instance.

## Checklist
- [ ] `phase-3` pushed, PR opened against the submission branch
- [ ] `terraform validate` / `plan` clean
- [ ] Deployed by the deployer with `enable_cdn=true`; SNS email confirmed
- [ ] 7 proofs captured
- [ ] Phase 3 report section written; architecture diagram shows CloudFront → S3 and CloudFront → WAF/ALB
- [ ] Phase 2 and Phase 4 owners told about the notes above
