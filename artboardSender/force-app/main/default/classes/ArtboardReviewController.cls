/**
 * ArtboardReviewController
 *
 * @AuraEnabled controller for the guest artboardReviewPage LWC.
 * All methods are accessible without authentication via the Experience Cloud
 * guest user profile — security is enforced entirely through token validation.
 *
 * Security model:
 *   - No record Ids are ever sent to or accepted from the client directly.
 *   - The session token is the sole credential. It is validated against
 *     the Artboard_Review_Session__c object on every call.
 *   - Artboard file download URLs are generated server-side and short-lived.
 *   - Account/Contact/Opportunity data returned is limited to what the
 *     review page legitimately needs (branding + artboard images only).
 */
public without sharing class ArtboardReviewController {

    // ─── DTOs ─────────────────────────────────────────────────────────────────

    /**
     * Wrapper returned to the LWC containing everything needed to render the
     * review page: branding, session metadata, and the list of artboards.
     */
    public class ReviewPageData {
        @AuraEnabled public BrandingInfo branding;
        @AuraEnabled public SessionInfo  session;
        @AuraEnabled public List<ArtboardInfo> artboards;
        @AuraEnabled public String errorMessage;
        @AuraEnabled public Boolean isValid;
    }

    public class BrandingInfo {
        @AuraEnabled public String logoUrl;
        @AuraEnabled public String primaryColor;
        @AuraEnabled public String textColor;
        @AuraEnabled public String displayName;
        @AuraEnabled public String tagline;
    }

    public class SessionInfo {
        @AuraEnabled public String  sessionId;
        @AuraEnabled public Integer roundNumber;
        @AuraEnabled public String  expiryFormatted;
        @AuraEnabled public String  opportunityName;
    }

    public class ArtboardInfo {
        @AuraEnabled public String artboardId;
        @AuraEnabled public String artboardName;
        @AuraEnabled public String endUserName;
        @AuraEnabled public String status;
        @AuraEnabled public Integer version;
        @AuraEnabled public String fileDownloadUrl;
        @AuraEnabled public String existingComments;
        // False when the style's product is in a Special Program (Product2.
        // Special_Program_SAP__c) listed in Artboard_Review_Setting__mdt.
        // Sample_Blocked_Special_Programs__c, e.g. 'Quick'. The page hides
        // "Request a Spec Sample" and submitSpecSampleRequest refuses it.
        @AuraEnabled public Boolean sampleRequestAllowed;
    }

    /**
     * Represents a single artboard decision submitted by the reviewer.
     */
    public class ArtboardDecision {
        @AuraEnabled public String artboardId;
        @AuraEnabled public String action;   // 'Approved' | 'Changes Requested'
        @AuraEnabled public String comment;
        @AuraEnabled public String reviewerName;
        @AuraEnabled public String reviewerEmail; // copied on the review summary email
    }

    public class VersionRecord {
        @AuraEnabled public Integer versionNumber;
        @AuraEnabled public String  uploadedDate;
        @AuraEnabled public Boolean isCurrent;
        @AuraEnabled public String  fileDownloadUrl;
        @AuraEnabled public String  reviewAction;
        @AuraEnabled public String  reviewComment;
        @AuraEnabled public String  reviewerName;
        @AuraEnabled public String  reviewDate;
    }

    /**
     * One artboard file for the review page's "Download Selected" ZIP.
     * The browser can't read the ContentDistribution links directly: they live
     * on the org's My Domain, a different origin from the site, and Salesforce
     * sends no CORS headers for them. This same-origin Apex call returns the
     * bytes instead, and the LWC builds the ZIP.
     */
    public class ArtboardFilePayload {
        @AuraEnabled public String  artboardId;
        @AuraEnabled public String  fileName;
        @AuraEnabled public Integer sizeBytes;
        @AuraEnabled public String  base64Data;   // null when the file is not returned
        @AuraEnabled public String  errorMessage; // reason the file was left out of the ZIP
    }

    // Artboards a reviewer may download: the statuses the page shows, plus
    // Dropped (a reviewer can drop a style and still download it). Draft and
    // Cancelled files are never returned, so a guessed Id can't expose unsent work.
    private static final Set<String> ZIP_DOWNLOADABLE_STATUSES = new Set<String>{
        'Pending Review', 'Approved', 'Changes Requested', 'Dropped'
    };

    // Heap held at the peak of encoding: the file plus its base64 copy
    // (4/3 of the file), so about 2.4x the file size, plus a fixed margin for
    // the rest of the transaction. Synchronous Apex heap is 6 MB, which caps a
    // single file at roughly 2.3 MB.
    private static final Long ZIP_HEAP_FACTOR_NUMERATOR   = 12; // 12/5 = 2.4
    private static final Long ZIP_HEAP_FACTOR_DENOMINATOR = 5;
    // Not final so tests can force the size limit without building a multi-MB file.
    @TestVisible private static Long zipHeapMarginBytes   = 400000;

    // Used when Artboard_Review_Setting__mdt.Default has no value for
    // Sample_Blocked_Special_Programs__c (e.g. the field was deployed before the
    // record was updated), so 'Quick' styles never offer a spec sample.
    private static final String DEFAULT_SAMPLE_BLOCKED_PROGRAMS = 'Quick';
    // Tests can't insert custom metadata; set this to override the setting.
    @TestVisible private static String sampleBlockedProgramsOverride;

    // Pragmatic address check (RFC 5322 is far broader); Salesforce's Email
    // field type and Messaging enforce their own validation on top of this.
    private static final Pattern EMAIL_PATTERN = Pattern.compile(
        '^[A-Za-z0-9._%+\\-\']+@[A-Za-z0-9](?:[A-Za-z0-9\\-]*[A-Za-z0-9])?(?:\\.[A-Za-z0-9](?:[A-Za-z0-9\\-]*[A-Za-z0-9])?)+$'
    );
    private static final Integer EMAIL_MAX_LENGTH = 80;
    @TestVisible private static final String INVALID_EMAIL_MESSAGE =
        'Please enter a valid email address.';
    @TestVisible private static final String SAMPLE_NOT_AVAILABLE_MESSAGE =
        'Spec samples are not available for this style. Please contact your representative.';

    // ─── Public @AuraEnabled Methods ─────────────────────────────────────────

    /**
     * Loads all data required to render the review page for a given token.
     * Safe for guest users — token is the only input, no Ids are exposed.
     *
     * @param token  The session token from the URL query parameter.
     * @return       ReviewPageData wrapper, or wrapper with isValid=false and errorMessage.
     */
    @AuraEnabled
    public static ReviewPageData getReviewPageData(String token) {
        ReviewPageData result = new ReviewPageData();
        try {
            Artboard_Review_Session__c session = ArtboardTokenService.validateToken(token);

            // Load Opportunity with Account branding
            Opportunity opp = [
                SELECT Id, Name, AccountId,
                       Account.Brand_Logo_URL__c,
                       Account.Brand_Primary_Color__c,
                       Account.Brand_Text_Color__c,
                       Account.Brand_Display_Name__c,
                       Account.Brand_Tagline__c,
                       Account.Name
                FROM   Opportunity
                WHERE  Id = :session.Opportunity__c
                LIMIT  1
            ];

            // Load every reviewable artboard on the Opp, regardless of round.
            // Decided statuses stay reviewable so the customer and the end user
            // can each submit against the same link until the token expires.
            // Order by Version__c DESC so the first row per Name is the latest
            // version; we then de-dupe below to keep only the highest-version
            // record per artboard.
            List<Artboard__c> allArtboards = [
                SELECT Id, Name, Status__c, Version__c,
                       End_User__c, End_User__r.Name,
                       Customer_Comments__c
                FROM   Artboard__c
                WHERE  Opportunity__c = :session.Opportunity__c
                AND    Status__c IN ('Pending Review', 'Approved', 'Changes Requested')
                ORDER BY Name ASC, Version__c DESC
            ];
            Map<String, Artboard__c> latestByName = new Map<String, Artboard__c>();
            for (Artboard__c ab : allArtboards) {
                if (!latestByName.containsKey(ab.Name)) latestByName.put(ab.Name, ab);
            }
            List<Artboard__c> artboards = latestByName.values();

            // Populate branding (show distributor brand, never expose ours)
            BrandingInfo branding = new BrandingInfo();
            // Prefer a file attached to the Account (CDN URL, stable for guest users).
            // Falls back to the Brand_Logo_URL__c text field if no image file is found.
            branding.logoUrl     = getAccountLogoUrl(opp.AccountId, opp.Id,
                opp.Account.Brand_Display_Name__c != null
                    ? opp.Account.Brand_Display_Name__c
                    : opp.Account.Name,
                opp.Account.Brand_Logo_URL__c);
            branding.primaryColor = String.isBlank(opp.Account.Brand_Primary_Color__c)
                ? '#1B4F9E'
                : opp.Account.Brand_Primary_Color__c;
            branding.textColor    = String.isBlank(opp.Account.Brand_Text_Color__c)
                ? '#FFFFFF'
                : opp.Account.Brand_Text_Color__c;
            branding.displayName  = String.isBlank(opp.Account.Brand_Display_Name__c)
                ? opp.Account.Name
                : opp.Account.Brand_Display_Name__c;
            branding.tagline      = opp.Account.Brand_Tagline__c;

            // Populate session info (no Opportunity Id exposed)
            SessionInfo sessionInfo = new SessionInfo();
            sessionInfo.sessionId       = session.Id;
            sessionInfo.roundNumber     = Integer.valueOf(session.Round_Number__c);
            sessionInfo.expiryFormatted = session.Token_Expiry__c.format('MMMM d, yyyy');
            sessionInfo.opportunityName = opp.Name;

            // Populate artboards
            List<ArtboardInfo> artboardInfos = new List<ArtboardInfo>();
            Set<Id> artboardIds = new Set<Id>();
            for (Artboard__c ab : artboards) {
                artboardIds.add(ab.Id);
            }

            // Get the most recent ContentVersion for each Artboard
            Map<Id, String> artboardFileUrls = getArtboardFileUrls(artboardIds);

            Set<String> artboardNames = new Set<String>();
            for (Artboard__c ab : artboards) artboardNames.add(ab.Name);
            Set<String> sampleBlockedCodes =
                getSampleBlockedProductCodes(artboardNames, session.Opportunity__c);

            for (Artboard__c ab : artboards) {
                ArtboardInfo info = new ArtboardInfo();
                info.artboardId       = ab.Id;
                info.artboardName     = ab.Name;
                info.endUserName      = ab.End_User__r != null ? ab.End_User__r.Name : null;
                info.status           = ab.Status__c;
                info.version          = Integer.valueOf(ab.Version__c);
                info.fileDownloadUrl  = artboardFileUrls.containsKey(ab.Id)
                    ? artboardFileUrls.get(ab.Id)
                    : null;
                info.existingComments = ab.Customer_Comments__c;
                info.sampleRequestAllowed = !isSampleBlocked(ab.Name, sampleBlockedCodes);
                artboardInfos.add(info);
            }

            result.branding   = branding;
            result.session    = sessionInfo;
            result.artboards  = artboardInfos;
            result.isValid    = true;

        } catch (ArtboardTokenService.ArtboardTokenException e) {
            result.isValid      = false;
            result.errorMessage = e.getMessage();
        } catch (Exception e) {
            result.isValid      = false;
            result.errorMessage = 'An unexpected error occurred. Please try again or contact your representative.';
            System.debug(LoggingLevel.ERROR, 'ArtboardReviewController.getReviewPageData: ' + e.getMessage());
        }
        return result;
    }

    /**
     * Processes the reviewer's decisions (approve / request changes) for each artboard.
     * Updates Artboard__c statuses, creates Artboard_Comment__c records, and stamps
     * the review summary on the session — the submission timestamp change fires the
     * record-triggered flow that emails the summary to the Opportunity owner, with
     * the reviewer (decision.reviewerEmail, required) on the same email. The
     * session stays Active, so the link supports multiple submissions (customer and
     * end user) until the token expires or a newer round supersedes it.
     *
     * @param token     Session token for authentication.
     * @param decisions List of ArtboardDecision objects from the LWC.
     * @return          'success' or an error message string.
     */
    @AuraEnabled
    public static String submitReview(String token, String decisionsJson) {
        try {
            Artboard_Review_Session__c session = ArtboardTokenService.validateToken(token);

            List<ArtboardDecision> decisions;
            try {
                decisions = (List<ArtboardDecision>) JSON.deserialize(decisionsJson, List<ArtboardDecision>.class);
            } catch (Exception ex) {
                System.debug(LoggingLevel.ERROR, 'submitReview — JSON parse failed: ' + ex.getMessage() + ' | raw: ' + decisionsJson);
                return 'Your review could not be processed. Please refresh the page and try again.';
            }
            System.debug('submitReview decisions: ' + JSON.serialize(decisions));

            if (decisions == null || decisions.isEmpty()) {
                return 'Please review all designs before submitting.';
            }

            // Every decision carries the same reviewer email; take the first
            // non-blank one. Required: the summary email is copied to it.
            String reviewerEmail = null;
            for (ArtboardDecision d : decisions) {
                if (d != null && String.isNotBlank(d.reviewerEmail)) {
                    reviewerEmail = d.reviewerEmail;
                    break;
                }
            }
            reviewerEmail = normalizeEmail(reviewerEmail);
            if (reviewerEmail == null) {
                return INVALID_EMAIL_MESSAGE;
            }

            // Collect artboard Ids and validate they belong to this session's Opportunity
            Set<Id> submittedIds = new Set<Id>();
            for (ArtboardDecision d : decisions) {
                if (String.isNotBlank(d.artboardId)) {
                    submittedIds.add((Id) d.artboardId);
                }
            }

            Map<Id, Artboard__c> artboardMap = new Map<Id, Artboard__c>([
                SELECT Id, Name, Status__c, Version__c, Opportunity__c,
                       End_User__r.Name
                FROM   Artboard__c
                WHERE  Id IN :submittedIds
                AND    Opportunity__c = :session.Opportunity__c
                AND    Status__c IN ('Pending Review', 'Approved', 'Changes Requested')
            ]);

            List<Artboard__c> artboardsToUpdate = new List<Artboard__c>();
            List<Artboard_Comment__c> commentsToInsert = new List<Artboard_Comment__c>();
            List<String> changeItems = new List<String>();
            Integer approvedCount = 0;
            Integer changesCount = 0;
            String reviewerName = '';

            for (ArtboardDecision decision : decisions) {
                if (!artboardMap.containsKey((Id) decision.artboardId)) {
                    continue; // Skip if not found or already processed
                }

                Artboard__c ab = artboardMap.get((Id) decision.artboardId);
                String newStatus = decision.action == 'Approved' ? 'Approved' : 'Changes Requested';

                Artboard__c abUpdate = new Artboard__c(Id = ab.Id);
                abUpdate.Status__c = newStatus;
                abUpdate.Customer_Comments__c = decision.comment;
                if (newStatus == 'Approved') {
                    abUpdate.Approved_Date__c = DateTime.now();
                    approvedCount++;
                } else {
                    changesCount++;
                    changeItems.add(buildChangeItem(ab, decision.comment));
                }
                artboardsToUpdate.add(abUpdate);

                Artboard_Comment__c comment = new Artboard_Comment__c(
                    Artboard__c        = ab.Id,
                    Round__c           = ab.Version__c,
                    Action__c          = newStatus,
                    Comment__c         = decision.comment,
                    Submitted_At__c    = DateTime.now(),
                    Submitted_By_Name__c = String.isBlank(decision.reviewerName)
                        ? 'Customer'
                        : decision.reviewerName
                );
                commentsToInsert.add(comment);

                if (String.isNotBlank(decision.reviewerName)) {
                    reviewerName = decision.reviewerName;
                }
            }

            if (artboardsToUpdate.isEmpty()) {
                return 'Your decisions could not be saved — the designs are no longer in review status. ' +
                       'Please contact your representative for a new review link.';
            }

            // DML
            update artboardsToUpdate;
            if (!commentsToInsert.isEmpty()) insert commentsToInsert;

            // Resolve the submitter name before completing the session.
            Opportunity opp = [
                SELECT Id, Account.Name
                FROM Opportunity
                WHERE Id = :session.Opportunity__c
                LIMIT 1
            ];
            String submittedBy = String.isBlank(reviewerName) ? opp.Account.Name : reviewerName;

            // Stamp the reviewer's email before recordSubmission: its
            // Last_Submitted_At__c change fires the summary email flow, which
            // reads Submitted_By_Email__c to copy the reviewer. This update
            // leaves Last_Submitted_At__c alone, so it fires nothing itself.
            update new Artboard_Review_Session__c(
                Id                    = session.Id,
                Submitted_By_Email__c = reviewerEmail
            );

            // Record the submission on the session (prevents nothing — the token
            // stays usable until expiry or a newer round supersedes it). The
            // counts, submitter, change details, network id, and submission
            // timestamp ride along in one update; the timestamp change fires
            // the review summary email flow with every merge field populated.
            ArtboardTokenService.recordSubmission(
                session.Id, approvedCount, changesCount, submittedBy,
                buildChangesRequestedDetails(changeItems)
            );

            return 'success';

        } catch (ArtboardTokenService.ArtboardTokenException e) {
            return e.getMessage();
        } catch (Exception e) {
            System.debug(LoggingLevel.ERROR, 'ArtboardReviewController.submitReview: ' + e.getMessage());
            return 'An error occurred while submitting your review. Please try again.';
        }
    }

    /**
     * Drops a single artboard style from the current review round.
     * Sets Status__c to 'Dropped'. The artboard will be excluded from the
     * submit decision requirement.
     *
     * @param token       Session token for authentication.
     * @param artboardId  The Artboard__c Id to drop.
     */
    @AuraEnabled
    public static void dropStyle(String token, String artboardId) {
        try {
            Artboard_Review_Session__c session = ArtboardTokenService.validateToken(token);
            List<Artboard__c> artboards = [
                SELECT Id FROM Artboard__c
                WHERE  Id = :artboardId
                AND    Opportunity__c = :session.Opportunity__c
                AND    Status__c IN ('Pending Review', 'Approved', 'Changes Requested')
                LIMIT  1
            ];
            if (artboards.isEmpty()) {
                throw new AuraHandledException('Artboard not found or cannot be dropped in its current state.');
            }
            update new Artboard__c(Id = artboardId, Status__c = 'Dropped');
        } catch (ArtboardTokenService.ArtboardTokenException e) {
            throw new AuraHandledException(e.getMessage());
        }
    }

    /**
     * Restores a 'Dropped' artboard back to 'Pending Review' within the current
     * review round so the reviewer can make a decision on it.
     *
     * @param token       Session token for authentication.
     * @param artboardId  The Artboard__c Id to restore.
     */
    @AuraEnabled
    public static void restoreStyle(String token, String artboardId) {
        try {
            Artboard_Review_Session__c session = ArtboardTokenService.validateToken(token);
            List<Artboard__c> artboards = [
                SELECT Id FROM Artboard__c
                WHERE  Id = :artboardId
                AND    Opportunity__c = :session.Opportunity__c
                AND    Status__c = 'Dropped'
                LIMIT  1
            ];
            if (artboards.isEmpty()) {
                throw new AuraHandledException('Artboard not found or is not in Dropped status.');
            }
            update new Artboard__c(Id = artboardId, Status__c = 'Pending Review');
        } catch (ArtboardTokenService.ArtboardTokenException e) {
            throw new AuraHandledException(e.getMessage());
        }
    }

    /**
     * Records a firm quote request from the guest review page as an
     * Artboard_Request__c. The record-triggered flow on that object sends one
     * notification email to the Opportunity owner and, when given, the
     * requester's email address, from the org-wide address
     * configured for this site in B2B_Store_Defaults__mdt.
     *
     * @param token          Session token for authentication.
     * @param requesterName  Name entered by the reviewer.
     * @param artboardId     Artboard the quote is for (validated against the session).
     * @param quantity       Requested quantity.
     * @param requesterEmail Optional reviewer email; when valid, the notification
     *                       email goes to it as well as the Opportunity owner.
     */
    @AuraEnabled
    public static void submitQuoteRequest(
        String token,
        String requesterName,
        String artboardId,
        Integer quantity,
        String requesterEmail
    ) {
        try {
            Artboard_Review_Session__c session = ArtboardTokenService.validateToken(token);
            String email = resolveOptionalEmail(requesterEmail);

            insert new Artboard_Request__c(
                Type__c           = 'Firm Quote',
                Opportunity__c    = session.Opportunity__c,
                Review_Session__c = session.Id,
                Artboard__c       = resolveSessionArtboardId(artboardId, session.Opportunity__c),
                Requester_Name__c = String.isBlank(requesterName) ? 'A customer' : requesterName,
                Quantity__c       = quantity,
                Requester_Email__c = email,
                Network_Id__c     = Network.getNetworkId()
            );

        } catch (ArtboardTokenService.ArtboardTokenException e) {
            throw new AuraHandledException(e.getMessage());
        }
    }

    /**
     * Records a spec sample request from the guest review page as an
     * Artboard_Request__c. The record-triggered flow on that object sends one
     * notification email to the Opportunity owner and, when given, the
     * requester's email address, from the org-wide address
     * configured for this site in B2B_Store_Defaults__mdt.
     *
     * @param token          Session token for authentication.
     * @param requesterName  Name entered by the reviewer.
     * @param artboardId     Artboard the sample is for (validated against the session).
     * @param requesterEmail Optional reviewer email; when valid, the notification
     *                       email goes to it as well as the Opportunity owner.
     * @throws AuraHandledException when the style's Special Program blocks samples.
     */
    @AuraEnabled
    public static void submitSpecSampleRequest(
        String token,
        String requesterName,
        String artboardId,
        String requesterEmail
    ) {
        try {
            Artboard_Review_Session__c session = ArtboardTokenService.validateToken(token);
            String email = resolveOptionalEmail(requesterEmail);
            Id sessionArtboardId = resolveSessionArtboardId(artboardId, session.Opportunity__c);

            // Server-side twin of the hidden button: a crafted call can't
            // request a sample for a style in a blocked Special Program.
            if (sessionArtboardId != null) {
                String artboardName = [
                    SELECT Name FROM Artboard__c WHERE Id = :sessionArtboardId LIMIT 1
                ].Name;
                Set<String> blocked = getSampleBlockedProductCodes(
                    new Set<String>{ artboardName }, session.Opportunity__c);
                if (isSampleBlocked(artboardName, blocked)) {
                    throw new AuraHandledException(SAMPLE_NOT_AVAILABLE_MESSAGE);
                }
            }

            insert new Artboard_Request__c(
                Type__c           = 'Spec Sample',
                Opportunity__c    = session.Opportunity__c,
                Review_Session__c = session.Id,
                Artboard__c       = sessionArtboardId,
                Requester_Name__c = String.isBlank(requesterName) ? 'A customer' : requesterName,
                Requester_Email__c = email,
                Network_Id__c     = Network.getNetworkId()
            );

        } catch (ArtboardTokenService.ArtboardTokenException e) {
            throw new AuraHandledException(e.getMessage());
        }
    }

    /**
     * Validates a client-supplied artboard Id against the session's Opportunity,
     * returning null (rather than throwing) for anything that doesn't belong to it.
     */
    private static Id resolveSessionArtboardId(String artboardId, Id opportunityId) {
        if (String.isBlank(artboardId)) return null;
        Id candidate;
        try {
            candidate = Id.valueOf(artboardId);
        } catch (Exception e) {
            return null;
        }
        List<Artboard__c> matches = [
            SELECT Id FROM Artboard__c
            WHERE  Id = :candidate
            AND    Opportunity__c = :opportunityId
            LIMIT  1
        ];
        return matches.isEmpty() ? null : matches[0].Id;
    }

    /**
     * Trims and lower-cases an email address; returns null when it is blank,
     * too long for the Email fields, or not a plausible address.
     */
    @TestVisible
    private static String normalizeEmail(String email) {
        if (String.isBlank(email)) return null;
        String trimmed = email.trim().toLowerCase();
        if (trimmed.length() > EMAIL_MAX_LENGTH) return null;
        return EMAIL_PATTERN.matcher(trimmed).matches() ? trimmed : null;
    }

    /**
     * Email for quote / spec sample requests, where it is optional: blank
     * returns null, but a non-blank invalid address is rejected so the
     * reviewer isn't left expecting a copy that can't be sent.
     */
    private static String resolveOptionalEmail(String email) {
        if (String.isBlank(email)) return null;
        String normalized = normalizeEmail(email);
        if (normalized == null) throw new AuraHandledException(INVALID_EMAIL_MESSAGE);
        return normalized;
    }

    /**
     * Special Program entries (case-insensitive) whose styles can't request a
     * spec sample, from Artboard_Review_Setting__mdt.Default. See
     * isBlockedProgram for how an entry matches a product's value.
     * Sample_Blocked_Special_Programs__c: values separated by commas,
     * semicolons or new lines. Falls back to 'Quick' when the setting is blank.
     */
    @TestVisible
    private static Set<String> getSampleBlockedPrograms() {
        String raw = sampleBlockedProgramsOverride;
        if (raw == null) {
            Artboard_Review_Setting__mdt setting =
                Artboard_Review_Setting__mdt.getInstance('Default');
            raw = (setting != null && String.isNotBlank(setting.Sample_Blocked_Special_Programs__c))
                ? setting.Sample_Blocked_Special_Programs__c
                : DEFAULT_SAMPLE_BLOCKED_PROGRAMS;
        }
        return splitProgramValues(raw);
    }

    /**
     * Splits a list of program values (setting text, or a multi-select
     * picklist value) into trimmed, lower-cased entries.
     */
    private static Set<String> splitProgramValues(String raw) {
        Set<String> values = new Set<String>();
        if (String.isBlank(raw)) return values;
        for (String part : raw.split('[,;\\r\\n]+')) {
            if (String.isNotBlank(part)) values.add(part.trim().toLowerCase());
        }
        return values;
    }

    /**
     * Returns the upper-cased product codes, among artboardNames, whose
     * Product2.Special_Program_SAP__c is a blocked program.
     *
     * Artboard__c.Name is the product code. Products on the Opportunity's line
     * items take precedence (a code can exist on several Product2 records);
     * codes with no line item fall back to every Product2 with that code, and
     * are blocked if any of them is in a blocked program.
     *
     * Two SOQL queries, O(n) in the number of artboards and matching products.
     */
    @TestVisible
    private static Set<String> getSampleBlockedProductCodes(Set<String> artboardNames, Id opportunityId) {
        Set<String> blockedCodes = new Set<String>();
        Set<String> blockedPrograms = getSampleBlockedPrograms();
        if (artboardNames == null || artboardNames.isEmpty() || blockedPrograms.isEmpty()) {
            return blockedCodes;
        }

        Set<String> codes = new Set<String>();
        for (String name : artboardNames) {
            if (String.isNotBlank(name)) codes.add(name.trim().toUpperCase());
        }
        if (codes.isEmpty()) return blockedCodes;

        // SOQL '=' / IN on text is case-insensitive, so upper-cased codes match.
        Set<String> codesOnOpportunity = new Set<String>();
        for (OpportunityLineItem oli : [
            SELECT Product2.ProductCode, Product2.Special_Program_SAP__c
            FROM   OpportunityLineItem
            WHERE  OpportunityId = :opportunityId
            AND    Product2.ProductCode IN :codes
        ]) {
            String code = oli.Product2.ProductCode.trim().toUpperCase();
            codesOnOpportunity.add(code);
            if (isBlockedProgram(oli.Product2.Special_Program_SAP__c, blockedPrograms)) {
                blockedCodes.add(code);
            }
        }

        Set<String> remaining = new Set<String>(codes);
        remaining.removeAll(codesOnOpportunity);
        if (!remaining.isEmpty()) {
            for (Product2 p : [
                SELECT ProductCode, Special_Program_SAP__c
                FROM   Product2
                WHERE  ProductCode IN :remaining
            ]) {
                if (isBlockedProgram(p.Special_Program_SAP__c, blockedPrograms)) {
                    blockedCodes.add(p.ProductCode.trim().toUpperCase());
                }
            }
        }
        return blockedCodes;
    }

    /**
     * True when a Special Program value is blocked. Each configured entry
     * matches, ignoring case:
     *   - the field's stored value or, for a picklist, its label; and
     *   - either exactly, or as the leading word(s) of the value, so 'Quick'
     *     matches 'Quick Turn', 'Quick-Turn' and 'QUICK_TURN' but not
     *     'Quickship' or 'Not Quick'.
     * Multi-select values are checked one by one.
     */
    @TestVisible
    private static Boolean isBlockedProgram(Object programValue, Set<String> blockedPrograms) {
        if (programValue == null || blockedPrograms == null || blockedPrograms.isEmpty()) return false;
        for (String value : splitProgramValues(String.valueOf(programValue))) {
            Set<String> candidates = new Set<String>{ value };
            String label = getProgramLabelsByValue().get(value);
            if (label != null) candidates.add(label);
            for (String candidate : candidates) {
                for (String blocked : blockedPrograms) {
                    if (programMatches(candidate, blocked)) return true;
                }
            }
        }
        return false;
    }

    @TestVisible
    private static Boolean programMatches(String candidate, String blocked) {
        if (String.isBlank(candidate) || String.isBlank(blocked)) return false;
        if (candidate == blocked) return true;
        // Leading-word match: the entry followed by a separator (space, -, _, /, etc.).
        return candidate.startsWith(blocked)
            && !candidate.substring(blocked.length(), blocked.length() + 1).isAlphanumeric();
    }

    // Lower-cased picklist API value → lower-cased label for
    // Product2.Special_Program_SAP__c. Empty when the field isn't a picklist.
    private static Map<String, String> programLabelsByValue;
    private static Map<String, String> getProgramLabelsByValue() {
        if (programLabelsByValue == null) {
            programLabelsByValue = new Map<String, String>();
            for (Schema.PicklistEntry entry :
                    Product2.Special_Program_SAP__c.getDescribe().getPicklistValues()) {
                if (String.isNotBlank(entry.getValue()) && String.isNotBlank(entry.getLabel())) {
                    programLabelsByValue.put(entry.getValue().trim().toLowerCase(),
                                             entry.getLabel().trim().toLowerCase());
                }
            }
        }
        return programLabelsByValue;
    }

    private static Boolean isSampleBlocked(String artboardName, Set<String> blockedCodes) {
        return String.isNotBlank(artboardName)
            && blockedCodes.contains(artboardName.trim().toUpperCase());
    }

    /**
     * Renders one Changes Requested line item for the review summary email:
     * artboard name, end user when present, and the customer's comment.
     * Everything user-entered is HTML-escaped.
     */
    private static String buildChangeItem(Artboard__c ab, String comment) {
        String item = '<li style="margin-bottom:8px;"><strong>' +
            ArtboardEmailBuilder.escapeHtml(ab.Name) + '</strong>';
        if (ab.End_User__r != null && String.isNotBlank(ab.End_User__r.Name)) {
            item += ' (' + ArtboardEmailBuilder.escapeHtml(ab.End_User__r.Name) + ')';
        }
        if (String.isNotBlank(comment)) {
            item += '<br/>' +
                ArtboardEmailBuilder.escapeHtml(comment).replace('\n', '<br/>');
        }
        return item + '</li>';
    }

    /**
     * Assembles the Changes Requested block stamped onto the session for the
     * review summary email template. Returns null when nothing needs changes,
     * so the template section renders empty on an all-approved review. Capped
     * below the rich text field's 32,768-character limit — item boundaries are
     * respected so truncation never breaks the HTML mid-tag.
     */
    private static String buildChangesRequestedDetails(List<String> changeItems) {
        if (changeItems == null || changeItems.isEmpty()) return null;

        Integer budget = 30000;
        List<String> kept = new List<String>();
        Integer used = 0;
        Integer omitted = 0;
        for (String item : changeItems) {
            if (used + item.length() > budget) {
                omitted++;
                continue;
            }
            kept.add(item);
            used += item.length();
        }
        if (omitted > 0) {
            kept.add('<li style="margin-bottom:8px;"><em>' + omitted +
                ' more item(s) omitted — see the artboard comments in Salesforce.</em></li>');
        }

        return '<h3 style="color:#1B4F9E;margin:16px 0 8px 0;">Changes Requested</h3>' +
            '<ul style="font-size:15px;padding-left:20px;margin:0;">' +
            String.join(kept, '') +
            '</ul>';
    }

    /**
     * Returns the version history (all ContentVersions) for the file attached
     * to a given artboard. Used to display a version timeline on the review page.
     *
     * @param token       Session token for authentication.
     * @param artboardId  The Artboard__c Id.
     * @return            List of VersionRecord DTOs, newest first.
     */
    @AuraEnabled
    public static List<VersionRecord> getVersionHistory(String token, String artboardId) {
        try {
            Artboard_Review_Session__c session = ArtboardTokenService.validateToken(token);

            // Need Version__c so we know which round is currently active
            List<Artboard__c> artboards = [
                SELECT Id, Version__c
                FROM   Artboard__c
                WHERE  Id = :artboardId
                AND    Opportunity__c = :session.Opportunity__c
                LIMIT  1
            ];
            if (artboards.isEmpty()) throw new AuraHandledException('Artboard not found.');
            Integer currentRound = Integer.valueOf(
                artboards[0].Version__c != null ? artboards[0].Version__c : 1
            );

            // All ContentVersions linked to this artboard, oldest-first (for file URL matching).
            // SYSTEM_MODE so guest users see CDLs regardless of Visibility (see getArtboardFileUrls comment).
            List<ContentDocumentLink> links = Database.queryWithBinds(
                'SELECT ContentDocumentId FROM ContentDocumentLink WHERE LinkedEntityId = :artboardId',
                new Map<String, Object>{ 'artboardId' => artboardId },
                AccessLevel.SYSTEM_MODE
            );
            Set<Id> docIds = new Set<Id>();
            for (ContentDocumentLink cdl : links) docIds.add(cdl.ContentDocumentId);

            List<ContentVersion> versionsAsc = new List<ContentVersion>();
            if (!docIds.isEmpty()) {
                versionsAsc = (List<ContentVersion>) Database.queryWithBinds(
                    'SELECT Id, CreatedDate, IsLatest FROM ContentVersion ' +
                    'WHERE ContentDocumentId IN :docIds ORDER BY CreatedDate ASC',
                    new Map<String, Object>{ 'docIds' => docIds },
                    AccessLevel.SYSTEM_MODE
                );
            }

            // Build CDN/shepherd URL for each ContentVersion
            Map<Id, String> urlByVersionId = new Map<Id, String>();
            if (!versionsAsc.isEmpty()) {
                Set<Id> versionIds = new Set<Id>();
                for (ContentVersion cv : versionsAsc) versionIds.add(cv.Id);

                Map<Id, String> publicUrls = new Map<Id, String>();
                for (ContentDistribution cd : (List<ContentDistribution>) Database.queryWithBinds(
                    'SELECT ContentVersionId, ContentDownloadUrl FROM ContentDistribution ' +
                    'WHERE ContentVersionId IN :versionIds AND PreferencesPasswordRequired = false',
                    new Map<String, Object>{ 'versionIds' => versionIds },
                    AccessLevel.SYSTEM_MODE
                )) {
                    if (!publicUrls.containsKey(cd.ContentVersionId)
                        && !String.isBlank(cd.ContentDownloadUrl)) {
                        publicUrls.put(cd.ContentVersionId, cd.ContentDownloadUrl);
                    }
                }

                Set<Id> missingIds = new Set<Id>(versionIds);
                missingIds.removeAll(publicUrls.keySet());
                if (!missingIds.isEmpty()) {
                    List<ContentDistribution> toCreate = new List<ContentDistribution>();
                    for (Id vId : missingIds) {
                        toCreate.add(new ContentDistribution(
                            Name                             = 'Artboard History',
                            ContentVersionId                 = vId,
                            PreferencesAllowOriginalDownload = true,
                            PreferencesPasswordRequired      = false,
                            PreferencesAllowViewInBrowser    = true,
                            PreferencesNotifyOnVisit         = false
                        ));
                    }
                    Database.insert(toCreate, false, AccessLevel.SYSTEM_MODE);
                    for (ContentDistribution cd : (List<ContentDistribution>) Database.queryWithBinds(
                        'SELECT ContentVersionId, ContentDownloadUrl FROM ContentDistribution ' +
                        'WHERE ContentVersionId IN :missingIds AND PreferencesPasswordRequired = false',
                        new Map<String, Object>{ 'missingIds' => missingIds },
                        AccessLevel.SYSTEM_MODE
                    )) {
                        if (String.isNotBlank(cd.ContentDownloadUrl)) {
                            publicUrls.put(cd.ContentVersionId, cd.ContentDownloadUrl);
                        }
                    }
                }

                String shepherdBase;
                String siteBase = Site.getBaseUrl();
                if (String.isNotBlank(siteBase)) {
                    Integer afterScheme = siteBase.indexOf('://');
                    Integer pathStart   = afterScheme >= 0 ? siteBase.indexOf('/', afterScheme + 3) : -1;
                    shepherdBase = (pathStart > 0) ? siteBase.substring(0, pathStart) : siteBase;
                } else {
                    shepherdBase = URL.getOrgDomainUrl().toExternalForm();
                }

                for (ContentVersion cv : versionsAsc) {
                    urlByVersionId.put(cv.Id,
                        publicUrls.containsKey(cv.Id)
                            ? publicUrls.get(cv.Id)
                            : shepherdBase + '/sfc/servlet.shepherd/version/download/' + cv.Id + '?asPdf=false'
                    );
                }
            }

            // Latest file URL — used for the current round and as a fallback
            String latestUrl = null;
            if (!versionsAsc.isEmpty()) {
                latestUrl = urlByVersionId.get(versionsAsc[versionsAsc.size() - 1].Id);
            }

            // All comments for this artboard, one per round (most recent submission wins)
            // ORDER BY Round__c ASC, Submitted_At__c DESC → first row per round = most recent
            Map<Integer, Artboard_Comment__c> commentByRound = new Map<Integer, Artboard_Comment__c>();
            for (Artboard_Comment__c c : [
                SELECT Round__c, Action__c, Comment__c, Submitted_By_Name__c, Submitted_At__c
                FROM   Artboard_Comment__c
                WHERE  Artboard__c = :artboardId
                ORDER BY Round__c ASC, Submitted_At__c DESC
            ]) {
                Integer r = Integer.valueOf(c.Round__c);
                if (!commentByRound.containsKey(r)) commentByRound.put(r, c);
            }

            // One entry per round: all reviewed rounds + the current (pending) round
            Set<Integer> allRoundSet = new Set<Integer>(commentByRound.keySet());
            allRoundSet.add(currentRound);
            List<Integer> roundsSorted = new List<Integer>(allRoundSet);
            roundsSorted.sort(); // ascending; we'll iterate in reverse for newest-first display

            // Build results newest-first with sequential version numbers (V1 = oldest round)
            List<VersionRecord> result = new List<VersionRecord>();
            Integer seqNum = roundsSorted.size();
            for (Integer i = roundsSorted.size() - 1; i >= 0; i--) {
                Integer round                 = roundsSorted[i];
                Artboard_Comment__c comment   = commentByRound.get(round);

                // Use the most recent file that existed at review time for this round
                String fileUrl = latestUrl;
                if (comment != null && !versionsAsc.isEmpty()) {
                    for (Integer j = versionsAsc.size() - 1; j >= 0; j--) {
                        if (versionsAsc[j].CreatedDate <= comment.Submitted_At__c) {
                            String u = urlByVersionId.get(versionsAsc[j].Id);
                            if (u != null) fileUrl = u;
                            break;
                        }
                    }
                }

                VersionRecord vr  = new VersionRecord();
                vr.versionNumber  = seqNum--;
                vr.isCurrent      = (round == currentRound);
                vr.fileDownloadUrl = fileUrl;

                if (comment != null) {
                    vr.uploadedDate  = comment.Submitted_At__c.format('M/d/yyyy h:mm a');
                    vr.reviewAction  = comment.Action__c;
                    vr.reviewComment = comment.Comment__c;
                    vr.reviewerName  = comment.Submitted_By_Name__c;
                    vr.reviewDate    = comment.Submitted_At__c.format('M/d/yyyy');
                }

                result.add(vr);
            }
            return result;

        } catch (ArtboardTokenService.ArtboardTokenException e) {
            throw new AuraHandledException(e.getMessage());
        }
    }

    /**
     * Returns the latest file attached to one artboard as base64, for the
     * client-side ZIP. Called once per selected artboard, one call at a time,
     * so each file gets a full transaction's heap.
     *
     * Never throws for a file-level problem (missing file, too large, read
     * error): it returns a payload with errorMessage set so the page can build
     * the ZIP from the other files and tell the reviewer what was left out.
     * An invalid or expired token throws AuraHandledException.
     *
     * @param token       Session token for authentication.
     * @param artboardId  Artboard__c Id from the review page (validated against the session).
     * @return            ArtboardFilePayload with base64Data, or with errorMessage.
     */
    @AuraEnabled
    public static ArtboardFilePayload getArtboardFileForZip(String token, String artboardId) {
        ArtboardFilePayload payload = new ArtboardFilePayload();
        payload.artboardId = artboardId;
        try {
            Artboard_Review_Session__c session = ArtboardTokenService.validateToken(token);

            Id candidate = null;
            if (String.isNotBlank(artboardId)) {
                try {
                    candidate = Id.valueOf(artboardId);
                } catch (Exception idEx) {
                    candidate = null;
                }
            }
            if (candidate == null || candidate.getSObjectType() != Artboard__c.SObjectType) {
                payload.errorMessage = 'design not found';
                return payload;
            }

            List<Artboard__c> artboards = [
                SELECT Id, Name
                FROM   Artboard__c
                WHERE  Id = :candidate
                AND    Opportunity__c = :session.Opportunity__c
                AND    Status__c IN :ZIP_DOWNLOADABLE_STATUSES
                LIMIT  1
            ];
            if (artboards.isEmpty()) {
                payload.errorMessage = 'design not found';
                return payload;
            }

            // SYSTEM_MODE: guest users can't see these CDLs otherwise (see getArtboardFileUrls).
            List<ContentDocumentLink> links = Database.queryWithBinds(
                'SELECT ContentDocumentId FROM ContentDocumentLink WHERE LinkedEntityId = :artboardId',
                new Map<String, Object>{ 'artboardId' => candidate },
                AccessLevel.SYSTEM_MODE
            );
            Set<Id> docIds = new Set<Id>();
            for (ContentDocumentLink cdl : links) docIds.add(cdl.ContentDocumentId);
            if (docIds.isEmpty()) {
                payload.errorMessage = 'no file attached';
                return payload;
            }

            // Metadata first, without VersionData, so the size check runs
            // before the file is loaded into heap.
            List<ContentVersion> versions = Database.queryWithBinds(
                'SELECT Id, Title, FileExtension, ContentSize FROM ContentVersion ' +
                'WHERE ContentDocumentId IN :docIds AND IsLatest = true ' +
                'ORDER BY CreatedDate DESC LIMIT 1',
                new Map<String, Object>{ 'docIds' => docIds },
                AccessLevel.SYSTEM_MODE
            );
            if (versions.isEmpty()) {
                payload.errorMessage = 'no file attached';
                return payload;
            }
            ContentVersion meta = versions[0];
            payload.fileName  = buildZipFileName(meta.Title, meta.FileExtension, artboards[0].Name);
            payload.sizeBytes = meta.ContentSize;

            Long fileBytes  = meta.ContentSize != null ? (Long) meta.ContentSize : 0;
            Long heapNeeded = (fileBytes * ZIP_HEAP_FACTOR_NUMERATOR) / ZIP_HEAP_FACTOR_DENOMINATOR
                              + zipHeapMarginBytes;
            Long heapFree   = (Long) Limits.getLimitHeapSize() - (Long) Limits.getHeapSize();
            if (heapNeeded > heapFree) {
                Decimal mb = Decimal.valueOf(fileBytes).divide(1048576, 1);
                payload.errorMessage = 'file too large to add to the ZIP (' + mb + ' MB)';
                return payload;
            }

            List<ContentVersion> withData = Database.queryWithBinds(
                'SELECT VersionData FROM ContentVersion WHERE Id = :versionId',
                new Map<String, Object>{ 'versionId' => meta.Id },
                AccessLevel.SYSTEM_MODE
            );
            if (withData.isEmpty() || withData[0].VersionData == null) {
                payload.errorMessage = 'file could not be read';
                return payload;
            }
            payload.base64Data = EncodingUtil.base64Encode(withData[0].VersionData);
            return payload;

        } catch (ArtboardTokenService.ArtboardTokenException e) {
            throw new AuraHandledException(e.getMessage());
        } catch (Exception e) {
            System.debug(LoggingLevel.ERROR, 'ArtboardReviewController.getArtboardFileForZip ('
                + artboardId + '): ' + e.getTypeName() + ': ' + e.getMessage());
            payload.base64Data   = null;
            payload.errorMessage = 'file could not be read';
            return payload;
        }
    }

    /**
     * File name for an entry in the ZIP: the ContentVersion title, with its
     * extension added if the title lacks one, and with characters that Windows
     * and macOS reject in file names (and path separators) replaced by "_".
     */
    @TestVisible
    private static String buildZipFileName(String title, String extension, String fallbackBase) {
        String base = String.isNotBlank(title) ? title.trim()
                    : (String.isNotBlank(fallbackBase) ? fallbackBase.trim() : 'artboard');
        String ext  = String.isNotBlank(extension) ? extension.trim().toLowerCase() : null;
        if (ext != null && !base.toLowerCase().endsWith('.' + ext)) {
            base += '.' + ext;
        }
        base = base.replaceAll('[\\\\/:*?"<>|\\p{Cntrl}]', '_');
        return String.isBlank(base) ? 'artboard' : base;
    }

    // ─── Private Helpers ──────────────────────────────────────────────────────

    /**
     * Returns a map of Artboard Id → file download URL for the most recently
     * uploaded ContentVersion linked to each artboard record.
     *
     * URL priority:
     *   1. ContentDistribution CDN URL — session-free, works for guests in any context.
     *   2. Experience Cloud shepherd URL — works for guests because ArtboardNotificationQueueable
     *      links files to every Network with Visibility = AllUsers at send time.
     *      Site.getBaseUrl() provides the *.my.site.com origin (guest-accessible);
     *      *.salesforce.com shepherd URLs require a session and are never served to guests.
     *   3. Org-domain shepherd URL — fallback for non-site contexts (internal pages, tests).
     */
    private static Map<Id, String> getArtboardFileUrls(Set<Id> artboardIds) {
        Map<Id, String> result = new Map<Id, String>();
        if (artboardIds.isEmpty()) return result;

        // Query in SYSTEM_MODE so guest users can see ContentDocumentLinks regardless
        // of Visibility. Some prod orgs silently revert AllUsers → InternalUsers on
        // insert, which would otherwise hide all artboard CDLs from guest review users.
        List<ContentDocumentLink> links = Database.queryWithBinds(
            'SELECT ContentDocumentId, LinkedEntityId FROM ContentDocumentLink ' +
            'WHERE LinkedEntityId IN :artboardIds',
            new Map<String, Object>{ 'artboardIds' => artboardIds },
            AccessLevel.SYSTEM_MODE
        );

        Set<Id> docIds = new Set<Id>();
        Map<Id, Id> docToArtboard = new Map<Id, Id>();
        for (ContentDocumentLink link : links) {
            docIds.add(link.ContentDocumentId);
            docToArtboard.put(link.ContentDocumentId, link.LinkedEntityId);
        }
        if (docIds.isEmpty()) return result;

        Map<Id, ContentVersion> versionByDocId = new Map<Id, ContentVersion>();
        for (ContentVersion cv : (List<ContentVersion>) Database.queryWithBinds(
            'SELECT Id, ContentDocumentId FROM ContentVersion ' +
            'WHERE ContentDocumentId IN :docIds AND IsLatest = true',
            new Map<String, Object>{ 'docIds' => docIds },
            AccessLevel.SYSTEM_MODE
        )) {
            if (!versionByDocId.containsKey(cv.ContentDocumentId)) {
                versionByDocId.put(cv.ContentDocumentId, cv);
            }
        }

        Set<Id> versionIds = new Set<Id>();
        for (ContentVersion cv : versionByDocId.values()) versionIds.add(cv.Id);

        // Prefer session-free ContentDistribution CDN URL.
        // ContentDownloadUrl is NOT filterable in SOQL — check in Apex.
        Map<Id, String> publicUrlByVersionId = new Map<Id, String>();
        for (ContentDistribution cd : (List<ContentDistribution>) Database.queryWithBinds(
            'SELECT ContentVersionId, ContentDownloadUrl FROM ContentDistribution ' +
            'WHERE ContentVersionId IN :versionIds AND PreferencesPasswordRequired = false',
            new Map<String, Object>{ 'versionIds' => versionIds },
            AccessLevel.SYSTEM_MODE
        )) {
            if (!publicUrlByVersionId.containsKey(cd.ContentVersionId)
                && !String.isBlank(cd.ContentDownloadUrl)) {
                publicUrlByVersionId.put(cd.ContentVersionId, cd.ContentDownloadUrl);
            }
        }

        // Self-heal: create ContentDistribution for any version not yet covered.
        // The CDN URL is session-free and works for guest users from any domain,
        // making it more reliable than shepherd URLs which depend on site context.
        Set<Id> missingCdVersionIds = new Set<Id>(versionIds);
        missingCdVersionIds.removeAll(publicUrlByVersionId.keySet());
        if (!missingCdVersionIds.isEmpty()) {
            List<ContentDistribution> toCreate = new List<ContentDistribution>();
            for (Id vId : missingCdVersionIds) {
                toCreate.add(new ContentDistribution(
                    Name                             = 'Artboard',
                    ContentVersionId                 = vId,
                    PreferencesAllowOriginalDownload = true,
                    PreferencesPasswordRequired      = false,
                    PreferencesAllowViewInBrowser    = true,
                    PreferencesNotifyOnVisit         = false
                ));
            }
            Database.insert(toCreate, false, AccessLevel.SYSTEM_MODE);
            for (ContentDistribution cd : (List<ContentDistribution>) Database.queryWithBinds(
                'SELECT ContentVersionId, ContentDownloadUrl FROM ContentDistribution ' +
                'WHERE ContentVersionId IN :missingCdVersionIds AND PreferencesPasswordRequired = false',
                new Map<String, Object>{ 'missingCdVersionIds' => missingCdVersionIds },
                AccessLevel.SYSTEM_MODE
            )) {
                if (String.isNotBlank(cd.ContentDownloadUrl)) {
                    publicUrlByVersionId.put(cd.ContentVersionId, cd.ContentDownloadUrl);
                }
            }
        }

        // Determine shepherd base URL.
        // Site.getBaseUrl() returns the Experience Cloud site URL when this Apex runs
        // during a guest page request (e.g. "https://org.my.site.com/prefix").
        // Strip the path to get the origin — that domain is guest-accessible.
        // Site.getBaseUrl() can return blank from @AuraEnabled in some Experience Cloud
        // configurations; fall back to the configured review page URL to extract the
        // site origin so we never accidentally serve the session-required .salesforce.com URL.
        String shepherdBase;
        String siteBase  = Site.getBaseUrl();
        Id     networkId = Network.getNetworkId();
        if (String.isNotBlank(siteBase)) {
            Integer afterScheme = siteBase.indexOf('://');
            Integer pathStart   = afterScheme >= 0 ? siteBase.indexOf('/', afterScheme + 3) : -1;
            shepherdBase = (pathStart > 0) ? siteBase.substring(0, pathStart) : siteBase;

            // Self-healing: if the Queueable missed any files (e.g. the artboard was sent
            // before the fix was deployed, or a file was uploaded after the send), create
            // the AllUsers Network CDL now so the shepherd URL resolves for this guest.
            // without sharing Apex DML runs in system context and bypasses CRUD checks,
            // so this succeeds even though the running user is a guest.
            if (networkId != null) {
                ensureFilesLinkedToNetwork(docIds, networkId);
            }
        } else {
            String reviewBase = ArtboardSettings.getReviewPageBaseUrl();
            if (String.isNotBlank(reviewBase)) {
                Integer afterScheme = reviewBase.indexOf('://');
                Integer pathStart   = afterScheme >= 0 ? reviewBase.indexOf('/', afterScheme + 3) : -1;
                shepherdBase = (pathStart > 0) ? reviewBase.substring(0, pathStart) : reviewBase;
            } else {
                shepherdBase = URL.getOrgDomainUrl().toExternalForm();
            }
        }

        for (ContentVersion cv : versionByDocId.values()) {
            Id artboardId = docToArtboard.get(cv.ContentDocumentId);
            if (artboardId != null && !result.containsKey(artboardId)) {
                String url = publicUrlByVersionId.containsKey(cv.Id)
                    ? publicUrlByVersionId.get(cv.Id)
                    : shepherdBase + '/sfc/servlet.shepherd/version/download/' + cv.Id + '?asPdf=false';
                result.put(artboardId, url);
            }
        }
        return result;
    }

    /**
     * Ensures all given ContentDocument records are linked to the specified Network
     * with Visibility = AllUsers so guest users can load files via the shepherd URL.
     * Handles existing CDLs with wrong visibility by updating rather than inserting
     * (inserting a duplicate CDL fails with DUPLICATE_VALUE).
     */
    private static void ensureFilesLinkedToNetwork(Set<Id> docIds, Id networkId) {
        Map<Id, ContentDocumentLink> existingByDocId = new Map<Id, ContentDocumentLink>();
        for (ContentDocumentLink cdl : [
            SELECT Id, ContentDocumentId, Visibility
            FROM   ContentDocumentLink
            WHERE  LinkedEntityId = :networkId
            AND    ContentDocumentId IN :docIds
        ]) {
            existingByDocId.put(cdl.ContentDocumentId, cdl);
        }

        List<ContentDocumentLink> toInsert = new List<ContentDocumentLink>();
        List<ContentDocumentLink> toUpdate = new List<ContentDocumentLink>();
        for (Id docId : docIds) {
            if (existingByDocId.containsKey(docId)) {
                ContentDocumentLink existing = existingByDocId.get(docId);
                if (existing.Visibility != 'AllUsers') {
                    existing.Visibility = 'AllUsers';
                    toUpdate.add(existing);
                }
            } else {
                toInsert.add(new ContentDocumentLink(
                    LinkedEntityId    = networkId,
                    ContentDocumentId = docId,
                    ShareType         = 'V',
                    Visibility        = 'AllUsers'
                ));
            }
        }
        if (!toInsert.isEmpty()) Database.insert(toInsert, false);
        if (!toUpdate.isEmpty()) Database.update(toUpdate, false);
    }

    /**
     * Returns a guest-accessible URL for the Account's brand logo.
     * Priority:
     *   1. ContentDistribution CDN URL (stable, session-free, no CORS issues)
     *   2. Experience Cloud shepherd URL (interim until CDN URL is populated)
     *   3. fallbackUrl (Brand_Logo_URL__c text field)
     *
     * File selection: image files (PNG/JPG/GIF/SVG) attached to the Account OR
     * the Opportunity. If neither has a linked file, falls back to a title search
     * across all ContentVersions for files named after the account (handles the
     * case where a file was uploaded to an unrelated record or via Chatter).
     */
    private static String getAccountLogoUrl(Id accountId, Id opportunityId, String accountName, String fallbackUrl) {
        System.debug('LOGO: getAccountLogoUrl accountId=' + accountId + ' opportunityId=' + opportunityId + ' accountName=' + accountName + ' fallbackUrl=' + fallbackUrl);
        if (accountId == null && opportunityId == null) {
            System.debug('LOGO: both ids null → returning fallbackUrl');
            return fallbackUrl;
        }

        Set<Id> entityIds = new Set<Id>();
        if (accountId    != null) entityIds.add(accountId);
        if (opportunityId != null) entityIds.add(opportunityId);

        // Guest users cannot see ContentDocumentLinks on Account/Opportunity records
        // (CDL has its own visibility enforcement that ignores `without sharing`).
        // Run in SYSTEM_MODE so the lookup succeeds regardless of guest sharing scope.
        List<ContentDocumentLink> links = Database.queryWithBinds(
            'SELECT ContentDocumentId FROM ContentDocumentLink WHERE LinkedEntityId IN :entityIds',
            new Map<String, Object>{ 'entityIds' => entityIds },
            AccessLevel.SYSTEM_MODE
        );
        System.debug('LOGO: ContentDocumentLinks on Account+Opp = ' + links.size());

        Set<Id> docIds = new Set<Id>();
        if (!links.isEmpty()) {
            for (ContentDocumentLink cdl : links) docIds.add(cdl.ContentDocumentId);
        } else {
            // File may have been uploaded to an unrelated record (Chatter, other object).
            // Search ContentVersion directly by account name so it can be found wherever it lives.
            System.debug('LOGO: no CDL on Account+Opp — falling back to title search for accountName=' + accountName);
            if (String.isNotBlank(accountName)) {
                String titlePattern = '%' + accountName.replace('\\', '\\\\').replace('%', '\\%').replace('_', '\\_') + '%';
                List<ContentVersion> byName = Database.queryWithBinds(
                    'SELECT ContentDocumentId FROM ContentVersion ' +
                    'WHERE IsLatest = true AND Title LIKE :titlePattern ' +
                    'AND FileType IN (\'PNG\', \'JPG\', \'JPEG\', \'GIF\', \'WEBP\', \'SVG\') ' +
                    'ORDER BY CreatedDate DESC LIMIT 5',
                    new Map<String, Object>{ 'titlePattern' => titlePattern },
                    AccessLevel.SYSTEM_MODE
                );
                System.debug('LOGO: title-search by accountName matched ' + byName.size() + ' files');
                for (ContentVersion cv : byName) docIds.add(cv.ContentDocumentId);
            }
            if (docIds.isEmpty()) {
                System.debug('LOGO: no files found anywhere → returning fallbackUrl');
                return fallbackUrl;
            }
        }

        System.debug('LOGO: docIds=' + docIds);

        // Diagnostic: show all ContentVersions so we can confirm which file was selected
        List<ContentVersion> diagVersions = Database.queryWithBinds(
            'SELECT Id, Title, FileType, FileExtension, IsLatest FROM ContentVersion ' +
            'WHERE ContentDocumentId IN :docIds AND IsLatest = true',
            new Map<String, Object>{ 'docIds' => docIds },
            AccessLevel.SYSTEM_MODE
        );
        for (ContentVersion cv : diagVersions) {
            System.debug('LOGO: candidate file → Id=' + cv.Id
                + ' Title=' + cv.Title
                + ' FileType=' + cv.FileType
                + ' FileExtension=' + cv.FileExtension);
        }

        // Prefer image files with 'logo' in the title; fall back to any image on the Account
        List<ContentVersion> candidates = Database.queryWithBinds(
            'SELECT Id, ContentDocumentId, Title, FileType FROM ContentVersion ' +
            'WHERE ContentDocumentId IN :docIds AND IsLatest = true ' +
            'AND FileType IN (\'PNG\', \'JPG\', \'JPEG\', \'GIF\', \'WEBP\', \'SVG\') ' +
            'AND Title LIKE \'%logo%\' ' +
            'ORDER BY CreatedDate DESC LIMIT 1',
            new Map<String, Object>{ 'docIds' => docIds },
            AccessLevel.SYSTEM_MODE
        );
        System.debug('LOGO: logo-titled image matches = ' + candidates.size());
        if (candidates.isEmpty()) {
            candidates = Database.queryWithBinds(
                'SELECT Id, ContentDocumentId, Title, FileType FROM ContentVersion ' +
                'WHERE ContentDocumentId IN :docIds AND IsLatest = true ' +
                'AND FileType IN (\'PNG\', \'JPG\', \'JPEG\', \'GIF\', \'WEBP\', \'SVG\') ' +
                'ORDER BY CreatedDate DESC LIMIT 1',
                new Map<String, Object>{ 'docIds' => docIds },
                AccessLevel.SYSTEM_MODE
            );
            System.debug('LOGO: any-image fallback matches = ' + candidates.size());
        }
        if (candidates.isEmpty()) {
            System.debug('LOGO: no image files matched → returning fallbackUrl');
            return fallbackUrl;
        }

        Id versionId = candidates[0].Id;
        Id logoDocId = candidates[0].ContentDocumentId;
        System.debug('LOGO: selected versionId=' + versionId
            + ' title=' + candidates[0].Title
            + ' fileType=' + candidates[0].FileType);

        // Return existing CDN URL if already populated
        List<ContentDistribution> existingDistros = Database.queryWithBinds(
            'SELECT ContentDownloadUrl FROM ContentDistribution ' +
            'WHERE ContentVersionId = :versionId AND PreferencesPasswordRequired = false LIMIT 1',
            new Map<String, Object>{ 'versionId' => versionId },
            AccessLevel.SYSTEM_MODE
        );
        for (ContentDistribution cd : existingDistros) {
            if (String.isNotBlank(cd.ContentDownloadUrl)) {
                System.debug('LOGO: using existing CDN URL = ' + cd.ContentDownloadUrl);
                return cd.ContentDownloadUrl;
            }
        }

        // Create ContentDistribution for guest access
        Database.insert(new ContentDistribution(
            Name                             = 'Brand Logo',
            ContentVersionId                 = versionId,
            PreferencesAllowOriginalDownload = true,
            PreferencesPasswordRequired      = false,
            PreferencesAllowViewInBrowser    = true,
            PreferencesNotifyOnVisit         = false
        ), false, AccessLevel.SYSTEM_MODE);
        System.debug('LOGO: created new ContentDistribution');

        // CDN URL is sometimes available immediately; check again
        List<ContentDistribution> newDistros = Database.queryWithBinds(
            'SELECT ContentDownloadUrl FROM ContentDistribution ' +
            'WHERE ContentVersionId = :versionId AND PreferencesPasswordRequired = false LIMIT 1',
            new Map<String, Object>{ 'versionId' => versionId },
            AccessLevel.SYSTEM_MODE
        );
        for (ContentDistribution cd : newDistros) {
            if (String.isNotBlank(cd.ContentDownloadUrl)) {
                System.debug('LOGO: CDN URL now available = ' + cd.ContentDownloadUrl);
                return cd.ContentDownloadUrl;
            }
        }

        // Salesforce populates ContentDownloadUrl asynchronously, so CDN URL may not be
        // ready yet on the first request after upload. Link the file to the Experience
        // Cloud Network so the shepherd URL is accessible to guest users in the meantime.
        Id networkId = Network.getNetworkId();
        System.debug('LOGO: CDN URL not yet populated, networkId=' + networkId);
        if (networkId != null) {
            ensureFilesLinkedToNetwork(new Set<Id>{ logoDocId }, networkId);
        }

        String siteBase = Site.getBaseUrl();
        System.debug('LOGO: Site.getBaseUrl() = ' + siteBase);
        if (String.isNotBlank(siteBase)) {
            Integer afterScheme = siteBase.indexOf('://');
            Integer pathStart   = afterScheme >= 0 ? siteBase.indexOf('/', afterScheme + 3) : -1;
            String shepherdBase = (pathStart > 0) ? siteBase.substring(0, pathStart) : siteBase;
            String url = shepherdBase + '/sfc/servlet.shepherd/version/download/' + versionId + '?asPdf=false';
            System.debug('LOGO: returning shepherd URL = ' + url);
            return url;
        }

        System.debug('LOGO: no siteBase — returning fallbackUrl = ' + fallbackUrl);
        return fallbackUrl;
    }
}
