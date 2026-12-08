/**
 * ContentDocumentLinkTrigger
 *
 * Ensures that image files uploaded to Account records are visible to
 * Experience Cloud guest users (e.g. the artboard review page guest
 * reading a brand logo). The Salesforce UI creates CDLs with
 * Visibility='InternalUsers' by default, which blocks guest access
 * even when Apex runs in SYSTEM_MODE.
 */
trigger ContentDocumentLinkTrigger on ContentDocumentLink (before insert) {
    ContentDocumentLinkTriggerHandler.beforeInsert(Trigger.new);
}
