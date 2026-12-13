# Typeee's privacy principle

**People must be able to use Typeee without giving us any personal data, even an email address.** We must have no way to identify a user or reconstruct their activity from the systems we operate.

## What this means for contributors

- Keep Typeee account-free. Never send names, email addresses, credentials or persistent user or device identifiers to us.
- Keep writing, corrections, instructions and dictionary entries out of Typeee infrastructure. Never upload local diagnostics to us.
- Send no telemetry. Do not keep IP addresses, request logs, usage histories, payment details or purchase histories. Check the defaults of hosting, logging and error reporting tools.
- Apply the same rules to services that handle data on our behalf. A vendor keeping a user directory for Typeee would still violate this principle.

Users control what they save on their Mac, including settings, credentials, dictionaries and optional [local logs](guide.md#local-activity-log). When they choose an external AI provider, they deal directly with that provider. Explain what leaves the Mac and whose retention policy applies, including for [software update checks](guide.md#privacy-and-editing-limits).

## When to revisit managed cloud

**Typeee Cloud is on hold.** Revisit it only if users repeatedly ask for setup help and their feedback shows that obtaining or configuring an API key is a real barrier for nontechnical users. Use voluntary feedback to identify the steps people find difficult. Do not track onboarding or keep a list of affected users.

First try simplifying setup with the user's chosen provider. If that still leaves people stuck, any managed service must be optional, open source and replaceable. Local proofreading and direct provider connections must keep working if the service disappears. If a proposal requires keeping user data, it fails this principle even when it makes setup easier.
