/**
 * StripeWebhook
 *
 * Public endpoint for Stripe: POST /services/apexrest/stripe/webhook
 *
 * It does three things only: verify the signature, publish a platform event, answer.
 * The guest user that runs this class never reads or writes business records.
 */
@RestResource(urlMapping='/stripe/webhook/*')
global with sharing class StripeWebhook {

    @TestVisible
    private static final Integer MAX_PAYLOAD_LENGTH = 131072;

    @HttpPost
    global static void receive() {
        try {
            handle(RestContext.request);
        } catch (Exception e) {
            // A 5xx makes Stripe retry later. Details go to the log, not to the caller.
            System.debug(LoggingLevel.ERROR, 'Stripe webhook failed: ' + e.getMessage());
            respond(500, 'Temporary error');
        }
    }

    private static void handle(RestRequest request) {
        String payload = readBody(request);
        String signature = header(request, 'Stripe-Signature');
        if (!StripeSignature.isValid(payload, signature, StripeSettings.signingSecret(), Datetime.now())) {
            respond(400, 'Invalid signature');
            return;
        }

        Map<String, Object> event = (Map<String, Object>) JSON.deserializeUntyped(payload);
        String eventType = (String) event.get('type');
        if (!StripeEventProcessor.HANDLED_TYPES.contains(eventType)) {
            respond(200, 'Ignored');
            return;
        }
        if (payload.length() > MAX_PAYLOAD_LENGTH) {
            respond(500, 'Payload too large');
            return;
        }

        Database.SaveResult result = EventBus.publish(new Stripe_Event__e(
            Event_Id__c = (String) event.get('id'),
            Event_Type__c = eventType,
            Payload__c = payload
        ));
        if (result.isSuccess()) {
            respond(200, 'Accepted');
        } else {
            respond(500, 'Temporary error');
        }
    }

    private static String readBody(RestRequest request) {
        try {
            return request.requestBody == null ? null : request.requestBody.toString();
        } catch (Exception notUtf8) {
            return null;
        }
    }

    /** Header names are case-insensitive in HTTP, but not in an Apex map. */
    private static String header(RestRequest request, String name) {
        for (String key : request.headers.keySet()) {
            if (name.equalsIgnoreCase(key)) {
                return request.headers.get(key);
            }
        }
        return null;
    }

    private static void respond(Integer statusCode, String message) {
        RestContext.response.statusCode = statusCode;
        RestContext.response.addHeader('Content-Type', 'application/json');
        RestContext.response.responseBody =
            Blob.valueOf(JSON.serialize(new Map<String, String>{ 'message' => message }));
    }
}
