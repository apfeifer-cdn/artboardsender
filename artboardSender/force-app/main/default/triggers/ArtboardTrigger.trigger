/**
 * ArtboardTrigger
 * Single trigger on Artboard__c — all logic delegated to ArtboardTriggerHandler.
 */
trigger ArtboardTrigger on Artboard__c (after update) {
    if (Trigger.isAfter && Trigger.isUpdate) {
        ArtboardTriggerHandler.afterUpdate(Trigger.newMap, Trigger.oldMap);
    }
}
