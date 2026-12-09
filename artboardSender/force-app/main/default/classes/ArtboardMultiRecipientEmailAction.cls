/**
 * ArtboardMultiRecipientEmailAction
 *
 * Invocable action used by the Artboard Request Notification and Artboard
 * Review Summary Email flows. It fills in a stored email template for a
 * record and sends ONE email whose To line holds the Opportunity owner and,
 * when supplied, the customer who submitted from the guest review page. Both
 * recipients see the same message, so nothing is sent twice.
 *
 * Merge fields: the action fills in the template itself instead of calling
 * Messaging.renderStoredEmailTemplate. The flows run as the Experience Cloud
 * guest user, and the platform renderer fails for that user with
 * EMAIL_TEMPLATE_MERGEFIELD_ERROR ("We don't recognize the field prefix
 * Artboard_Review_Session__c") even though the record is shared to the guest.
 * Supported syntax is {{{Object__c.Field__c}}}, where Object__c is the
 * related record's object; the record is read in system mode. Values are
 * HTML-escaped unless the field is rich text (those are built escaped by
 * ArtboardReviewController), so a reviewer's typed name can't inject markup.
 * A merge field naming another object, or a field that doesn't exist,
 * renders blank and is logged.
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
 * Sharing: without sharing, and record reads in SYSTEM_MODE, because the
 * flows run as the guest user. Inputs come only from the record-triggered
 * flows ($Record and lookups), never from the client, and the action is not
 * @AuraEnabled.
 *
 * Complexity: for n requests, one SOQL query for templates, one per distinct
 * related object type (not per record), one for org-wide addresses, and one
 * Messaging.sendEmail call. Merging is O(template length) per email.
 */
public without sharing class ArtboardMultiRecipientEmailAction {

    public class ArtboardEmailException extends Exception {}

    // Same check as ArtboardReviewController.normalizeEmail; kept local so the
    // action has no dependency on the controller.
    private static final Pattern EMAIL_PATTERN = Pattern.compile(
        '^[A-Za-z0-9._%+\\-\']+@[A-Za-z0-9](?:[A-Za-z0-9\\-]*[A-Za-z0-9])?(?:\\.[A-Za-z0-9](?:[A-Za-z0-9\\-]*[A-Za-z0-9])?)+$'
    );

    // {{{Object.Field}}}; group 1 = object API name, group 2 = field API name.
    private static final Pattern MERGE_FIELD_PATTERN = Pattern.compile(
        '\\{\\{\\{\\s*([A-Za-z0-9_]+)\\.([A-Za-z0-9_]+)\\s*\\}\\}\\}'
    );

    // Lets tests run the send path in orgs where deliverability is off.
    @TestVisible private static Boolean skipSendForTest = false;
    @TestVisible private static List<Messaging.SingleEmailMessage> lastBuiltMessages;

    public class Request {
        @InvocableVariable(label='Email Template Id' required=true)
        public Id templateId;

        @InvocableVariable(label='Related Record Id' description='Record the template merge fields read.' required=true)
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
        description='Fills in a stored template for a record and sends one email to the To Address and the optional Additional To Address.'
        category='Artboard Review'
    )
    public static void send(List<Request> requests) {
        if (requests == null || requests.isEmpty()) return;

        // Requests that can produce an email, with their recipients.
        List<Request> sendable = new List<Request>();
        List<List<String>> recipientsBySendable = new List<List<String>>(); // parallel to sendable
        Set<Id> templateIds = new Set<Id>();
        Set<String> senderAddresses = new Set<String>();
        for (Request r : requests) {
            if (r == null || r.templateId == null || r.relatedRecordId == null) continue;
            List<String> recipients = buildRecipients(r.toAddress, r.additionalToAddress);
            if (recipients.isEmpty()) continue;
            sendable.add(r);
            recipientsBySendable.add(recipients);
            templateIds.add(r.templateId);
            if (String.isNotBlank(r.senderAddress)) {
                senderAddresses.add(r.senderAddress.trim().toLowerCase());
            }
        }
        lastBuiltMessages = new List<Messaging.SingleEmailMessage>();
        if (sendable.isEmpty()) return;

        Map<Id, EmailTemplate> templates = new Map<Id, EmailTemplate>([
            SELECT Id, DeveloperName, Subject, HtmlValue, Body
            FROM   EmailTemplate
            WHERE  Id IN :templateIds
        ]);

        Map<Id, SObject> recordsById = loadMergeRecords(sendable, templates);

        Map<String, Id> orgWideIdByAddress = new Map<String, Id>();
        if (!senderAddresses.isEmpty()) {
            for (OrgWideEmailAddress owea : [
                SELECT Id, Address FROM OrgWideEmailAddress WHERE Address IN :senderAddresses
            ]) {
                orgWideIdByAddress.put(owea.Address.toLowerCase(), owea.Id);
            }
        }

        List<Messaging.SingleEmailMessage> messages = new List<Messaging.SingleEmailMessage>();
        for (Integer i = 0; i < sendable.size(); i++) {
            Request r = sendable[i];
            EmailTemplate template = templates.get(r.templateId);
            if (template == null) {
                throw new ArtboardEmailException('Email template ' + r.templateId + ' not found.');
            }
            SObject record = recordsById.get(r.relatedRecordId);
            if (record == null) {
                throw new ArtboardEmailException('Related record ' + r.relatedRecordId + ' not found.');
            }

            String htmlSource = String.isNotBlank(template.HtmlValue) ? template.HtmlValue : template.Body;
            String htmlBody   = mergeTemplate(htmlSource, record, true);
            String subject    = mergeTemplate(template.Subject, record, false);

            Messaging.SingleEmailMessage msg = new Messaging.SingleEmailMessage();
            msg.setToAddresses(recipientsBySendable[i]);
            msg.setSubject(String.isBlank(subject) ? template.DeveloperName : subject);
            if (String.isNotBlank(htmlBody)) {
                msg.setHtmlBody(htmlBody);
                msg.setPlainTextBody(htmlBody.stripHtmlTags());
            }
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
     * Reads every related record with the fields its template merges, in
     * SYSTEM_MODE: one query per object type. Field names come from the
     * template and are checked against the object's describe before they are
     * put in the query, so a template can't inject SOQL.
     */
    private static Map<Id, SObject> loadMergeRecords(List<Request> requests, Map<Id, EmailTemplate> templates) {
        Map<String, Set<Id>> idsByObject = new Map<String, Set<Id>>();
        Map<String, Set<String>> fieldsByObject = new Map<String, Set<String>>();

        for (Request r : requests) {
            Schema.DescribeSObjectResult objDescribe = r.relatedRecordId.getSObjectType().getDescribe();
            String objectName = objDescribe.getName();
            if (!idsByObject.containsKey(objectName)) {
                idsByObject.put(objectName, new Set<Id>());
                fieldsByObject.put(objectName, new Set<String>{ 'Id' });
            }
            idsByObject.get(objectName).add(r.relatedRecordId);

            EmailTemplate template = templates.get(r.templateId);
            if (template == null) continue;
            Map<String, Schema.SObjectField> fieldMap = objDescribe.fields.getMap();
            String source = (template.Subject == null ? '' : template.Subject) + ' '
                + (String.isNotBlank(template.HtmlValue) ? template.HtmlValue
                   : (template.Body == null ? '' : template.Body));
            Matcher m = MERGE_FIELD_PATTERN.matcher(source);
            while (m.find()) {
                if (!m.group(1).equalsIgnoreCase(objectName)) continue;
                Schema.SObjectField field = fieldMap.get(m.group(2).toLowerCase());
                if (field != null) fieldsByObject.get(objectName).add(field.getDescribe().getName());
            }
        }

        Map<Id, SObject> result = new Map<Id, SObject>();
        for (String objectName : idsByObject.keySet()) {
            Set<Id> ids = idsByObject.get(objectName);
            String soql = 'SELECT ' + String.join(new List<String>(fieldsByObject.get(objectName)), ', ')
                + ' FROM ' + objectName + ' WHERE Id IN :ids';
            for (SObject rec : Database.queryWithBinds(
                soql, new Map<String, Object>{ 'ids' => ids }, AccessLevel.SYSTEM_MODE
            )) {
                result.put(rec.Id, rec);
            }
        }
        return result;
    }

    /**
     * Replaces {{{Object.Field}}} merge fields with the record's values.
     * escapeHtml: true for the HTML body (plain fields escaped, rich text
     * as-is); false for the subject, which is plain text.
     */
    @TestVisible
    private static String mergeTemplate(String source, SObject record, Boolean escapeHtml) {
        if (String.isBlank(source)) return source;
        Schema.DescribeSObjectResult objDescribe = record.getSObjectType().getDescribe();
        String objectName = objDescribe.getName();
        Map<String, Schema.SObjectField> fieldMap = objDescribe.fields.getMap();

        Matcher m = MERGE_FIELD_PATTERN.matcher(source);
        String output = '';
        Integer consumedTo = 0;
        while (m.find()) {
            output += source.substring(consumedTo, m.start());
            consumedTo = m.end();

            Schema.SObjectField field = m.group(1).equalsIgnoreCase(objectName)
                ? fieldMap.get(m.group(2).toLowerCase())
                : null;
            if (field == null) {
                System.debug(LoggingLevel.WARN, 'ArtboardMultiRecipientEmailAction: unsupported merge field '
                    + m.group(0) + ' for ' + objectName + '; rendered blank.');
                continue;
            }
            Schema.DescribeFieldResult fd = field.getDescribe();
            Object value = record.get(fd.getName());
            String text = formatValue(value);
            Boolean isRichText = fd.getType() == Schema.DisplayType.TEXTAREA && fd.isHtmlFormatted();
            if (escapeHtml && !isRichText) {
                text = text.escapeHtml4().replace('\n', '<br/>');
            } else if (!escapeHtml && isRichText) {
                text = text.stripHtmlTags();
            }
            output += text;
        }
        return output + source.substring(consumedTo);
    }

    private static String formatValue(Object value) {
        if (value == null) return '';
        if (value instanceof Decimal) return ((Decimal) value).stripTrailingZeros().toPlainString();
        if (value instanceof Datetime) return ((Datetime) value).format();
        if (value instanceof Date) return ((Date) value).format();
        return String.valueOf(value);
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
