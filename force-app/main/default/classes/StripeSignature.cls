/**
 * StripeSignature
 *
 * Verifies the Stripe-Signature header of a webhook request:
 * HMAC-SHA256 over "<timestamp>.<raw body>" with the endpoint's signing secret.
 *
 * Header example: t=1700000000,v1=5257a8...,v1=9f31c2...
 * Stripe sends several v1 values while a secret is being rolled. One match is enough.
 */
public with sharing class StripeSignature {

    /** Requests signed longer ago than this are refused, which stops replay attacks. */
    @TestVisible
    private static final Long TOLERANCE_SECONDS = 300;

    public static Boolean isValid(String payload, String header, String secret, Datetime now) {
        if (String.isBlank(payload) || String.isBlank(header) || String.isBlank(secret)) {
            return false;
        }

        String timestamp;
        List<String> candidates = new List<String>();
        for (String part : header.split(',')) {
            String key = part.substringBefore('=').trim();
            String value = part.substringAfter('=').trim();
            if (key == 't') {
                timestamp = value;
            } else if (key == 'v1') {
                candidates.add(value);
            }
        }
        if (timestamp == null || !Pattern.matches('[0-9]{1,12}', timestamp)) {
            return false;
        }
        if (Math.abs(now.getTime() / 1000 - Long.valueOf(timestamp)) > TOLERANCE_SECONDS) {
            return false;
        }

        String expected = sign(timestamp, payload, secret);
        Boolean matched = false;
        for (String candidate : candidates) {
            matched = constantTimeEquals(expected, candidate) || matched;
        }
        return matched;
    }

    @TestVisible
    private static String sign(String timestamp, String payload, String secret) {
        return EncodingUtil.convertToHex(Crypto.generateMac(
            'HmacSHA256', Blob.valueOf(timestamp + '.' + payload), Blob.valueOf(secret)));
    }

    /** Compares every character, so response time does not reveal how much of a guess was right. */
    @TestVisible
    private static Boolean constantTimeEquals(String a, String b) {
        if (a == null || b == null || a.length() != b.length()) {
            return false;
        }
        Integer difference = 0;
        for (Integer i = 0; i < a.length(); i++) {
            difference |= a.charAt(i) ^ b.charAt(i);
        }
        return difference == 0;
    }
}
