@IsTest
private class ArtboardReviewControllerTest {

    static final String TOKEN = 'review-ctrl-test-token';

    @TestSetup
    static void setup() {
        Account acc = ArtboardTestDataFactory.createAccount();
        // No Contact: nothing in ArtboardReviewController reads Opportunity.Contact__c,
        // and Contact has org-required fields (Associated_DRI_Companies__c) that
        // ArtboardTestDataFactory.createContact doesn't set.
        Opportunity opp = ArtboardTestDataFactory.createOpportunity(acc.Id);
        ArtboardTestDataFactory.createArtboard(opp.Id, 'C26-RVW01', 'Pending Review');
        ArtboardTestDataFactory.createSession(opp.Id, TOKEN, DateTime.now().addDays(14), false);
    }

    static Opportunity getOpp() {
        return [SELECT Id FROM Opportunity LIMIT 1];
    }

    static Artboard__c getArtboard() {
        return [SELECT Id, Name, Status__c FROM Artboard__c LIMIT 1];
    }

    // ─── getReviewPageData ────────────────────────────────────────────────

    @IsTest
    static void testGetReviewPageData_validToken() {
        Test.startTest();
        ArtboardReviewController.ReviewPageData data =
            ArtboardReviewController.getReviewPageData(TOKEN);
        Test.stopTest();

        System.assertEquals(true, data.isValid);
        System.assertNotEquals(null, data.branding);
        System.assertNotEquals(null, data.session);
        System.assertEquals(1, data.artboards.size());
        System.assertEquals('C26-RVW01', data.artboards[0].artboardName);
    }

    @IsTest
    static void testGetReviewPageData_invalidToken() {
        Test.startTest();
        ArtboardReviewController.ReviewPageData data =
            ArtboardReviewController.getReviewPageData('no-such-token');
        Test.stopTest();

        System.assertEquals(false, data.isValid);
        System.assertNotEquals(null, data.errorMessage);
    }

    @IsTest
    static void testGetReviewPageData_expiredToken() {
        Opportunity opp = getOpp();
        String expiredToken = 'expired-review-token';
        ArtboardTestDataFactory.createSession(opp.Id, expiredToken, DateTime.now().addDays(-1), false);

        Test.startTest();
        ArtboardReviewController.ReviewPageData data =
            ArtboardReviewController.getReviewPageData(expiredToken);
        Test.stopTest();

        System.assertEquals(false, data.isValid);
        System.assert(data.errorMessage.containsIgnoreCase('expired'));
    }

    @IsTest
    static void testGetReviewPageData_showsAllPendingReviewArtboards() {
        // Two PR artboards at different versions should both appear
        Opportunity opp = getOpp();
        Artboard__c ab2 = new Artboard__c(
            Name = 'C26-RVW02', Opportunity__c = opp.Id,
            Status__c = 'Pending Review', Version__c = 2
        );
        insert ab2;

        Test.startTest();
        ArtboardReviewController.ReviewPageData data =
            ArtboardReviewController.getReviewPageData(TOKEN);
        Test.stopTest();

        System.assertEquals(2, data.artboards.size());
    }

    // ─── submitReview ─────────────────────────────────────────────────────

    @IsTest
    static void testSubmitReview_approved() {
        Artboard__c ab = getArtboard();
        List<ArtboardReviewController.ArtboardDecision> decisions =
            new List<ArtboardReviewController.ArtboardDecision>();
        ArtboardReviewController.ArtboardDecision d = new ArtboardReviewController.ArtboardDecision();
        d.artboardId   = ab.Id;
        d.action       = 'Approved';
        d.comment      = 'Looks great';
        d.reviewerName = 'Jane D';
        d.reviewerEmail = 'jane@example.com';
        decisions.add(d);

        Test.startTest();
        String result = ArtboardReviewController.submitReview(TOKEN, JSON.serialize(decisions));
        Test.stopTest();

        System.assertEquals('success', result);
        ab = [SELECT Status__c FROM Artboard__c WHERE Id = :ab.Id];
        System.assertEquals('Approved', ab.Status__c);
    }

    @IsTest
    static void testSubmitReview_changesRequested() {
        Artboard__c ab = getArtboard();
        ArtboardReviewController.ArtboardDecision d = new ArtboardReviewController.ArtboardDecision();
        d.artboardId   = ab.Id;
        d.action       = 'Changes Requested';
        d.comment      = 'Please revise colours';
        d.reviewerName = 'Jane D';
        d.reviewerEmail = 'jane@example.com';

        Test.startTest();
        String result = ArtboardReviewController.submitReview(TOKEN, JSON.serialize(new List<ArtboardReviewController.ArtboardDecision>{ d }));
        Test.stopTest();

        System.assertEquals('success', result);
        ab = [SELECT Status__c FROM Artboard__c WHERE Id = :ab.Id];
        System.assertEquals('Changes Requested', ab.Status__c);

        Artboard_Review_Session__c s = [
            SELECT Changes_Required_Count__c, Changes_Requested_Details__c
            FROM   Artboard_Review_Session__c
            WHERE  Session_Token__c = :TOKEN
        ];
        System.assertEquals(1, s.Changes_Required_Count__c);
        System.assert(s.Changes_Requested_Details__c.contains('C26-RVW01'),
            'Details should name the artboard needing changes');
        System.assert(s.Changes_Requested_Details__c.contains('Please revise colours'),
            'Details should carry the customer comment for internal partners');
    }

    @IsTest
    static void testSubmitReview_changeComment_htmlEscaped() {
        Artboard__c ab = getArtboard();
        ArtboardReviewController.ArtboardDecision d = new ArtboardReviewController.ArtboardDecision();
        d.artboardId   = ab.Id;
        d.action       = 'Changes Requested';
        d.comment      = 'Make logo <bigger> & bolder';
        d.reviewerName = 'Jane D';
        d.reviewerEmail = 'jane@example.com';

        Test.startTest();
        ArtboardReviewController.submitReview(TOKEN, JSON.serialize(new List<ArtboardReviewController.ArtboardDecision>{ d }));
        Test.stopTest();

        Artboard_Review_Session__c s = [
            SELECT Changes_Requested_Details__c
            FROM   Artboard_Review_Session__c
            WHERE  Session_Token__c = :TOKEN
        ];
        System.assert(s.Changes_Requested_Details__c.contains('&lt;bigger&gt; &amp; bolder'),
            'Customer comment must be HTML-escaped in the details block');
        System.assert(!s.Changes_Requested_Details__c.contains('<bigger>'));
    }

    @IsTest
    static void testSubmitReview_stampsSessionAndKeepsTokenUsable() {
        Artboard__c ab = getArtboard();
        ArtboardReviewController.ArtboardDecision d = new ArtboardReviewController.ArtboardDecision();
        d.artboardId = ab.Id;
        d.action = 'Approved';
        d.reviewerName = 'Jane D';
        d.reviewerEmail = 'jane@example.com';

        Test.startTest();
        ArtboardReviewController.submitReview(TOKEN, JSON.serialize(new List<ArtboardReviewController.ArtboardDecision>{ d }));
        Test.stopTest();

        Artboard_Review_Session__c s = [
            SELECT Status__c, Approved_Count__c, Changes_Required_Count__c,
                   Submitted_By__c, Changes_Requested_Details__c, Last_Submitted_At__c
            FROM   Artboard_Review_Session__c
            WHERE  Session_Token__c = :TOKEN
        ];
        System.assertEquals('Active', s.Status__c,
            'The session stays Active so the link supports multiple submissions');
        System.assertEquals(1, s.Approved_Count__c, 'Approved count should be stamped for the summary email');
        System.assertEquals(0, s.Changes_Required_Count__c);
        System.assertEquals('Jane D', s.Submitted_By__c);
        System.assertNotEquals(null, s.Last_Submitted_At__c);
        System.assertEquals(null, s.Changes_Requested_Details__c,
            'No change details on an all-approved review');
    }

    @IsTest
    static void testSubmitReview_secondSubmissionSameToken() {
        // The customer and the end user may both submit against the same link.
        Artboard__c ab = getArtboard();

        ArtboardReviewController.ArtboardDecision first = new ArtboardReviewController.ArtboardDecision();
        first.artboardId   = ab.Id;
        first.action       = 'Changes Requested';
        first.comment      = 'Make the logo bigger';
        first.reviewerName = 'Jane D';
        first.reviewerEmail = 'jane@example.com';
        String firstResult = ArtboardReviewController.submitReview(
            TOKEN, JSON.serialize(new List<ArtboardReviewController.ArtboardDecision>{ first })
        );
        System.assertEquals('success', firstResult);

        ArtboardReviewController.ArtboardDecision second = new ArtboardReviewController.ArtboardDecision();
        second.artboardId   = ab.Id;
        second.action       = 'Approved';
        second.reviewerName = 'Bob End User';
        second.reviewerEmail = 'Bob@Example.com ';

        Test.startTest();
        String secondResult = ArtboardReviewController.submitReview(
            TOKEN, JSON.serialize(new List<ArtboardReviewController.ArtboardDecision>{ second })
        );
        Test.stopTest();

        System.assertEquals('success', secondResult,
            'A second submission on the same active token must succeed');
        ab = [SELECT Status__c FROM Artboard__c WHERE Id = :ab.Id];
        System.assertEquals('Approved', ab.Status__c, 'Latest decision wins');

        Artboard_Review_Session__c s = [
            SELECT Status__c, Approved_Count__c, Changes_Required_Count__c, Submitted_By__c,
                   Submitted_By_Email__c
            FROM   Artboard_Review_Session__c
            WHERE  Session_Token__c = :TOKEN
        ];
        System.assertEquals('Active', s.Status__c);
        System.assertEquals(1, s.Approved_Count__c, 'Summary reflects the latest submission');
        System.assertEquals(0, s.Changes_Required_Count__c);
        System.assertEquals('Bob End User', s.Submitted_By__c);
        System.assertEquals('bob@example.com', s.Submitted_By_Email__c,
            'Latest reviewer email (trimmed, lower-cased) is copied on the summary');

        System.assertEquals(2, [SELECT COUNT() FROM Artboard_Comment__c WHERE Artboard__c = :ab.Id],
            'Each submission keeps its own comment trail');
    }

    @IsTest
    static void testSubmitReview_invalidToken() {
        ArtboardReviewController.ArtboardDecision d = new ArtboardReviewController.ArtboardDecision();
        d.artboardId = getArtboard().Id;
        d.action = 'Approved';

        Test.startTest();
        String result = ArtboardReviewController.submitReview('bad-token', JSON.serialize(new List<ArtboardReviewController.ArtboardDecision>{ d }));
        Test.stopTest();

        System.assertNotEquals('success', result);
    }

    @IsTest
    static void testSubmitReview_emptyDecisionsReturnsError() {
        Test.startTest();
        String result = ArtboardReviewController.submitReview(TOKEN, '[]');
        Test.stopTest();
        System.assertNotEquals('success', result);
    }

    // ─── dropStyle / restoreStyle ─────────────────────────────────────────

    @IsTest
    static void testDropAndRestoreStyle() {
        Artboard__c ab = getArtboard();

        Test.startTest();
        ArtboardReviewController.dropStyle(TOKEN, ab.Id);
        ab = [SELECT Status__c FROM Artboard__c WHERE Id = :ab.Id];
        System.assertEquals('Dropped', ab.Status__c);

        ArtboardReviewController.restoreStyle(TOKEN, ab.Id);
        Test.stopTest();

        ab = [SELECT Status__c FROM Artboard__c WHERE Id = :ab.Id];
        System.assertEquals('Pending Review', ab.Status__c);
    }

    @IsTest
    static void testDropStyle_invalidToken() {
        Artboard__c ab = getArtboard();
        Test.startTest();
        try {
            ArtboardReviewController.dropStyle('bad-token', ab.Id);
            System.assert(false, 'Should throw');
        } catch (AuraHandledException e) {
            System.assert(true);
        }
        Test.stopTest();
    }

    // ─── getVersionHistory ────────────────────────────────────────────────

    @IsTest
    static void testGetVersionHistory_noFiles() {
        Artboard__c ab = getArtboard();

        Test.startTest();
        List<ArtboardReviewController.VersionRecord> history =
            ArtboardReviewController.getVersionHistory(TOKEN, ab.Id);
        Test.stopTest();

        // With no files, should return one entry for the current round with no review data
        System.assert(history != null);
    }

    @IsTest
    static void testGetVersionHistory_withLinkedFile() {
        Artboard__c ab = getArtboard();
        ArtboardTestDataFactory.createLinkedContentVersion(ab.Id, 'C26-RVW01');

        Test.startTest();
        List<ArtboardReviewController.VersionRecord> history =
            ArtboardReviewController.getVersionHistory(TOKEN, ab.Id);
        Test.stopTest();

        System.assertNotEquals(null, history);
        System.assert(history.size() >= 1);
    }

    @IsTest
    static void testGetVersionHistory_invalidToken_throws() {
        Artboard__c ab = getArtboard();
        Test.startTest();
        try {
            ArtboardReviewController.getVersionHistory('bad-token', ab.Id);
            System.assert(false, 'Should throw');
        } catch (AuraHandledException e) {
            System.assert(true);
        }
        Test.stopTest();
    }

    @IsTest
    static void testGetVersionHistory_withCommentHistory() {
        // Exercise the commentByRound merge path: a prior round comment plus the current round
        Artboard__c ab = getArtboard();
        insert new Artboard_Comment__c(
            Artboard__c          = ab.Id,
            Round__c             = 1,
            Action__c            = 'Changes Requested',
            Comment__c           = 'Tweak the colors',
            Submitted_At__c      = DateTime.now().addDays(-3),
            Submitted_By_Name__c = 'Jane'
        );
        ArtboardTestDataFactory.createLinkedContentVersion(ab.Id, 'C26-RVW01');

        Test.startTest();
        List<ArtboardReviewController.VersionRecord> history =
            ArtboardReviewController.getVersionHistory(TOKEN, ab.Id);
        Test.stopTest();

        System.assertNotEquals(null, history);
        System.assert(history.size() >= 1);
    }

    // ─── restoreStyle ─────────────────────────────────────────────────────

    @IsTest
    static void testRestoreStyle_invalidToken_throws() {
        Artboard__c ab = getArtboard();
        Test.startTest();
        try {
            ArtboardReviewController.restoreStyle('bad-token', ab.Id);
            System.assert(false, 'Should throw');
        } catch (AuraHandledException e) {
            System.assert(true);
        }
        Test.stopTest();
    }

    @IsTest
    static void testRestoreStyle_artboardNotDropped_throws() {
        Artboard__c ab = getArtboard();
        // Artboard is in Pending Review, not Dropped — restoreStyle should reject it
        Test.startTest();
        try {
            ArtboardReviewController.restoreStyle(TOKEN, ab.Id);
            System.assert(false, 'Should throw — artboard is not Dropped');
        } catch (AuraHandledException e) {
            System.assert(true);
        }
        Test.stopTest();
    }

    @IsTest
    static void testDropStyle_reviewedArtboardStillDroppable() {
        // Multi-submission: a later reviewer on the same link can drop a style
        // that an earlier submission already marked Approved.
        Artboard__c ab = getArtboard();
        update new Artboard__c(Id = ab.Id, Status__c = 'Approved');

        Test.startTest();
        ArtboardReviewController.dropStyle(TOKEN, ab.Id);
        Test.stopTest();

        ab = [SELECT Status__c FROM Artboard__c WHERE Id = :ab.Id];
        System.assertEquals('Dropped', ab.Status__c);
    }

    @IsTest
    static void testDropStyle_artboardNotReviewable_throws() {
        // Draft artboards were never sent for review, so a reviewer can't drop them
        Artboard__c ab = getArtboard();
        update new Artboard__c(Id = ab.Id, Status__c = 'Draft');

        Test.startTest();
        try {
            ArtboardReviewController.dropStyle(TOKEN, ab.Id);
            System.assert(false, 'Should throw — artboard is not in a reviewable status');
        } catch (AuraHandledException e) {
            System.assert(true);
        }
        Test.stopTest();
    }

    // ─── submitQuoteRequest ───────────────────────────────────────────────

    @IsTest
    static void testSubmitQuoteRequest_validToken_createsRequest() {
        Artboard__c ab = getArtboard();

        Test.startTest();
        ArtboardReviewController.submitQuoteRequest(TOKEN, 'Jane', ab.Id, 100, 'jane@example.com');
        Test.stopTest();

        Artboard_Request__c req = [
            SELECT Type__c, Opportunity__c, Artboard__c, Review_Session__c,
                   Requester_Name__c, Quantity__c, Requester_Email__c
            FROM   Artboard_Request__c
            LIMIT  1
        ];
        System.assertEquals('Firm Quote', req.Type__c);
        System.assertEquals(getOpp().Id, req.Opportunity__c);
        System.assertEquals(ab.Id, req.Artboard__c);
        System.assertNotEquals(null, req.Review_Session__c, 'Request should link back to the session');
        System.assertEquals('Jane', req.Requester_Name__c);
        System.assertEquals(100, req.Quantity__c);
        System.assertEquals('jane@example.com', req.Requester_Email__c);
    }

    @IsTest
    static void testSubmitQuoteRequest_blankFields_usesDefaults() {
        Test.startTest();
        ArtboardReviewController.submitQuoteRequest(TOKEN, '', null, null, null);
        Test.stopTest();

        Artboard_Request__c req = [
            SELECT Requester_Name__c, Artboard__c, Quantity__c, Requester_Email__c
            FROM   Artboard_Request__c
            LIMIT  1
        ];
        System.assertEquals('A customer', req.Requester_Name__c);
        System.assertEquals(null, req.Artboard__c);
        System.assertEquals(null, req.Quantity__c);
        System.assertEquals(null, req.Requester_Email__c, 'Email is optional on requests');
    }

    @IsTest
    static void testSubmitQuoteRequest_invalidToken_throws() {
        Test.startTest();
        try {
            ArtboardReviewController.submitQuoteRequest(
                'bad-token', 'Jane', getArtboard().Id, 50, 'jane@example.com'
            );
            System.assert(false, 'Should throw');
        } catch (AuraHandledException e) {
            System.assert(true);
        }
        Test.stopTest();
        System.assertEquals(0, [SELECT COUNT() FROM Artboard_Request__c]);
    }

    // ─── submitSpecSampleRequest ──────────────────────────────────────────

    @IsTest
    static void testSubmitSpecSampleRequest_validToken_createsRequest() {
        Artboard__c ab = getArtboard();

        Test.startTest();
        ArtboardReviewController.submitSpecSampleRequest(TOKEN, 'Jane', ab.Id, 'jane@example.com');
        Test.stopTest();

        Artboard_Request__c req = [
            SELECT Type__c, Opportunity__c, Artboard__c, Review_Session__c, Requester_Name__c,
                   Requester_Email__c
            FROM   Artboard_Request__c
            LIMIT  1
        ];
        System.assertEquals('Spec Sample', req.Type__c);
        System.assertEquals(getOpp().Id, req.Opportunity__c);
        System.assertEquals(ab.Id, req.Artboard__c);
        System.assertNotEquals(null, req.Review_Session__c);
        System.assertEquals('Jane', req.Requester_Name__c);
        System.assertEquals('jane@example.com', req.Requester_Email__c);
    }

    @IsTest
    static void testSubmitSpecSampleRequest_blankRequester_usesDefault() {
        Test.startTest();
        ArtboardReviewController.submitSpecSampleRequest(TOKEN, '', null, null);
        Test.stopTest();

        Artboard_Request__c req = [SELECT Requester_Name__c FROM Artboard_Request__c LIMIT 1];
        System.assertEquals('A customer', req.Requester_Name__c);
    }

    @IsTest
    static void testSubmitSpecSampleRequest_artboardOutsideSession_notLinked() {
        // An artboard Id belonging to another Opportunity must not attach to the request
        Account otherAcc = ArtboardTestDataFactory.createAccount();
        Opportunity otherOpp = ArtboardTestDataFactory.createOpportunity(otherAcc.Id);
        Artboard__c foreign = ArtboardTestDataFactory.createArtboard(otherOpp.Id, 'C26-FOREIGN', 'Pending Review');

        Test.startTest();
        ArtboardReviewController.submitSpecSampleRequest(TOKEN, 'Jane', foreign.Id, null);
        Test.stopTest();

        Artboard_Request__c req = [SELECT Artboard__c FROM Artboard_Request__c LIMIT 1];
        System.assertEquals(null, req.Artboard__c);
    }

    @IsTest
    static void testSubmitSpecSampleRequest_invalidToken_throws() {
        Test.startTest();
        try {
            ArtboardReviewController.submitSpecSampleRequest('bad-token', 'Jane', getArtboard().Id, null);
            System.assert(false, 'Should throw');
        } catch (AuraHandledException e) {
            System.assert(true);
        }
        Test.stopTest();
        System.assertEquals(0, [SELECT COUNT() FROM Artboard_Request__c]);
    }

    // ─── Reviewer email ───────────────────────────────────────────────────

    static ArtboardReviewController.ArtboardDecision approvedDecision(String email) {
        ArtboardReviewController.ArtboardDecision d = new ArtboardReviewController.ArtboardDecision();
        d.artboardId    = getArtboard().Id;
        d.action        = 'Approved';
        d.reviewerName  = 'Jane D';
        d.reviewerEmail = email;
        return d;
    }

    @IsTest
    static void testSubmitReview_missingEmail_rejected() {
        Test.startTest();
        String result = ArtboardReviewController.submitReview(TOKEN,
            JSON.serialize(new List<ArtboardReviewController.ArtboardDecision>{ approvedDecision(null) }));
        Test.stopTest();

        System.assertEquals(ArtboardReviewController.INVALID_EMAIL_MESSAGE, result);
        System.assertEquals('Pending Review', getArtboard().Status__c, 'Nothing saved without an email');
    }

    @IsTest
    static void testSubmitReview_invalidEmail_rejected() {
        Test.startTest();
        String result = ArtboardReviewController.submitReview(TOKEN,
            JSON.serialize(new List<ArtboardReviewController.ArtboardDecision>{ approvedDecision('not-an-email') }));
        Test.stopTest();

        System.assertEquals(ArtboardReviewController.INVALID_EMAIL_MESSAGE, result);
        System.assertEquals(0, [SELECT COUNT() FROM Artboard_Comment__c]);
    }

    @IsTest
    static void testSubmitReview_stampsReviewerEmail() {
        Test.startTest();
        String result = ArtboardReviewController.submitReview(TOKEN,
            JSON.serialize(new List<ArtboardReviewController.ArtboardDecision>{ approvedDecision('  Jane@Example.COM ') }));
        Test.stopTest();

        System.assertEquals('success', result);
        Artboard_Review_Session__c s = [
            SELECT Submitted_By_Email__c FROM Artboard_Review_Session__c WHERE Session_Token__c = :TOKEN
        ];
        System.assertEquals('jane@example.com', s.Submitted_By_Email__c);
    }

    @IsTest
    static void testSubmitQuoteRequest_invalidEmail_throws() {
        Test.startTest();
        try {
            ArtboardReviewController.submitQuoteRequest(TOKEN, 'Jane', getArtboard().Id, 10, 'jane@');
            System.assert(false, 'Should throw');
        } catch (AuraHandledException e) {
            System.assert(true);
        }
        Test.stopTest();
        System.assertEquals(0, [SELECT COUNT() FROM Artboard_Request__c]);
    }

    @IsTest
    static void testNormalizeEmail() {
        System.assertEquals('a.b+c@sub.example.org',
            ArtboardReviewController.normalizeEmail(' A.B+c@Sub.Example.org '));
        System.assertEquals('o\'neil@example.com',
            ArtboardReviewController.normalizeEmail('o\'neil@example.com'));
        System.assertEquals(null, ArtboardReviewController.normalizeEmail(null));
        System.assertEquals(null, ArtboardReviewController.normalizeEmail('   '));
        System.assertEquals(null, ArtboardReviewController.normalizeEmail('a b@example.com'));
        System.assertEquals(null, ArtboardReviewController.normalizeEmail('a@example'));
        System.assertEquals(null, ArtboardReviewController.normalizeEmail('a@-example.com'));
        System.assertEquals(null, ArtboardReviewController.normalizeEmail('a'.repeat(75) + '@example.com'),
            'Longer than the 80-character Email field');
    }

    // ─── Spec sample: Special Program ─────────────────────────────────────

    static void createProduct(String code, String program) {
        insert new Product2(
            Name                   = 'Test ' + code,
            ProductCode            = code,
            IsActive               = true,
            Special_Program_SAP__c = program
        );
    }

    @IsTest
    static void testGetReviewPageData_quickProgram_hidesSampleRequest() {
        createProduct('C26-RVW01', 'Quick');
        ArtboardReviewController.sampleBlockedProgramsOverride = 'Quick';

        Test.startTest();
        ArtboardReviewController.ReviewPageData data = ArtboardReviewController.getReviewPageData(TOKEN);
        Test.stopTest();

        System.assertEquals(true, data.isValid);
        System.assertEquals(false, data.artboards[0].sampleRequestAllowed);
    }

    @IsTest
    static void testGetReviewPageData_otherProgram_allowsSampleRequest() {
        createProduct('C26-RVW01', 'Quick');
        // Configured list doesn't include Quick, so the style may be sampled.
        ArtboardReviewController.sampleBlockedProgramsOverride = 'Rush; Clearance';

        Test.startTest();
        ArtboardReviewController.ReviewPageData data = ArtboardReviewController.getReviewPageData(TOKEN);
        Test.stopTest();

        System.assertEquals(true, data.artboards[0].sampleRequestAllowed);
    }

    @IsTest
    static void testGetReviewPageData_noProduct_allowsSampleRequest() {
        ArtboardReviewController.sampleBlockedProgramsOverride = 'Quick';

        Test.startTest();
        ArtboardReviewController.ReviewPageData data = ArtboardReviewController.getReviewPageData(TOKEN);
        Test.stopTest();

        System.assertEquals(true, data.artboards[0].sampleRequestAllowed);
    }

    @IsTest
    static void testSubmitSpecSampleRequest_quickProgram_throws() {
        createProduct('C26-RVW01', 'Quick');
        ArtboardReviewController.sampleBlockedProgramsOverride = 'quick';

        Test.startTest();
        try {
            ArtboardReviewController.submitSpecSampleRequest(TOKEN, 'Jane', getArtboard().Id, null);
            System.assert(false, 'Should throw');
        } catch (AuraHandledException e) {
            System.assert(true);
        }
        Test.stopTest();
        System.assertEquals(0, [SELECT COUNT() FROM Artboard_Request__c]);
    }

    @IsTest
    static void testGetReviewPageData_quickTurnValue_hidesSampleRequest() {
        // The setting says 'Quick'; the product value only contains it.
        createProduct('C26-RVW01', 'Quick Turn');
        ArtboardReviewController.sampleBlockedProgramsOverride = 'Quick';

        Test.startTest();
        ArtboardReviewController.ReviewPageData data = ArtboardReviewController.getReviewPageData(TOKEN);
        Test.stopTest();

        System.assertEquals(false, data.artboards[0].sampleRequestAllowed);
    }

    @IsTest
    static void testProgramMatches() {
        System.assert(ArtboardReviewController.programMatches('quick', 'quick'));
        System.assert(ArtboardReviewController.programMatches('quick turn', 'quick'));
        System.assert(ArtboardReviewController.programMatches('quick-turn', 'quick'));
        System.assert(ArtboardReviewController.programMatches('quick_turn', 'quick'));
        System.assert(ArtboardReviewController.programMatches('quickship', 'quick'));
        System.assert(ArtboardReviewController.programMatches('super quick', 'quick'));
        System.assert(!ArtboardReviewController.programMatches('standard', 'quick'));
        System.assert(!ArtboardReviewController.programMatches('rush', 'quick'));
        System.assert(!ArtboardReviewController.programMatches('', 'quick'));
        System.assert(!ArtboardReviewController.isBlockedProgram(null, new Set<String>{ 'quick' }));
        System.assert(ArtboardReviewController.isBlockedProgram('Rush;Quick Turn', new Set<String>{ 'quick' }),
            'Multi-select: any matching value blocks');
    }

    @IsTest
    static void testGetSampleBlockedPrograms_parsesSetting() {
        ArtboardReviewController.sampleBlockedProgramsOverride = ' Quick ,Rush;\nCLEARANCE ';
        Set<String> programs = ArtboardReviewController.getSampleBlockedPrograms();
        System.assertEquals(new Set<String>{ 'quick', 'rush', 'clearance' }, programs);
    }

    // ─── getReviewPageData branding fallbacks ─────────────────────────────

    @IsTest
    static void testGetReviewPageData_withBrandLogoFile() {
        // Attach a logo image to the Account so getAccountLogoUrl picks it up
        Account acc = [SELECT Id FROM Account LIMIT 1];

        ContentVersion cv = new ContentVersion(
            Title                  = 'logo.png',
            PathOnClient           = 'logo.png',
            VersionData            = Blob.valueOf('fake-png-bytes'),
            FirstPublishLocationId = acc.Id
        );
        insert cv;

        Test.startTest();
        ArtboardReviewController.ReviewPageData data =
            ArtboardReviewController.getReviewPageData(TOKEN);
        Test.stopTest();

        System.assertEquals(true, data.isValid);
        System.assertNotEquals(null, data.branding);
        System.assertNotEquals(null, data.branding.logoUrl, 'logoUrl should be populated from attached file');
    }

    // ─── getReviewPageData: artboard file URLs and logo lookup paths ─────

    @IsTest
    static void testGetReviewPageData_artboardWithLinkedFile_returnsDownloadUrl() {
        // Exercises getArtboardFileUrls: CDL lookup, ContentDistribution self-heal,
        // and the non-site base URL fallback.
        Artboard__c ab = getArtboard();
        ArtboardTestDataFactory.createLinkedContentVersion(ab.Id, 'C26-RVW01');

        Test.startTest();
        ArtboardReviewController.ReviewPageData data =
            ArtboardReviewController.getReviewPageData(TOKEN);
        Test.stopTest();

        System.assertEquals(true, data.isValid);
        System.assertEquals(1, data.artboards.size());
        System.assertNotEquals(null, data.artboards[0].fileDownloadUrl,
            'An artboard with a linked file must get a download URL');
        System.assertEquals(1,
            [SELECT COUNT() FROM ContentDistribution WHERE Name = 'Artboard'],
            'A public link is created for the artboard file');
    }

    @IsTest
    static void testGetReviewPageData_logoFoundByTitleSearch() {
        // No file linked to the Account or Opportunity: the logo is found by a
        // title search on the brand display name ('Test Brand' from the factory).
        insert new ContentVersion(
            Title        = 'Test Brand logo.png',
            PathOnClient = 'Test Brand logo.png',
            VersionData  = Blob.valueOf('fake-png-bytes')
        );

        Test.startTest();
        ArtboardReviewController.ReviewPageData data =
            ArtboardReviewController.getReviewPageData(TOKEN);
        Test.stopTest();

        System.assertEquals(true, data.isValid);
        System.assertNotEquals(null, data.branding.logoUrl,
            'Logo should be found by title search when nothing is linked to the Account');
    }

    @IsTest
    static void testGetReviewPageData_accountImageWithoutLogoInTitle() {
        // An image on the Account without "logo" in the title is used as the fallback
        Account acc = [SELECT Id FROM Account LIMIT 1];
        insert new ContentVersion(
            Title                  = 'banner.png',
            PathOnClient           = 'banner.png',
            VersionData            = Blob.valueOf('fake-png-bytes'),
            FirstPublishLocationId = acc.Id
        );

        Test.startTest();
        ArtboardReviewController.ReviewPageData data =
            ArtboardReviewController.getReviewPageData(TOKEN);
        Test.stopTest();

        System.assertNotEquals(null, data.branding.logoUrl,
            'Any image on the Account should be used when none is titled "logo"');
    }

    @IsTest
    static void testGetReviewPageData_accountNonImageFile_usesFallbackUrl() {
        Account acc = [SELECT Id FROM Account LIMIT 1];
        update new Account(Id = acc.Id, Brand_Logo_URL__c = 'https://example.com/brand.png');
        insert new ContentVersion(
            Title                  = 'terms.txt',
            PathOnClient           = 'terms.txt',
            VersionData            = Blob.valueOf('not an image'),
            FirstPublishLocationId = acc.Id
        );

        Test.startTest();
        ArtboardReviewController.ReviewPageData data =
            ArtboardReviewController.getReviewPageData(TOKEN);
        Test.stopTest();

        System.assertEquals('https://example.com/brand.png', data.branding.logoUrl,
            'With no image file, the Brand_Logo_URL__c field is used');
    }

    // ─── getArtboardFileForZip ────────────────────────────────────────────

    @IsTest
    static void testGetArtboardFileForZip_returnsFileAsBase64() {
        Artboard__c ab = getArtboard();
        ArtboardTestDataFactory.createLinkedContentVersion(ab.Id, 'C26-RVW01');

        Test.startTest();
        ArtboardReviewController.ArtboardFilePayload payload =
            ArtboardReviewController.getArtboardFileForZip(TOKEN, ab.Id);
        Test.stopTest();

        System.assertEquals(null, payload.errorMessage, 'No error expected: ' + payload.errorMessage);
        System.assertEquals(String.valueOf(ab.Id), payload.artboardId);
        System.assertEquals('C26-RVW01.jpg', payload.fileName);
        System.assert(payload.sizeBytes > 0, 'Size should be reported');
        System.assertEquals('fake-image-data',
            EncodingUtil.base64Decode(payload.base64Data).toString(),
            'Payload must round-trip to the original file bytes');
    }

    @IsTest
    static void testGetArtboardFileForZip_droppedArtboardStillDownloadable() {
        Artboard__c ab = getArtboard();
        ArtboardTestDataFactory.createLinkedContentVersion(ab.Id, 'C26-RVW01');
        update new Artboard__c(Id = ab.Id, Status__c = 'Dropped');

        Test.startTest();
        ArtboardReviewController.ArtboardFilePayload payload =
            ArtboardReviewController.getArtboardFileForZip(TOKEN, ab.Id);
        Test.stopTest();

        System.assertEquals(null, payload.errorMessage);
        System.assertNotEquals(null, payload.base64Data);
    }

    @IsTest
    static void testGetArtboardFileForZip_draftArtboard_notReturned() {
        // Draft files were never sent for review and must not leak through a guessed Id
        Artboard__c ab = getArtboard();
        ArtboardTestDataFactory.createLinkedContentVersion(ab.Id, 'C26-RVW01');
        update new Artboard__c(Id = ab.Id, Status__c = 'Draft');

        Test.startTest();
        ArtboardReviewController.ArtboardFilePayload payload =
            ArtboardReviewController.getArtboardFileForZip(TOKEN, ab.Id);
        Test.stopTest();

        System.assertEquals('design not found', payload.errorMessage);
        System.assertEquals(null, payload.base64Data);
    }

    @IsTest
    static void testGetArtboardFileForZip_artboardOutsideSession_notReturned() {
        Account otherAcc = ArtboardTestDataFactory.createAccount();
        Opportunity otherOpp = ArtboardTestDataFactory.createOpportunity(otherAcc.Id);
        // Product_Code__c is limited to 10 characters
        Artboard__c foreign = ArtboardTestDataFactory.createArtboard(otherOpp.Id, 'C26-FRGN01', 'Pending Review');
        ArtboardTestDataFactory.createLinkedContentVersion(foreign.Id, 'C26-FRGN01');

        Test.startTest();
        ArtboardReviewController.ArtboardFilePayload payload =
            ArtboardReviewController.getArtboardFileForZip(TOKEN, foreign.Id);
        Test.stopTest();

        System.assertEquals('design not found', payload.errorMessage);
        System.assertEquals(null, payload.base64Data);
    }

    @IsTest
    static void testGetArtboardFileForZip_badIds_notFound() {
        Test.startTest();
        ArtboardReviewController.ArtboardFilePayload malformed =
            ArtboardReviewController.getArtboardFileForZip(TOKEN, 'not-an-id');
        ArtboardReviewController.ArtboardFilePayload blank =
            ArtboardReviewController.getArtboardFileForZip(TOKEN, '');
        ArtboardReviewController.ArtboardFilePayload wrongType =
            ArtboardReviewController.getArtboardFileForZip(TOKEN, getOpp().Id);
        Test.stopTest();

        System.assertEquals('design not found', malformed.errorMessage);
        System.assertEquals('design not found', blank.errorMessage);
        System.assertEquals('design not found', wrongType.errorMessage, 'Non-artboard Ids are rejected');
    }

    @IsTest
    static void testGetArtboardFileForZip_noFileAttached() {
        Artboard__c ab = getArtboard();

        Test.startTest();
        ArtboardReviewController.ArtboardFilePayload payload =
            ArtboardReviewController.getArtboardFileForZip(TOKEN, ab.Id);
        Test.stopTest();

        System.assertEquals('no file attached', payload.errorMessage);
        System.assertEquals(null, payload.base64Data);
    }

    @IsTest
    static void testGetArtboardFileForZip_tooLarge_skippedWithReason() {
        Artboard__c ab = getArtboard();
        ArtboardTestDataFactory.createLinkedContentVersion(ab.Id, 'C26-RVW01');
        // Reserve more heap than the transaction has, so any file is "too large"
        ArtboardReviewController.zipHeapMarginBytes = 1000000000L;

        Test.startTest();
        ArtboardReviewController.ArtboardFilePayload payload =
            ArtboardReviewController.getArtboardFileForZip(TOKEN, ab.Id);
        Test.stopTest();

        System.assert(payload.errorMessage != null && payload.errorMessage.contains('too large'),
            'Expected too-large message, got: ' + payload.errorMessage);
        System.assertEquals(null, payload.base64Data, 'File must not be loaded when over the limit');
        System.assertEquals('C26-RVW01.jpg', payload.fileName, 'Name is still reported for the alert');
    }

    @IsTest
    static void testGetArtboardFileForZip_invalidToken_throws() {
        Artboard__c ab = getArtboard();
        Test.startTest();
        try {
            ArtboardReviewController.getArtboardFileForZip('bad-token', ab.Id);
            System.assert(false, 'Should throw');
        } catch (AuraHandledException e) {
            System.assert(true);
        }
        Test.stopTest();
    }

    @IsTest
    static void testBuildZipFileName() {
        System.assertEquals('C26-X.jpg',
            ArtboardReviewController.buildZipFileName('C26-X.jpg', 'jpg', 'C26-X'),
            'Extension not doubled when the title already has it');
        System.assertEquals('C26-X.jpg',
            ArtboardReviewController.buildZipFileName('C26-X', 'JPG', 'C26-X'),
            'Missing extension is added, lower-cased');
        System.assertEquals('a_b_c__.png',
            ArtboardReviewController.buildZipFileName('a/b:c*?', 'png', 'x'),
            'Characters invalid in file names are replaced');
        System.assertEquals('tab_name.jpg',
            ArtboardReviewController.buildZipFileName('tab\tname', 'jpg', 'x'),
            'Control characters are replaced');
        System.assertEquals('C26-Y',
            ArtboardReviewController.buildZipFileName(null, null, 'C26-Y'),
            'Falls back to the artboard name');
        System.assertEquals('artboard',
            ArtboardReviewController.buildZipFileName(' ', '', null),
            'Falls back to a fixed name when nothing else is available');
    }
}
