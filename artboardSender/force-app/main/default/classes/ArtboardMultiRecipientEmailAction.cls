/**
 * ArtboardMultiRecipientEmailAction
 *
 * Invocable action used by the Artboard Request Notification and Artboard
 * Review Summary Email flows. It renders a stored email template against a
 * record and sends ONE email whose To line holds the Opportunity owner and,
 * when supplied, the customer who submitted from the guest review page. Both
 * recipients see the same message, so nothing is sent twice.
 *
 * Recipient handling:
 *   - Addresses are trimmed and de-duplicated case-insensitively, so an owner
 *     who reviews their own link gets one copy.
 *   - An invalid additional address is dropped (the owner still gets the
 *     email); a missing or invalid owner address with no valid additional
 *     address sends nothing.
 *
 * Sender: the org-wide email address whose Address matches senderAddress.
 * When none matches, the email is sent without one (the running user's
 * address), which matches the platform default.
 *
 * Failure: throws ArtboardEmailException so the calling flow's fault path
 * runs. Both flows route faults to Handle_Fault, so an email problem never
 * rolls back the guest's submission.
 *
 * Sharing: without sharing because the flows run after a guest user's
 * insert/update, and the guest can't see OrgWideEmailAddress or the related
 * record under sharing. Inputs come only from the record-triggered flows
 * ($Record and lookups), never from the client, and the action is not
 * @AuraEnabled.
 *
 * Complexity: one template render per request (O(n) renders, each using
 * SOQL internally) plus one SOQL query for org-wide addresses and one
 * Messaging.sendEmail call for the whole batch.
 */
public without sharing class ArtboardMultiRecipientEmailAction {

    public class ArtboardEmailException extends Exception {}

    // Same check as ArtboardReviewController.normalizeEmail; kept local so the
    // action has no dependency on the controller.
    private static final Pattern EMAIL_PATTERN = Pattern.compile(
        '^[A-Za-z0-9._%+\\-\']+@[A-Za-z0-9](?:[A-Za-z0-9\\-]*[A-Za-z0-9])?(?:\\.[A-Za-z0-9](?:[A-Za-z0-9\\-]*[A-Za-z0-9])?)+$'
    );

    // Lets tests run the send path in orgs where deliverability is off.
    @TestVisible private static Boolean skipSendForTest = false;
    @TestVisible private static List<Messaging.SingleEmailMessage> lastBuiltMessages;

    public class Request {
        @InvocableVariable(label='Email Template Id' required=true)
        public Id templateId;

        @InvocableVariable(label='Related Record Id' description='Record the template merge fields read (WhatId).' required=true)
        public Id relatedRecordId;

        @InvocableVariable(label='To Address' description='Primary recipient, normally the Opportunity owner.')
        public String toAddress;

        @InvocableVariable(label='Additional To Address' description='Optional second recipient on the same email, e.g. the reviewer.')
        public String additionalToAddress;

        @InvocableVariable(label='Sender Address' description='Org-wide email address to send from.')
        public String senderAddress;
    }

    @InvocableMethod(
        label='Send Artboard Email to Owner and Reviewer'
        description='Renders a stored template and sends one email to the To Address and the optional Additional To Address.'
        category='Artboard Review'
    )
    public static void send(List<Request> requests) {
        if (requests == null || requests.isEmpty()) return;

        Set<String> senderAddresses = new Set<String>();
        for (Request r : requests) {
            if (r != null && String.isNotBlank(r.senderAddress)) {
                senderAddresses.add(r.senderAddress.trim().toLowerCase());
            }
        }
        Map<String, Id> orgWideIdByAddress = new Map<String, Id>();
        if (!senderAddresses.isEmpty()) {
            for (OrgWideEmailAddress owea : [
                SELECT Id, Address FROM OrgWideEmailAddress WHERE Address IN :senderAddresses
            ]) {
                orgWideIdByAddress.put(owea.Address.toLowerCase(), owea.Id);
            }
        }

        List<Messaging.SingleEmailMessage> messages = new List<Messaging.SingleEmailMessage>();
        for (Request r : requests) {
            if (r == null || r.templateId == null || r.relatedRecordId == null) continue;

            List<String> recipients = buildRecipients(r.toAddress, r.additionalToAddress);
            if (recipients.isEmpty()) continue;

            Messaging.SingleEmailMessage rendered;
            try {
                rendered = Messaging.renderStoredEmailTemplate(r.templateId, null, r.relatedRecordId);
            } catch (Exception e) {
                throw new ArtboardEmailException(
                    'Could not render template ' + r.templateId + ' for ' + r.relatedRecordId + ': ' + e.getMessage());
            }

            Messaging.SingleEmailMessage msg = new Messaging.SingleEmailMessage();
            msg.setToAddresses(recipients);
            msg.setSubject(rendered.getSubject());
            if (String.isNotBlank(rendered.getHtmlBody())) msg.setHtmlBody(rendered.getHtmlBody());
            if (String.isNotBlank(rendered.getPlainTextBody())) msg.setPlainTextBody(rendered.getPlainTextBody());
            msg.setSaveAsActivity(false);
            msg.setUseSignature(false);

            String sender = String.isBlank(r.senderAddress) ? null : r.senderAddress.trim().toLowerCase();
            if (sender != null && orgWideIdByAddress.containsKey(sender)) {
                msg.setOrgWideEmailAddressId(orgWideIdByAddress.get(sender));
            }
            messages.add(msg);
        }

        lastBuiltMessages = messages;
        if (messages.isEmpty() || skipSendForTest) return;

        List<Messaging.SendEmailResult> results = Messaging.sendEmail(messages, false);
        List<String> errors = new List<String>();
        for (Messaging.SendEmailResult res : results) {
            if (res.isSuccess()) continue;
            for (Messaging.SendEmailError err : res.getErrors()) {
                errors.add(String.valueOf(err.getStatusCode()) + ': ' + err.getMessage());
            }
        }
        if (!errors.isEmpty()) {
            throw new ArtboardEmailException('Artboard email failed: ' + String.join(errors, '; '));
        }
    }

    /**
     * Valid, de-duplicated recipients in order: primary first.
     */
    @TestVisible
    private static List<String> buildRecipients(String primary, String additional) {
        List<String> result = new List<String>();
        Set<String> seen = new Set<String>();
        for (String candidate : new List<String>{ primary, additional }) {
            if (String.isBlank(candidate)) continue;
            String trimmed = candidate.trim();
            String key = trimmed.toLowerCase();
            if (seen.contains(key) || !EMAIL_PATTERN.matcher(trimmed).matches()) continue;
            seen.add(key);
            result.add(trimmed);
        }
        return result;
    }
}
