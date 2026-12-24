# Stripe Webhooks for Salesforce (Apex)

Show Stripe payments on Salesforce **Opportunities** in near real time: paid, failed, pending and refunded. Plain Apex, no middleware and no package to buy.

**📖 Step-by-step guide:** [Stripe Webhooks in Salesforce Apex: Verified, Idempotent, In Order](https://secretagent24.com/stripe-webhooks-salesforce-apex)

Included:

- **`StripeWebhook`**: public endpoint that verifies the signature, publishes a platform event and answers Stripe right away.
- **`StripeSignature`**: HMAC-SHA256 check with replay protection and support for secret rotation, tested against a value calculated outside Salesforce.
- **`StripeEventProcessor`** and **`StripePayment`**: match the payment to an Opportunity, apply it in the right order and never process the same event twice.
- **`Stripe_Event_Log__c`**: one row per event, with the outcome.
- **Unit tests**, including forged requests, duplicates, late events and 200 events in one transaction.

## How it works

```
Stripe ──► Salesforce Site ──► StripeWebhook ──► Stripe_Event__e ──► StripeEventProcessor ──► Opportunity
                               (guest user)      (platform event)    (Automated Process)      Stripe_Event_Log__c
                               verify, publish,
                               answer 200
```

The guest user never reads or writes business records. If processing fails, the event is logged as *Error* and you can resend it from Stripe.

| Stripe event | Result on the Opportunity |
| --- | --- |
| `checkout.session.completed` | Paid, or Pending for bank debits and other delayed methods |
| `checkout.session.async_payment_succeeded` / `_failed` | Paid / Failed |
| `payment_intent.payment_failed` | Failed, with the reason |
| `charge.refunded` | Refunded or Partially Refunded, with the amount |

## Setup

### 1. Deploy

```bash
sf org login web --alias my-org
sf project deploy start --target-org my-org
sf org assign permset --name Stripe_Payments_Viewer --target-org my-org
```

Add the Stripe fields to your Opportunity page layout.

### 2. Create the public endpoint

1. Setup → **Sites** → create a site and activate it.
2. Assign the **Stripe Webhook Guest** permission set to the site's guest user (site → **Public Access Settings** → **View Users**).

Your endpoint is `https://<your-site-domain>/services/apexrest/stripe/webhook`.

### 3. Connect Stripe

1. Stripe Dashboard → **Webhooks** → add the endpoint and select the five events from the table above.
2. Copy the **signing secret**.
3. Salesforce Setup → **Custom Metadata Types** → **Stripe Settings** → **Manage Records** → **New**: name `Default`, paste the signing secret. **Paid Stage** is optional.

### 4. Tell Stripe which Opportunity is being paid

**Payment Link:** add the Opportunity Id to the URL. A formula field is enough:

```
"https://buy.stripe.com/your-link?client_reference_id=" & CASESAFEID(Id)
```

**Checkout Session created with the API:** set `client_reference_id`, and also `payment_intent_data[metadata][opportunity_id]` so failed payments can be matched.

## Design decisions

- **"Paid" does not mean "Closed Won".** The customer can edit `client_reference_id` in a link, so the stage moves only when the payment covers the full Amount in the default currency.
- **Order does not matter.** Webhooks can arrive late or out of order. A payment never goes back from Refunded to Paid.
- **Currencies are converted correctly.** 1050 is 10.50 USD, 1050 JPY and 1.050 KWD.
- **One latest payment per Opportunity.** For instalments, add a child Payment object and write to it in `StripePayment.applyTo`.

## Troubleshooting

| Status in the log | Meaning |
| --- | --- |
| Unmatched | No Opportunity Id and no known payment. Fix the link, then resend the event from Stripe. |
| Skipped | A newer state was already saved. Nothing to do. |
| Error | The Opportunity could not be saved, for example because of a validation rule. Fix it, then resend. |

Stripe shows **400**: the signing secret is wrong. **500**: the `Default` settings record is missing.

## Run the tests

```bash
sf apex run test --class-names StripeWebhookTest --result-format human --code-coverage --target-org my-org
```

## Security

Never commit the signing secret. It belongs only in the Custom Metadata record in your org, where administrators can see it. This project never needs your Stripe API key.

## License

MIT. See [LICENSE](LICENSE).

---

Built by **[Secret Agent 24](https://secretagent24.com)**: Salesforce consulting, Agentforce and AI integrations.

- 📖 Guide: [Stripe Webhooks in Salesforce Apex: Verified, Idempotent, In Order](https://secretagent24.com/stripe-webhooks-salesforce-apex)
- 🛠️ Need this built for your org? [Salesforce Apex & LWC development](https://secretagent24.com/salesforce-apex-lwc-development)
- 📚 More: [all Salesforce guides](https://secretagent24.com/guides)

*Salesforce and Apex are trademarks of Salesforce, Inc. Stripe is a trademark of Stripe, Inc. This project is independent and not affiliated with these companies.*
