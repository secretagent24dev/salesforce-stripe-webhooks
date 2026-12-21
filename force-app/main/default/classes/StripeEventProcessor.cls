/**
 * StripeEventProcessor
 *
 * Applies Stripe events to Opportunities and logs the outcome of each one.
 * Stripe can deliver the same event more than once, so finished events are skipped by event ID.
 *
 * Runs without sharing: the platform event trigger runs as the Automated Process user,
 * which owns no Opportunities. The signature was already checked in StripeWebhook.
 */
public without sharing class StripeEventProcessor {

    public static final Set<String> HANDLED_TYPES = new Set<String>{
        'checkout.session.completed',
        'checkout.session.async_payment_succeeded',
        'checkout.session.async_payment_failed',
        'payment_intent.payment_failed',
        'charge.refunded'
    };

    /** Finished. Events in any other status can be sent again from the Stripe Dashboard. */
    private static final Set<String> FINAL_STATUSES = new Set<String>{ 'Processed', 'Skipped' };

    private Map<String, Stripe_Event_Log__c> logs = new Map<String, Stripe_Event_Log__c>();
    private Map<String, StripePayment> payments = new Map<String, StripePayment>();
    private Map<Id, Opportunity> opportunities = new Map<Id, Opportunity>();
    private Map<String, Id> opportunityByIntent = new Map<String, Id>();

    public static void process(List<Stripe_Event__e> events) {
        new StripeEventProcessor().run(events);
    }

    private void run(List<Stripe_Event__e> events) {
        parseNewEvents(events);
        loadOpportunities();

        String paidStage = StripeSettings.paidStage();
        Map<Id, Opportunity> changed = new Map<Id, Opportunity>();
        for (String eventId : payments.keySet()) {
            StripePayment payment = payments.get(eventId);
            Stripe_Event_Log__c log = logs.get(eventId);
            Opportunity record = findOpportunity(payment);
            if (record == null) {
                log.Status__c = 'Unmatched';
                log.Message__c = 'No Opportunity for this payment.';
                continue;
            }
            log.Opportunity__c = record.Id;
            if (payment.applyTo(record, paidStage)) {
                log.Status__c = 'Processed';
                changed.put(record.Id, record);
                if (payment.paymentIntentId != null) {
                    opportunityByIntent.put(payment.paymentIntentId, record.Id);
                }
            } else {
                log.Status__c = 'Skipped';
                log.Message__c = 'A newer payment state is already saved.';
            }
        }

        save(changed.values());
        Database.upsert(logs.values(), Stripe_Event_Log__c.Event_Id__c, false);
    }

    private void parseNewEvents(List<Stripe_Event__e> events) {
        Set<String> eventIds = new Set<String>();
        for (Stripe_Event__e event : events) {
            eventIds.add(event.Event_Id__c);
        }
        Set<String> finished = new Set<String>();
        for (Stripe_Event_Log__c log : [
            SELECT Event_Id__c FROM Stripe_Event_Log__c
             WHERE Event_Id__c IN :eventIds AND Status__c IN :FINAL_STATUSES
        ]) {
            finished.add(log.Event_Id__c);
        }

        for (Stripe_Event__e event : events) {
            if (finished.contains(event.Event_Id__c) || logs.containsKey(event.Event_Id__c)) {
                continue;
            }
            Stripe_Event_Log__c log = new Stripe_Event_Log__c(
                Event_Id__c = event.Event_Id__c, Event_Type__c = event.Event_Type__c, Message__c = null);
            logs.put(event.Event_Id__c, log);
            try {
                payments.put(event.Event_Id__c, StripePayment.parse(event.Event_Type__c, event.Payload__c));
            } catch (Exception e) {
                log.Status__c = 'Error';
                log.Message__c = ('Unexpected payload: ' + e.getMessage()).left(255);
            }
        }
    }

    private void loadOpportunities() {
        Set<Id> ids = new Set<Id>();
        Set<String> intents = new Set<String>();
        for (StripePayment payment : payments.values()) {
            if (payment.opportunityId != null) {
                ids.add(payment.opportunityId);
            }
            if (payment.paymentIntentId != null) {
                intents.add(payment.paymentIntentId);
            }
        }
        for (Opportunity record : [
            SELECT Id, Amount, StageName, Stripe_Payment_Status__c, Stripe_Payment_Intent__c,
                   Stripe_Amount_Refunded__c
              FROM Opportunity
             WHERE Id IN :ids OR Stripe_Payment_Intent__c IN :intents
        ]) {
            opportunities.put(record.Id, record);
            if (record.Stripe_Payment_Intent__c != null) {
                opportunityByIntent.put(record.Stripe_Payment_Intent__c, record.Id);
            }
        }
    }

    private Opportunity findOpportunity(StripePayment payment) {
        Id recordId = payment.opportunityId != null
            ? payment.opportunityId
            : opportunityByIntent.get(payment.paymentIntentId);
        return recordId == null ? null : opportunities.get(recordId);
    }

    /** One blocked Opportunity (validation rule, record lock) must not stop the others. */
    private void save(List<Opportunity> records) {
        List<Database.SaveResult> results = Database.update(records, false);
        for (Integer i = 0; i < results.size(); i++) {
            if (results[i].isSuccess()) {
                continue;
            }
            for (Stripe_Event_Log__c log : logs.values()) {
                if (log.Opportunity__c == records[i].Id && log.Status__c == 'Processed') {
                    log.Status__c = 'Error';
                    log.Message__c = results[i].getErrors()[0].getMessage().left(255);
                }
            }
        }
    }
}
