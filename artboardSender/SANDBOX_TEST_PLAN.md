# Sandbox Test Plan: Artboard Review changes

Covers every change on branch `claude/funny-faraday-ohcfud`:

1. Spec sample button hidden for "quick" Special Program styles
2. Reviewer email collected; review, quote and spec sample emails go to the owner and the reviewer as one message
3. Email action fills in templates itself (fixes the guest-user `EMAIL_TEMPLATE_MERGEFIELD_ERROR`)
4. Review page goes to `/review-submitted` after submit
5. Artboard Manager: page reload after adding, bulk cancel, replace drafts that have no art, Drop/Restore menu fix

Tick each box as you go. **Expected** is the pass condition; anything else is a failure worth recording (screenshot plus the time it happened).

---

## 0. Setup (do this first; most "failures" come from here)

### 0.1 Deploy
- [ ] Deploy all of these together:
  - Apex classes `ArtboardReviewController` and `ArtboardReviewControllerTest`
  - Apex classes `ArtboardMultiRecipientEmailAction` and `ArtboardMultiRecipientEmailActionTest`
  - Components `artboardReviewPage` and `artboardManagerPanel`
  - Flows `Artboard_Review_Summary_Email` and `Artboard_Request_Notification`
  - Fields `Artboard_Request__c.Requester_Email__c`, `Artboard_Review_Session__c.Submitted_By_Email__c` and `Artboard_Review_Setting__mdt.Sample_Blocked_Special_Programs__c`
  - Custom metadata record `Artboard_Review_Setting.Default`
  - Permission sets `Artboard_Review_Guest` and `Artboard_Review_User`
- [ ] **Expected:** the deploy succeeds with no component failures.

### 0.2 Run the Apex tests
- [ ] Run `ArtboardReviewControllerTest` and `ArtboardMultiRecipientEmailActionTest`.
- [ ] **Expected:** all pass, and code coverage is at least 75% for `ArtboardReviewController` and for `ArtboardMultiRecipientEmailAction`.
- [ ] If a "Special Program" test fails while inserting a product (`Product2`), check whether `Special_Program_SAP__c` is a restricted picklist without the value `Quick` / `Quick Turn`, or whether products have other required fields in your org. That is a test-data problem, not a logic failure. Report the error text.

### 0.3 Org and site configuration
- [ ] **Email deliverability:** Setup → Deliverability → Access level = **All email**. Sandboxes default to "System email only", which silently drops every test email.
- [ ] **Flows:** Setup → Flows → `Artboard Review Summary Email` and `Artboard Request Notification`. The active version is the newly deployed one, and its email step uses **Send Artboard Email to Owner and Reviewer** (`ArtboardMultiRecipientEmailAction`).
- [ ] **Sender address:** the `B2B_Store_Defaults__mdt` record for the site has a `Sender_Email__c` that is a **verified** org-wide email address (Setup → Organization-Wide Addresses).
- [ ] **Setting:** Custom Metadata → Artboard Review Setting → Default has **Sample-Blocked Special Programs** = `Quick`.
- [ ] **Confirmation page:** Experience Builder has a page whose URL is `review-submitted`. It is public (guest-accessible) and the site has been **published** since the component deploy.
- [ ] **New fields on layouts:** add Requester Email (Artboard Request) and Submitted By Email (Artboard Review Session) to their page layouts. Without this you can check them only through queries.

### 0.4 Test data
Use **two mailboxes you can read**: the Opportunity owner's, and a separate "reviewer" address.

On one test Opportunity owned by a user with mailbox #1, add line items and artboards for these products. The Artboard name must equal the product's Product Code.

| Ref | Product Special Program (`Special_Program_SAP__c`) | Expect "Request a Spec Sample" |
|---|---|---|
| P1 | `Quick Turn` (or your real quick value) | Hidden |
| P2 | a second quick variant (e.g. `QUICK SHIP`, any case) | Hidden |
| P3 | blank | Shown |
| P4 | a non-quick value (e.g. `Standard`) | Shown |
| P5 | (artboard whose name matches **no** product) | Shown |

- [ ] Attach a JPG to each artboard (or let the design-tool integration supply it) so they can be sent for review.
- [ ] Run `force-app/main/default/scripts/diagnose-sample-blocking.apex` as Anonymous Apex with this Opportunity's Id, and filter the log on `DIAG`.
- [ ] **Expected:** the setting shows `Quick`. Each artboard lists the product it matched and that product's Special Program value, and these agree with the table above.
- [ ] Click **Start Review** and copy the review link.

---

## 1. Review page: spec sample button (guest)

Open the review link in a **private/incognito window**, so you see it as the guest.

- [ ] P1 (Quick Turn): **Request a Spec Sample** is not shown; **Request a Quote** still is.
- [ ] P2 (other quick variant, different case): spec sample is not shown.
- [ ] P3 (blank program): spec sample is shown.
- [ ] P4 (non-quick value): spec sample is shown.
- [ ] P5 (no matching product): spec sample is shown.
- [ ] **Line-item precedence** (optional; needs two products with the same Product Code): the product on the Opportunity line item is the one checked. If the line-item product is non-quick and the other one is quick, the button is shown.
- [ ] **Setting is honored:** change the setting to `Quick; Standard` and reload the review page. P4 is now hidden too. Change it back to `Quick`.
- [ ] **Blank setting falls back to Quick:** clear the setting and reload. P1 and P2 are still hidden. Restore `Quick`.
- [ ] **Server-side block:** in Anonymous Apex, using the token from the review URL and P1's artboard Id, run
  `ArtboardReviewController.submitSpecSampleRequest('<token>', 'Test', '<P1 artboard Id>', null);`
  **Expected:** it throws `AuraHandledException` and no Artboard Request record is created.

## 2. Review page: reviewer email and submission (guest)

### 2.1 Validation
- [ ] **Your Email (required)** appears under Your Name, with the hint text below it.
- [ ] Submit with a name and decisions but an empty email. **Expected:** "Please enter a valid email address before submitting." Nothing is saved, and no artboard status changes.
- [ ] Try `jane@`, `jane@example`, `jane example@x.com` and `@example.com`. **Expected:** each is rejected with the same message.
- [ ] `o'neil+test@sub.example.com` is accepted.
- [ ] An empty name is still rejected first ("Please enter your name…").
- [ ] Choose Request Changes with no comment. It is still rejected, as before.

### 2.2 Successful submission and redirect
- [ ] Enter the reviewer email (mailbox #2) with mixed case and spaces (e.g. `  Reviewer@Example.com `), make decisions including at least one **Request Changes** with a comment containing `<b>bold</b> & "quotes"`, and submit.
- [ ] **Expected:** a brief "Thank You" screen, then the browser goes to **`<site base>/review-submitted`**. The URL keeps the site prefix (e.g. `/shopvforcesite/...`) and is not a 404.
- [ ] If the redirect doesn't happen, the **Continue** button on the thank-you screen goes to the same page.
- [ ] In Salesforce, the Artboard Review Session has **Submitted By Email** = `reviewer@example.com` (trimmed, lower case) and **Submitted By** = the name entered.
- [ ] Artboard statuses and Artboard Comment records were created as before.

### 2.3 Second submission on the same link
- [ ] Open the same link again (new incognito window) and submit as a different person with a different email (e.g. mailbox #1, or a third address).
- [ ] **Expected:** success and redirect again. **Submitted By Email** and **Submitted By** now hold the second reviewer's values, and the second summary email goes to the second reviewer, not the first.

### 2.4 Regression: unchanged features still work
- [ ] Expired/invalid token: change one character in the URL token. **Expected:** the error page, as before.
- [ ] **Download Selected (.ZIP)** downloads the selected files.
- [ ] **Version History** expands and shows its rows; clicking a row opens the lightbox.
- [ ] **Drop This Style / Restore This Style** on the review page still work.
- [ ] **Mobile width** (browser dev tools, about 375 px): the email field and its hint don't overflow.

## 3. Quote and spec sample requests (guest)

- [ ] Type an email in the top **Your Email** field, then open **Request a Quote**. **Expected:** the modal's email field already holds it.
- [ ] Quote with a valid email and quantity 500. **Expected:** a success alert. The Artboard Request has Type = Firm Quote, Quantity = 500, **Requester Email** set and Requester Name set.
- [ ] Quote with the email **cleared**. **Expected:** succeeds, Requester Email is blank, and the email goes to the owner only (§4.3).
- [ ] Quote with `bad@` in the email. **Expected:** "Please enter a valid email address, or leave it blank." and no request is created.
- [ ] Quote with quantity blank or 0. **Expected:** "Please enter a valid quantity." (unchanged).
- [ ] Spec sample on P3 with a valid email. **Expected:** success, and the record has Type = Spec Sample and Requester Email set.
- [ ] Spec sample with the email cleared. **Expected:** succeeds and goes to the owner only.
- [ ] Spec sample with an invalid email. **Expected:** the validation message and no record.

## 4. Emails

Check both mailboxes. Also use **Setup → Email Log Files** (request a log for the test window) to confirm delivery to each address.

### 4.1 Review summary (from §2.2)
- [ ] **Exactly one** email arrives, with **both** the owner and the reviewer on the To line (each can see the other).
- [ ] From: the org-wide address (the `Sender_Email__c` from 0.3).
- [ ] Subject reads "Action Required: Artboard Review Submitted for <Opportunity name>", with no `{{{` left in it.
- [ ] Body: reviewer name, Opportunity name, Account name, Approved count, Changes Requested count and Review Round are all filled in, with **no `{{{...}}}` left anywhere**.
- [ ] Counts show as whole numbers (`1`, not `1.0`).
- [ ] The **Changes Requested** section is a formatted list (heading plus bullets), not raw HTML tags.
- [ ] The comment `<b>bold</b> & "quotes"` shows **literally as typed** (not bold), and `&` and quotes look normal.
- [ ] If the reviewer's name included `<b>` tags, they appear as literal text.
- [ ] The plain-text part (view the original/source) is readable.

### 4.2 Owner reviews their own link
- [ ] Submit using the **owner's** email as the reviewer email. **Expected:** one email with the owner listed once.

### 4.3 Quote and spec sample emails (from §3)
- [ ] Quote with email: **one** email to the owner and the requester, showing quantity, style and requester name, with no `{{{`.
- [ ] Quote without email: the email goes to the owner only.
- [ ] Spec sample with email: one email to both, showing the style name, with no `{{{`.
- [ ] Spec sample without email: the owner only.

### 4.4 No flow errors
- [ ] **No** "An Error Occurred with Your … Flow" emails arrived during any of the above.
- [ ] Setup → Paused and Failed Flow Interviews shows nothing new for either flow.
- [ ] Optional **failure path**: temporarily set the store-defaults `Sender_Email__c` to a non-org-wide address and submit a quote. **Expected:** the customer still sees success and the request record still exists (the email fault doesn't undo the submission). Restore the address afterwards.

### 4.5 Content sign-off (decide before production)
The reviewer now receives these templates, which were written for staff:
- [ ] Summary subject "**Action Required:** …" and body "**Please log in to Salesforce** to review the comments…"
- [ ] Quote and spec sample bodies: "**Open REQ-xxxx in Salesforce** to follow up with the customer."
- [ ] Decide whether to reword these templates or create customer-facing ones. Record the decision.

## 5. Artboard Manager panel (internal user on the Opportunity)

### 5.1 Adding artboards: page reload
- [ ] **Add Artboard** → select two products → **Create 2 Artboards**.
- [ ] **Expected:** the button disables while working, the modal closes, and the **whole page reloads**. The new cards appear with **no manual refresh**, and related lists on the page show them too.
- [ ] Double-click **Create**. **Expected:** artboards are created only once.
- [ ] Manual entry (**Or enter a code manually**) with a new code: the page reloads and the card appears.
- [ ] **Error path:** enter a code the server rejects (e.g. a duplicate of an existing live artboard via manual entry). **Expected:** an error toast, **no** reload, the modal stays open and the button is enabled again.

### 5.2 Bulk selection
- [ ] Each card that isn't Cancelled has a checkbox; Cancelled cards don't.
- [ ] **Select all** ticks every selectable card, and unticking clears them.
- [ ] **Select drafts without art (N)** appears only when there are Drafts with no file. N is correct, and clicking it selects exactly those cards.
- [ ] **Cancel Selected (N)** is disabled when nothing is selected, and the count matches the selection.
- [ ] **Check for Art Files**: with drafts showing "Awaiting file", upload the JPG via the design tool (or the `anonymous-create-content` script), then click it. **Expected:** the card changes to "File ready" or shows the image **without a page reload**, and any checkbox selections are kept.

### 5.3 Bulk cancel
- [ ] Select two or more Drafts without art → **Cancel Selected**. **Expected:** the confirm dialog says "Cancel N artboards?".
- [ ] Click **Cancel** in the dialog. **Expected:** nothing changes.
- [ ] Confirm. **Expected:** the page reloads and every selected artboard is **Cancelled**.
- [ ] Include a **Pending Review** or **Approved** artboard in the selection. **Expected:** the dialog adds "1 of them is already sent for review or reviewed."
- [ ] Optional **partial failure**: as a user who can cancel some but not all artboards (or after another user changes one), cancel a mixed selection. **Expected:** no reload; a sticky toast lists how many were cancelled and names each failure with its reason; the failed ones stay selected.

### 5.4 Try again: replacing drafts without art
- [ ] Create an artboard for a product before its art exists (Draft, "Awaiting file").
- [ ] Open **Add Artboard**. **Expected:** that product is **selectable**, shows a **Replaces draft** badge, and an explanation line appears above the list.
- [ ] Select it → Create. **Expected:** the page reloads; the old draft is **Cancelled** and a **new Draft** exists for the same code.
- [ ] A product whose Draft **has** art: still greyed out with **Already added**.
- [ ] A product with a Draft without art **plus** a Pending Review/Approved artboard: still **Already added**.
- [ ] A product whose artboards are **all Cancelled**: selectable; creating it succeeds.
  - **Key check:** if this fails with a duplicate error from the server, `ArtboardManagerController.createArtboardsFromProducts` counts cancelled artboards as existing. Report it, because "try again" will then only work through manual entry.
- [ ] Manual entry of a code whose only live artboard is a Draft without art: that Draft is cancelled and a new one created.

### 5.5 Drop / Restore menu fix
- [ ] On a Pending Review artboard, the actions menu shows **Drop This Style** and not Restore.
- [ ] Drop it. **Expected:** the menu now shows **Restore This Style** and not Drop (before this fix it always showed Drop).
- [ ] Restore. **Expected:** the artboard goes back to Draft and the menu shows Drop again.

### 5.6 Regression
- [ ] **Start Review** is still disabled until every Draft or Changes Requested artboard has a file, and still produces the review link. **Copy Link** works.
- [ ] **View Comment History** and **Mark as Ready for New File** work as before.
- [ ] The single-artboard **Cancel Artboard** menu item still works.

## 6. Permissions and security spot checks

- [ ] As a user with **Artboard_Review_User** (not an admin), confirm they can see the Requester Email and Submitted By Email fields and that the panel works.
- [ ] On the guest review page, open the browser dev tools → Network panel, submit, and confirm the request sends only the token, decisions, name and email, with no record Ids beyond the artboard Ids already on the page.
- [ ] Try submitting a review through the page with a `reviewerEmail` longer than 80 characters (edit the field's `maxlength` in dev tools). **Expected:** rejected with the email message.

## 7. Before production

- [ ] Every section above passes, or each exception is written down and accepted.
- [ ] The template wording decision from §4.5 is made (and the template changes are included if needed).
- [ ] The production `review-submitted` site page is created and published **before** the component deploy.
- [ ] Production email deliverability and the org-wide address are verified.
- [ ] Production deploy settings: run the specified tests (`ArtboardReviewControllerTest`, `ArtboardMultiRecipientEmailActionTest` and the org's other required tests). Flows deploy as active only if "Deploy processes and flows as active" is on; otherwise activate the new versions by hand straight after the deploy.
- [ ] Deploy the Apex and the components **together**. A guest with an old review page still open must refresh, or quote and spec sample requests fail.
- [ ] **Rollback plan:**
  - Re-activate the previous versions of both flows; this restores the original email action immediately.
  - Redeploy the previous versions of the classes and components from `main`.
  - The new fields can stay in place.
