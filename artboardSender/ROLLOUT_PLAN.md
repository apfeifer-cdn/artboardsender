# Production Rollout Plan: Artboard Review changes

**Release contents** (branch `claude/funny-faraday-ohcfud`, deploy manifest `manifest/package.xml`):

| # | Change | Who sees it |
|---|---|---|
| 1 | Spec sample button hidden for styles whose Special Program contains "quick" (configurable) | Customers (review page) |
| 2 | Reviewer email required on submit, optional on quote/sample requests; review, quote and sample emails go to owner **and** reviewer as one message | Customers, reps |
| 3 | New email action `ArtboardMultiRecipientEmailAction` fills in templates itself (fixes guest `EMAIL_TEMPLATE_MERGEFIELD_ERROR`); both email flows switched to it | Reps, customers |
| 4 | After submit, reviewer goes to `/review-submitted` instead of the home page | Customers |
| 5 | Artboard Manager: page reload after adding, bulk cancel, "Replaces draft" re-add, Drop/Restore menu fix | Reps |
| 6 | **Already on `main` but not in production** (per `prod-snapshot/`): "Download Selected (.ZIP)" on the review page and `getArtboardFileForZip` | Customers |

Item 6 ships with this release because the deploy takes whole files. It is covered by the sandbox plan (§2.4). If you don't want it live, say so before T-2, because removing it means a code change.

---

## Roles

Assign a name to each before T-3.

| Role | Responsibility |
|---|---|
| Release owner | Go/no-go, comms, rollback decision |
| Salesforce admin | Config steps, deploy, flow activation, site publish |
| Tester | Sandbox sign-off, production smoke test |
| Sales / rep lead | Rep communication, first-week feedback |

---

## Timeline

### T-5 to T-3 days: decisions and sandbox sign-off
- [ ] Complete `SANDBOX_TEST_PLAN.md`. Every item passes or has a written, accepted exception.
- [ ] **Template wording decision.** Customers will receive templates written for staff:
  - the summary subject "Action Required: …" and its body "Please log in to Salesforce…"
  - the quote and sample bodies "Open REQ-xxxx in Salesforce…"

  Choose one of three:
  - (a) Accept as-is.
  - (b) Reword the 3 templates so they read neutrally for both audiences. This needs edits to the `.email` files plus a sandbox re-test of §4.
  - (c) Keep the staff templates and add customer-specific ones. This is a bigger change: the action would need a second template input.
- [ ] Confirm the result of the sandbox **"Key check" (§5.4)**: can a product whose artboards are all Cancelled be re-added? If not, either accept "manual entry only" for that case or schedule a fix to `ArtboardManagerController`.
- [ ] Confirm `Product2.Special_Program_SAP__c` exists in **production** and that quick-turn products have a value containing "quick". Run `scripts/diagnose-sample-blocking.apex` against one real production Opportunity (it is read-only).

### T-2 days: production preparation (no customer impact)
- [ ] **Retrieve and diff the components this deploy overwrites.** Production may have changes the repo lacks.
  - Retrieve from production:
    - the flows `Artboard_Review_Summary_Email` and `Artboard_Request_Notification`
    - the permission sets `Artboard_Review_Guest` and `Artboard_Review_User`
    - the classes `ArtboardReviewController` and `ArtboardReviewControllerTest`
    - the components `artboardReviewPage` and `artboardManagerPanel`
  - Diff each against the branch. Anything in production that isn't in the branch would be **lost**. Merge it into the branch and re-test before going further.
  - Permission sets matter most here: a deployed permission set can drop permissions that exist only in the production copy.
- [ ] **Confirmation page:** in Experience Builder (production), create the `review-submitted` page, make it public and **publish** it. This must exist before the deploy, or customers land on "page not found" after submitting.
- [ ] **Email prerequisites (production):**
  - Deliverability = All email.
  - The `Sender_Email__c` in the site's `B2B_Store_Defaults__mdt` record is a **verified** org-wide address.
  - "Deploy processes and flows as active" (Setup → Process Automation Settings) is noted as on or off; it decides step T0.4.
- [ ] **Validate the deploy without committing it** (runs the tests and returns a job Id for quick deploy). Example with the Salesforce CLI from an SFDX project containing this `force-app` and `manifest`:

```bash
sf project deploy validate --manifest manifest/package.xml --target-org prod --test-level RunSpecifiedTests --tests ArtboardReviewControllerTest --tests ArtboardMultiRecipientEmailActionTest
```

  - [ ] **Expected:** validation succeeds and each new or changed class has at least 75% coverage. Record the validation job Id. A quick deploy is available for 10 days.
  - If the org requires other tests to run on deploy (e.g. `RunLocalTests`), use that test level instead.
- [ ] Do **not** deploy `customMetadata/Artboard_Review_Setting.Default.md-meta.xml`. The repo copy holds the **sandbox** `Review_Page_Base_URL__c` (`dridesign--full.sandbox…`) and would repoint every production review link to the sandbox. The manifest already leaves it out.

### T-1 day: communication
- [ ] **Reps/internal**, short note:
  - Customers now enter their email when they submit, and get a copy of the summary and of any quote or sample request, on the same email as you.
  - Quick-turn styles no longer offer spec samples.
  - Artboard Manager reloads the page after adding, and has bulk cancel, "Select drafts without art", "Check for Art Files" and "Replaces draft".
  - Release window: date and time; avoid sending review links during it.
- [ ] Customers need no notice. The page changes are self-explanatory.

### T0: deploy (off-hours, lowest review traffic)
- [ ] **T0.1 Freeze:** reps don't send new review links during the window (about 30 minutes).
- [ ] **T0.2 Deploy:** quick deploy using the validation job Id:

```bash
sf project deploy quick --job-id <validation-job-id> --target-org prod
```

  Use the job Id you recorded at T-2. If validation has expired or the org changed since, re-run the validate command, then quick deploy.
- [ ] **T0.3 Setting:**
  - Custom Metadata → Artboard Review Setting → **Default** (production record), and set **Sample-Blocked Special Programs** = `Quick`. Leaving it blank behaves the same (blank means Quick), but setting it makes the behaviour visible.
  - **Leave Review Page Base URL as it is.**
- [ ] **T0.4 Flows:** Setup → Flows. For both flows, confirm the **active** version is the new one, whose email step is "Send Artboard Email to Owner and Reviewer". If it deployed inactive, activate it now.
- [ ] **T0.5 Site:** publish the Experience site so guests get the new `artboardReviewPage`. This is required for LWR sites; publishing is harmless otherwise.
- [ ] **T0.6 Layouts:** add **Requester Email** to the Artboard Request layout and **Submitted By Email** to the Artboard Review Session layout.

### T0 + 30 min: production smoke test
Use an internal test Opportunity owned by the admin, with your own mailboxes only. Do not use a live customer's link.

- [ ] **Review page:** a quick-turn style has no spec sample button; a non-quick style has it.
- [ ] **Submit** a review with your second address. Expected:
  - you land on `/review-submitted`
  - **one** summary email arrives with both addresses on it and every value filled in (no `{{{`)
  - Submitted By Email is set on the session.
- [ ] **Quote** with an email: one email to both.
- [ ] **Spec sample** on a non-quick style without an email: email to the owner only.
- [ ] **Artboard Manager:** add an artboard (the page reloads and it appears), then bulk-cancel it.
- [ ] **No flow error emails**, and nothing new in Paused and Failed Flow Interviews.
- [ ] **Go / no-go:** if all pass, lift the freeze. If anything fails, go to **Rollback**.

### T+1 to T+3 days: watch period
Check these daily:

- [ ] Flow error emails and Paused/Failed Flow Interviews for both flows: **zero** expected.
- [ ] Setup → Email Log Files for a day of traffic: summary and request emails delivered to both owner and reviewer.
- [ ] Data sanity: recent sessions have Submitted By Email filled in (this is required, so every new submission should have it). Quote and sample requests should have Requester Email filled in some of the time.
- [ ] Apex exception emails mentioning `ArtboardReviewController` or `ArtboardMultiRecipientEmailAction`: none.
- [ ] Rep feedback: duplicate artboards, the reload feeling disruptive, sample buttons missing on styles that should have them (a Special Program value containing "quick" that isn't really a quick turn).

### T+2 weeks: close-out
- [ ] Mark the release done. Merge the branch to `main` and refresh `prod-snapshot/` from production.
- [ ] Decide whether to retire the old `ArtboardTemplateEmailAction`. Only do it if nothing else uses it (check Setup → Apex Classes → Show Dependencies). Keep it until then, because rollback relies on it.

---

## Known transition effects (expected; not rollback triggers)

| Effect | Who | Duration | Handling |
|---|---|---|---|
| A customer who had the review page **open before the deploy** gets "Please enter a valid email address." on submit, or a failed quote/sample request, until they reload | Customers mid-review at deploy time | Until they refresh | Off-hours window makes this rare. If a rep hears of it, the answer is "refresh the page". |
| Review links sent before the deploy keep working; the new page loads on next open | Customers | None | No action |
| Owner receives the email alongside the customer instead of alone | Reps | Permanent (intended) | Covered by T-1 comms |

---

## Rollback

### Triggers
Roll back if any of these happen:
- Customers can't submit reviews (repeat reports, or no new submissions while links are going out).
- Flow error emails from either flow.
- Summary or request emails not arriving for owners.
- Wrong styles losing the spec sample button in a way the setting can't fix.

### Fast, targeted fixes (no deploy, minutes)

| Problem | Action | Effect |
|---|---|---|
| Emails failing or wrong | Setup → Flows → each flow → **activate the previous version** | Emails go back to the old action, owner only. Everything else stays. |
| Spec sample hidden on the wrong styles | Set **Sample-Blocked Special Programs** to a value that matches nothing, e.g. `__none__` | Button shows on every style again. Don't use blank: blank means Quick. |
| `/review-submitted` broken | Fix or republish the page in Experience Builder | Submissions are already saved; only the landing page is affected. |

### Full rollback (redeploy, about 30 minutes)
Use this only if the review page or the Artboard Manager is broken.

1. Deploy the **production versions retrieved at T-2** of:
   - `ArtboardReviewController` and its test
   - `artboardReviewPage`
   - `artboardManagerPanel`

   Deploy the class and both components **together**. The old page calls the old method signatures.
2. Re-activate the previous versions of both flows.
3. Publish the site.
4. Leave the new fields, the setting field and `ArtboardMultiRecipientEmailAction` in place. They are unused after rollback and harmless, and deleting fields loses their data.
5. Re-run the smoke test steps that apply to the old behaviour.

Note that a full rollback also removes the ZIP download (item 6), unless the T-2 production retrieve already contained it.

---

## Risks and mitigations

| Risk | Likelihood | Mitigation |
|---|---|---|
| Deploying the repo's Default setting record repoints review links to the sandbox | High if deployed by mistake | Left out of the manifest; T-2 check |
| Production has flow or permission-set changes not in the repo, and the deploy overwrites them | Medium | T-2 retrieve and diff |
| `review-submitted` page missing in production | Medium | Created and published at T-2, before the deploy |
| Customer receives staff-worded email | Certain unless templates change | T-3 wording decision |
| A "quick" match is too broad (a non-quick-turn value containing "quick") | Low | Diagnostic script at T-3; setting kill switch |
| Re-adding a product whose artboards are all Cancelled is refused by the server | Unknown | Sandbox §5.4 result at T-3 |
| ZIP download (item 6) ships unannounced | Certain | Sandbox §2.4; include in comms if you want reps to know |
