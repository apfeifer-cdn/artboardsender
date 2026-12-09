@IsTest
private class ArtboardMultiRecipientEmailActionTest {

    static final String TOKEN = 'multi-recipient-email-test-token';

    @TestSetup
    static void setup() {
        Account acc = ArtboardTestDataFactory.createAccount();
        Opportunity opp = ArtboardTestDataFactory.createOpportunity(acc.Id);
        ArtboardTestDataFactory.createSession(opp.Id, TOKEN, DateTime.now().addDays(14), false);
    }

    static ArtboardMultiRecipientEmailAction.Request buildRequest(String toAddress, String additional) {
        ArtboardMultiRecipientEmailAction.Request r = new ArtboardMultiRecipientEmailAction.Request();
        r.templateId          = [SELECT Id FROM EmailTemplate WHERE DeveloperName = 'Artboard_Review_Summary' LIMIT 1].Id;
        r.relatedRecordId     = [SELECT Id FROM Artboard_Review_Session__c WHERE Session_Token__c = :TOKEN LIMIT 1].Id;
        r.toAddress           = toAddress;
        r.additionalToAddress = additional;
        r.senderAddress       = 'no-such-org-wide-address@example.com';
        return r;
    }

    @IsTest
    static void testBuildRecipients_ownerAndReviewer() {
        System.assertEquals(
            new List<String>{ 'owner@example.com', 'reviewer@example.com' },
            ArtboardMultiRecipientEmailAction.buildRecipients(' owner@example.com ', 'reviewer@example.com'));
    }

    @IsTest
    static void testBuildRecipients_dedupesCaseInsensitively() {
        System.assertEquals(
            new List<String>{ 'Owner@Example.com' },
            ArtboardMultiRecipientEmailAction.buildRecipients('Owner@Example.com', 'owner@example.com'));
    }

    @IsTest
    static void testBuildRecipients_dropsInvalidAndBlank() {
        System.assertEquals(
            new List<String>{ 'owner@example.com' },
            ArtboardMultiRecipientEmailAction.buildRecipients('owner@example.com', 'not-an-email'));
        System.assertEquals(
            new List<String>{ 'reviewer@example.com' },
            ArtboardMultiRecipientEmailAction.buildRecipients(null, 'reviewer@example.com'));
        System.assertEquals(0,
            ArtboardMultiRecipientEmailAction.buildRecipients('', null).size());
    }

    @IsTest
    static void testSend_oneEmailToBothRecipients() {
        ArtboardMultiRecipientEmailAction.skipSendForTest = true;

        Test.startTest();
        ArtboardMultiRecipientEmailAction.send(new List<ArtboardMultiRecipientEmailAction.Request>{
            buildRequest('owner@example.com', 'reviewer@example.com')
        });
        Test.stopTest();

        List<Messaging.SingleEmailMessage> built = ArtboardMultiRecipientEmailAction.lastBuiltMessages;
        System.assertEquals(1, built.size(), 'One email, not one per recipient');
        System.assertEquals(
            new List<String>{ 'owner@example.com', 'reviewer@example.com' },
            built[0].getToAddresses());
        System.assert(String.isNotBlank(built[0].getSubject()), 'Subject rendered from the template');
        System.assertEquals(null, built[0].getOrgWideEmailAddressId(),
            'Unknown sender address falls back to the default sender');
    }

    @IsTest
    static void testSend_mergesFieldsAndEscapesTypedText() {
        ArtboardMultiRecipientEmailAction.skipSendForTest = true;
        Artboard_Review_Session__c session = [
            SELECT Id FROM Artboard_Review_Session__c WHERE Session_Token__c = :TOKEN LIMIT 1
        ];
        update new Artboard_Review_Session__c(Id = session.Id, Submitted_By__c = 'Jane <b>D</b>');

        Test.startTest();
        ArtboardMultiRecipientEmailAction.send(new List<ArtboardMultiRecipientEmailAction.Request>{
            buildRequest('owner@example.com', null)
        });
        Test.stopTest();

        String html = ArtboardMultiRecipientEmailAction.lastBuiltMessages[0].getHtmlBody();
        System.assert(!html.contains('{{{'), 'Every merge field is filled in: ' + html);
        System.assert(html.contains('Jane &lt;b&gt;D&lt;/b&gt;'), 'Typed text is HTML-escaped: ' + html);
        System.assert(!ArtboardMultiRecipientEmailAction.lastBuiltMessages[0].getSubject().contains('{{{'));
    }

    @IsTest
    static void testMerge_unknownFieldAndOtherObjectRenderBlank() {
        Artboard_Review_Session__c session = [
            SELECT Id, Submitted_By__c FROM Artboard_Review_Session__c WHERE Session_Token__c = :TOKEN LIMIT 1
        ];
        String merged = ArtboardMultiRecipientEmailAction.mergeTemplate(
            'a{{{Artboard_Review_Session__c.No_Such_Field__c}}}b{{{Opportunity.Name}}}c', session, true);
        System.assertEquals('abc', merged);
    }

    @IsTest
    static void testSend_noValidRecipients_buildsNothing() {
        ArtboardMultiRecipientEmailAction.skipSendForTest = true;

        Test.startTest();
        ArtboardMultiRecipientEmailAction.send(new List<ArtboardMultiRecipientEmailAction.Request>{
            buildRequest(null, 'bad-address')
        });
        Test.stopTest();

        System.assertEquals(0, ArtboardMultiRecipientEmailAction.lastBuiltMessages.size());
    }

    @IsTest
    static void testSend_emptyInput_noError() {
        Test.startTest();
        ArtboardMultiRecipientEmailAction.send(null);
        ArtboardMultiRecipientEmailAction.send(new List<ArtboardMultiRecipientEmailAction.Request>());
        Test.stopTest();
        System.assertEquals(null, ArtboardMultiRecipientEmailAction.lastBuiltMessages);
    }

    @IsTest
    static void testSend_actuallySends() {
        // Exercises Messaging.sendEmail. Where deliverability is off, sendEmail
        // throws; that is the environment, not the action, so it is tolerated.
        Test.startTest();
        try {
            ArtboardMultiRecipientEmailAction.send(new List<ArtboardMultiRecipientEmailAction.Request>{
                buildRequest('owner@example.com', 'reviewer@example.com')
            });
            System.assertEquals(1, Limits.getEmailInvocations());
        } catch (System.EmailException e) {
            System.assert(e.getMessage().containsIgnoreCase('deliverability')
                || e.getMessage().containsIgnoreCase('NO_MASS_MAIL_PERMISSION'),
                'Unexpected email failure: ' + e.getMessage());
        } catch (ArtboardMultiRecipientEmailAction.ArtboardEmailException e) {
            System.assert(e.getMessage().containsIgnoreCase('NO_MASS_MAIL_PERMISSION'),
                'Unexpected email failure: ' + e.getMessage());
        }
        Test.stopTest();
    }
}
