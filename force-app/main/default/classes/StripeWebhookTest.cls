@IsTest
private class StripeWebhookTest {

    // Not a real secret. Tests sign their own payloads with it.
    private static final String SECRET = 'test_signing_secret';

    private static void useSettings(String paidStage) {
        StripeSettings.testSettings = new Stripe_Settings__mdt(
            Signing_Secret__c = SECRET, Paid_Stage__c = paidStage);
    }

    private static Opportunity createOpportunity(Decimal amount) {
        Opportunity record = new Opportunity(
            Name = 'Website order', StageName = 'Prospecting', CloseDate = Date.today().addDays(10), Amount = amount);
        insert record;
        return record;
    }

    private static Opportunity reload(Id recordId) {
        return [
            SELECT StageName, Stripe_Payment_Status__c, Stripe_Payment_Intent__c, Stripe_Amount_Paid__c,
                   Stripe_Amount_Refunded__c, Stripe_Currency__c, Stripe_Last_Error__c, Stripe_Paid_At__c
              FROM Opportunity WHERE Id = :recordId
        ];
    }

    private static String event(String id, String eventType, Map<String, Object> source) {
        return JSON.serialize(new Map<String, Object>{
            'id' => id,
            'type' => eventType,
            'created' => 1700000000,
            'data' => new Map<String, Object>{ 'object' => source }
        });
    }

    private static Stripe_Event__e platformEvent(String id, Map<String, Object> source) {
        String eventType = 'checkout.session.completed';
        return new Stripe_Event__e(
            Event_Id__c = id, Event_Type__c = eventType, Payload__c = event(id, eventType, source));
    }

    private static Map<String, Object> checkout(Id opportunityId, Integer amount, String paymentStatus) {
        return new Map<String, Object>{
            'client_reference_id' => opportunityId,
            'payment_intent' => 'pi_1',
            'payment_status' => paymentStatus,
            'amount_total' => amount,
            'currency' => UserInfo.getDefaultCurrency().toLowerCase()
        };
    }

    private static Map<String, Object> refund(Integer amount, Boolean full) {
        return new Map<String, Object>{
            'payment_intent' => 'pi_1', 'amount_refunded' => amount, 'refunded' => full,
            'currency' => UserInfo.getDefaultCurrency().toLowerCase()
        };
    }

    private static Integer post(String payload, String signature) {
        RestRequest request = new RestRequest();
        request.httpMethod = 'POST';
        request.requestURI = '/services/apexrest/stripe/webhook';
        request.requestBody = Blob.valueOf(payload);
        request.addHeader('stripe-signature', signature);
        RestContext.request = request;
        RestContext.response = new RestResponse();
        StripeWebhook.receive();
        return RestContext.response.statusCode;
    }

    private static Integer postSigned(String payload) {
        String timestamp = String.valueOf(Datetime.now().getTime() / 1000);
        return post(payload, 't=' + timestamp + ',v1=' + StripeSignature.sign(timestamp, payload, SECRET));
    }

    @IsTest
    static void signatureMatchesIndependentValue() {
        // Expected value calculated outside Salesforce with Python's hmac module.
        String payload = '{"id":"evt_1","type":"checkout.session.completed"}';
        String expected = '18b0fbcfbb6ff4d518a1f87f3857ac849fbd5d6d6e4249f699039b397a9ce29d';
        Datetime signedAt = Datetime.newInstance(1700000000L * 1000);
        String header = 't=1700000000,v1=0000,v1=' + expected + ',v0=ignored';

        Assert.areEqual(expected, StripeSignature.sign('1700000000', payload, SECRET));
        Assert.isTrue(StripeSignature.isValid(payload, header, SECRET, signedAt), 'Any matching v1 is accepted');
        Assert.isFalse(StripeSignature.isValid(payload + ' ', header, SECRET, signedAt), 'Changed body');
        Assert.isFalse(StripeSignature.isValid(payload, header, 'other', signedAt), 'Wrong secret');
        Assert.isFalse(StripeSignature.isValid(payload, header, SECRET, signedAt.addMinutes(6)), 'Replayed');
        Assert.isFalse(StripeSignature.isValid(payload, 'v1=' + expected, SECRET, signedAt), 'No timestamp');
        Assert.isFalse(StripeSignature.isValid(payload, null, SECRET, signedAt), 'No header');
    }

    @IsTest
    static void forgedRequestIsRejected() {
        useSettings(null);
        Opportunity record = createOpportunity(100);
        String payload = event('evt_1', 'checkout.session.completed', checkout(record.Id, 10000, 'paid'));

        Test.startTest();
        Integer statusCode = post(payload, 't=' + Datetime.now().getTime() / 1000 + ',v1=forged');
        Test.stopTest();

        Assert.areEqual(400, statusCode);
        Assert.isNull(reload(record.Id).Stripe_Payment_Status__c);
    }

    @IsTest
    static void paidCheckoutUpdatesOpportunityOnce() {
        useSettings(null);
        Opportunity record = createOpportunity(105.50);
        String payload = event('evt_1', 'checkout.session.completed', checkout(record.Id, 10550, 'paid'));
        Decimal expectedAmount = StripeAmount.toDecimal(10550, UserInfo.getDefaultCurrency());

        Test.startTest();
        Assert.areEqual(200, postSigned(payload));
        Test.getEventBus().deliver();
        Assert.areEqual(200, postSigned(payload), 'A repeated delivery is accepted');
        Test.getEventBus().deliver();
        Test.stopTest();

        Opportunity updated = reload(record.Id);
        Assert.areEqual('Paid', updated.Stripe_Payment_Status__c);
        Assert.areEqual(expectedAmount, updated.Stripe_Amount_Paid__c);
        Assert.areEqual('pi_1', updated.Stripe_Payment_Intent__c);
        Assert.areEqual(1, [SELECT COUNT() FROM Stripe_Event_Log__c WHERE Status__c = 'Processed']);
    }

    @IsTest
    static void stageMovesOnlyWhenTheFullAmountIsPaid() {
        useSettings('Closed Won');
        Opportunity full = createOpportunity(100);
        Opportunity partial = createOpportunity(50000);
        Map<String, Object> partialPayment = checkout(partial.Id, 100, 'paid');
        partialPayment.put('payment_intent', 'pi_2');

        Test.startTest();
        StripeEventProcessor.process(new List<Stripe_Event__e>{
            platformEvent('evt_1', checkout(full.Id, 10000, 'paid')),
            platformEvent('evt_2', partialPayment)
        });
        Test.stopTest();

        Assert.areEqual('Closed Won', reload(full.Id).StageName);
        Assert.areEqual('Paid', reload(partial.Id).Stripe_Payment_Status__c);
        Assert.areEqual('Prospecting', reload(partial.Id).StageName);
    }

    @IsTest
    static void refundWinsOverLateCheckoutEvent() {
        useSettings(null);
        Opportunity record = createOpportunity(100);

        Test.startTest();
        postSigned(event('evt_1', 'checkout.session.completed', checkout(record.Id, 10000, 'paid')));
        postSigned(event('evt_2', 'charge.refunded', refund(2500, false)));
        postSigned(event('evt_3', 'checkout.session.completed', checkout(record.Id, 10000, 'unpaid')));
        Test.getEventBus().deliver();
        Test.stopTest();

        Opportunity updated = reload(record.Id);
        Assert.areEqual('Partially Refunded', updated.Stripe_Payment_Status__c);
        Assert.areEqual(
            StripeAmount.toDecimal(2500, UserInfo.getDefaultCurrency()), updated.Stripe_Amount_Refunded__c);
        Assert.areEqual(1, [SELECT COUNT() FROM Stripe_Event_Log__c WHERE Status__c = 'Skipped']);
    }

    @IsTest
    static void failedPaymentStoresTheReason() {
        useSettings(null);
        Opportunity record = createOpportunity(100);

        Test.startTest();
        postSigned(event('evt_1', 'payment_intent.payment_failed', new Map<String, Object>{
            'id' => 'pi_1', 'currency' => 'usd',
            'metadata' => new Map<String, Object>{ 'opportunity_id' => record.Id },
            'last_payment_error' => new Map<String, Object>{ 'message' => 'Your card was declined.' }
        }));
        Test.getEventBus().deliver();
        Test.stopTest();

        Opportunity updated = reload(record.Id);
        Assert.areEqual('Failed', updated.Stripe_Payment_Status__c);
        Assert.areEqual('Your card was declined.', updated.Stripe_Last_Error__c);
    }

    @IsTest
    static void unmatchedAndUnhandledEventsAreSafe() {
        useSettings(null);
        Map<String, Object> source = checkout(null, 100, 'paid');
        source.put('client_reference_id', 'not-an-id');

        Test.startTest();
        Assert.areEqual(200, postSigned(event('evt_1', 'checkout.session.completed', source)));
        Assert.areEqual(200, postSigned(event('evt_2', 'customer.created', new Map<String, Object>())));
        Test.getEventBus().deliver();
        Test.stopTest();

        List<Stripe_Event_Log__c> logs = [SELECT Event_Id__c, Status__c FROM Stripe_Event_Log__c];
        Assert.areEqual(1, logs.size(), 'Unhandled event types are not logged');
        Assert.areEqual('Unmatched', logs[0].Status__c);
    }

    @IsTest
    static void processesTwoHundredEventsInOneTransaction() {
        useSettings(null);
        List<Opportunity> records = new List<Opportunity>();
        for (Integer i = 0; i < 200; i++) {
            records.add(new Opportunity(
                Name = 'Order ' + i, StageName = 'Prospecting', CloseDate = Date.today(), Amount = 10));
        }
        insert records;
        List<Stripe_Event__e> events = new List<Stripe_Event__e>();
        for (Integer i = 0; i < 200; i++) {
            Map<String, Object> source = checkout(records[i].Id, 1000, 'paid');
            source.put('payment_intent', 'pi_' + i);
            events.add(platformEvent('evt_' + i, source));
        }

        Test.startTest();
        Integer queriesBefore = Limits.getQueries();
        StripeEventProcessor.process(events);
        Integer queriesUsed = Limits.getQueries() - queriesBefore;
        Test.stopTest();

        Assert.areEqual(200, [SELECT COUNT() FROM Opportunity WHERE Stripe_Payment_Status__c = 'Paid']);
        Assert.isTrue(queriesUsed < 20, 'Queries must not grow with the number of events');
    }

    @IsTest
    static void convertsCurrencyUnits() {
        Assert.areEqual(10.50, StripeAmount.toDecimal(1050, 'usd'));
        Assert.areEqual(1050, StripeAmount.toDecimal(1050, 'JPY'));
        Assert.areEqual(1.050, StripeAmount.toDecimal(1050, 'KWD'));
        Assert.isNull(StripeAmount.toDecimal(null, 'USD'));
    }
}
