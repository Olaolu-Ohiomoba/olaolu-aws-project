# Runbook: after an automatic rollback (Lab 2 web tier)

**Lab runbook, not a production procedure.** Written from what Phase 5 session B proved on 2026-12-09 (evidence `p5-15`, `p5-15b`, `p5-15c`). Region `us-east-2`, group `olaolu-dev-web`, alarm `olaolu-dev-web-unhealthy-targets`.

## 1. When to use it

An instance refresh (a release) ends with status **`RollbackSuccessful`**: the rollback alarm went into ALARM during the refresh and Auto Scaling put the previous servers back.

## 2. What is true at that moment

| | State | Why |
|---|---|---|
| Running servers | Back on the **good** version | The rollback replaced the new servers with the previous launch template version |
| Auto Scaling group | Still points at the **bad** launch template version | Terraform updated the group *before* starting the refresh; the rollback restores servers, not the group's setting |
| Terraform code and state | Say the **bad** version | The code change that started the release is still in place |

**Consequence:** every server the group launches from now on (self-healing after a crash, scale-out, AZ rebalance) uses the **bad** version. In `p5-15b`, one terminated server was followed by three broken replacements in a row (22:08, 22:10, 22:12 UTC). **The rollback buys time; it is not the fix.**

## 3. Do not

- **Do not treat `RollbackSuccessful` as resolved.** The incident is open until the group points at a good version again.
- **Do not scale out or terminate servers** to "refresh" the group before the code is reverted: the new servers would be broken.
- **Do not start a new instance refresh while the alarm is in ALARM** (or `INSUFFICIENT_DATA`). AWS refuses it: `ValidationError: A CloudWatch monitor is in alarm. The instance refresh cannot start.`
- **Do not fix it in the console** (for example by editing the group's version by hand). Terraform would put the bad version back on the next apply. Fix it in code.

## 4. Steps

**1. Confirm the state** (read-only):

```bash
export AWS_REGION=us-east-2
aws autoscaling describe-instance-refreshes --auto-scaling-group-name olaolu-dev-web \
  --query 'InstanceRefreshes[0].[Status,StatusReason]'
aws autoscaling describe-auto-scaling-groups --auto-scaling-group-names olaolu-dev-web \
  --query 'AutoScalingGroups[0].{G:LaunchTemplate.Version,S:Instances[].LaunchTemplate.Version}'
aws cloudwatch describe-alarms --alarm-names olaolu-dev-web-unhealthy-targets \
  --query 'MetricAlarms[0].StateValue'
```

Expect: `RollbackSuccessful`; the group's version (`G`) is newer than the servers' versions (`S`).

**2. Find what changed.** In this lab a release is a different image: either a new image matched by the default `image_name_pattern` (`olaolu-web-*`) or a `-var image_name_pattern=...` override. Name the bad image ID from the plan or apply output of the release.

**3. Revert the code** on a branch: remove the override, or pin `image_name_pattern` to the last good image's name. Plan from `labs/02-web-tier/terraform`:

```bash
terraform plan -out=tfplan
```

Expect `0 to add, 2 to change, 0 to destroy`: the launch template gets a new version with the good `image_id`, and the group points at it. Anything else: stop and read the plan.

**4. Apply** (with approval):

```bash
terraform apply tfplan
```

- If the alarm is **OK**: the apply starts a new instance refresh to the good version. Follow it with the first command in step 1 until `Successful`.
- If the alarm is still in **ALARM** (a broken server is in the group): the apply **exits 1** with the `ValidationError` above. This is expected. The launch template and the group **were** updated; only the refresh was refused. Self-healing now replaces the unhealthy server from the good version (in `p5-15c`: new server healthy about 2.5 minutes after the apply, alarm back to OK about 1 minute later).

**5. Re-plan until it is clean:**

```bash
terraform plan -detailed-exitcode
```

Expect `No changes` (exit 0). A refused refresh leaves no difference to plan: the refresh is an action, not a resource (in `p5-15c` the re-plan after the refused apply showed `No changes`).

## 5. Verify (all four)

| Check | Expected |
|---|---|
| Group's launch template version | The new version from step 4 |
| Every server's **image** | A good image (compare the image ID, not only the version number: a server on an older version can run the same good image, as in `p5-15c`) |
| Target health | All targets `healthy` |
| Rollback alarm | `OK` |

To compare images:

```bash
aws ec2 describe-instances --filters Name=tag:aws:autoscaling:groupName,Values=olaolu-dev-web \
  Name=instance-state-name,Values=running --query 'Reservations[].Instances[].[InstanceId,ImageId]' --output text
```

## 6. Afterwards

- Record the incident: times (release start, ALARM, rollback, revert, alarm OK), users' errors from the load test or logs, and the root cause of the bad release.
- Fix the release process, not only the release: in this lab the broken image was deliberate; a real one would mean a build check that should have caught it.
- Delete the bad image and its snapshot once nothing uses it.

## Why the steps are in this order

The rollback, the code and the group can disagree. The code is the source of truth, so the fix is a code change, and the checks compare all three (servers, group, code) until they agree. Self-healing is useful only after the group points at a good version; before that, it makes things worse.
