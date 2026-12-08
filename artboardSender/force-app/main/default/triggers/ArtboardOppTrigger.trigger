/**
 * ArtboardOppTrigger
 * Single trigger on Opportunity for the artboard review workflow.
 * All logic delegated to ArtboardOppTriggerHandler.
 */
trigger ArtboardOppTrigger on Opportunity (after update) {
    if (Trigger.isAfter && Trigger.isUpdate) {
        ArtboardOppTriggerHandler.afterUpdate(Trigger.new, Trigger.oldMap);
    }
}
