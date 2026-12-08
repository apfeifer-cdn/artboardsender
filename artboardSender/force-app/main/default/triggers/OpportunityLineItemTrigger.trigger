trigger OpportunityLineItemTrigger on OpportunityLineItem (after insert) {
    if (Trigger.isAfter && Trigger.isInsert) {
        OpportunityLineItemTriggerHandler.afterInsert(Trigger.new);
    }
}
