/**
 * Processes Stripe events in groups of 200. Salesforce can deliver up to 2,000 at once,
 * so the checkpoint tells it where to continue, in a new transaction with fresh limits.
 */
trigger StripeEventTrigger on Stripe_Event__e (after insert) {
    final Integer GROUP_SIZE = 200;
    List<Stripe_Event__e> events = new List<Stripe_Event__e>();
    for (Stripe_Event__e event : Trigger.new) {
        if (events.size() == GROUP_SIZE) {
            EventBus.TriggerContext.currentContext().setResumeCheckpoint(events[GROUP_SIZE - 1].ReplayId);
            break;
        }
        events.add(event);
    }
    StripeEventProcessor.process(events);
}
