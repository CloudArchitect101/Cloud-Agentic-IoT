# Run it for a customer: from kickoff to business review

> [!TIP]
> This page builds on the [use case scenarios](TRY-IT.md). Each use case below points to the scenario that shows it working, with its video. Nothing here needs a new install step.

The [use case scenarios](TRY-IT.md) prove every feature works. This page is what comes after that, when you run the platform for a customer: agree what success means, take them live, prove the value, keep it working and grow it. Nine use cases follow that order, from the kickoff meeting to the executive business review. Each one gives the customer's situation, what to show from the scenarios, what to do with the customer, what to measure, and what it costs.

| # | Stage | Use case | Show | Measure |
|---|---|---|---|---|
| [1](#use-case-1) | Kickoff | [Agree what success means before go-live](#use-case-1) | Install + scenario check boxes, Value Assumption | As-is baseline, time to first value |
| [2](#use-case-2) | Go-live | [A signal nobody acts on in time](#use-case-2) | [Scenario 1](TRY-IT.md#scenario-1) | Minutes from signal to action |
| [3](#use-case-3) | Go-live | [An AI agent on the website: does it pay for itself?](#use-case-3) | [Scenario 7](TRY-IT.md#scenario-7), [scenario 10](TRY-IT.md#scenario-10) | Deflection vs break-even |
| [4](#use-case-4) | Go-live | [Trust before the AI talks to anyone](#use-case-4) | [Scenario 2](TRY-IT.md#scenario-2), [agent evals](AGENT-EVALS.md) | hit@1, hit@3, MRR |
| [5](#use-case-5) | Adoption | [Meet the team where it works](#use-case-5) | [Scenario 6](TRY-IT.md#scenario-6) | Lookups done outside Salesforce |
| [6](#use-case-6) | Review | [The executive business review](#use-case-6) | [Scenario 10](TRY-IT.md#scenario-10) | Net value a week |
| [7](#use-case-7) | Support | [An escalation: "it worked in the demo"](#use-case-7) | [Scenario 11](TRY-IT.md#scenario-11), [Troubleshooting](TROUBLESHOOTING.md) | Time to resolve, repeat issues |
| [8](#use-case-8) | Expansion | [From pilot to production](#use-case-8) | [Cost model](COST-MODEL.md), [Salesforce limits](SALESFORCE-LIMITS.md), [Migration runbook](MIGRATION-RUNBOOK.md) | Cost per customer, headroom per limit |
| [9](#use-case-9) | Feedback | [The customer's ideas back to the product](#use-case-9) | [Community suggestions](https://github.com/CloudArchitect101/Cloud-Agentic-IoT/issues?q=label%3Acommunity-suggestion) | Suggestions answered |

The numbers below are the ones the platform ships with or measured in the test org. The value numbers are illustrative until you replace them with the customer's own ([Business Value](BUSINESS-VALUE.md#before-and-after-as-is--to-be)).

## Kickoff

<a id="use-case-1"></a>
### 1. Agree what success means before go-live

**Situation.** The contract is signed. Operations wants fewer missed alerts, the care team wants less checking by hand, IT wants nothing to break, and nobody has written down what success means.

**Show.** The [Quick Install Guide](INSTALL.md): one path, about 1 hour plus 1 hour for the use case scenarios. The [use case scenarios](TRY-IT.md): each ends with a "Check before you go on" box. Then Setup → **Custom Metadata Types** → **Value Assumption** → **Default**.

**Do with the customer.**
1. Ask each stakeholder for the one number they would show their manager in 90 days, and who owns it.
2. Replace the shipped as-is values (3 minutes a manual check, 12 checks a device a day, $55 a staff hour) with the customer's. That conversation is half the value of the dashboard.
3. Choose how to get the baseline: set Phase to `Baseline` for a week or two before go-live, or enter the customer's stated numbers and keep Phase `After`.
4. Turn the scenarios they care about into the acceptance test: one check box, one owner, one sign-off each.

**Measure.** The as-is baseline, agreed before any configuration, and time to first value.

**Cost.** Nothing extra: the assumptions are custom metadata, so changing one needs no code or deploy.

## Go-live

<a id="use-case-2"></a>
### 2. A signal nobody acts on in time

**Situation.** Signals arrive, but a person sees them too late. As is, a high reading checked by hand every two hours goes unnoticed for about an hour on average.

**Show.** [Scenario 1](TRY-IT.md#scenario-1): the device's own motor turns within about 5 s, one Case opens in Care_Team_Queue in under two minutes, and the corp ticket gauge rings until someone closes the Case. Then the **Faster response %** tile on the [Business Value](BUSINESS-VALUE.md) dashboard.

**Do with the customer.**
1. Agree what counts as a signal worth a person, who owns it, and how fast they must act.
2. Route it to one queue, one open Case per device, so nobody gets the same alert twice. A new Case opens only after the reading went back below the alert temperature.
3. Show the emergency stop: add `PatientVitalsTriggerHandler` to **Integration Control** → **Bypass Handlers**, and no more Cases open, with no deploy.

**Measure.** Minutes from the signal to someone acting on it, against the 60-minute as-is baseline.

**Cost.** AWS is about $0.08 per device a month for every reading ([COST-MODEL.md](COST-MODEL.md)).

<a id="use-case-3"></a>
### 3. An AI agent on the website: does it pay for itself?

**Situation.** The customer has an AI agent in the chat on their website, and the finance lead asks whether it is worth what it costs.

**Show.** [Scenario 7](TRY-IT.md#scenario-7): the patient asks "What is my temperature?", then "I need a nurse". The agent answers from that patient's own device and opens a Case only after the patient confirms. Then the **Chats the agent handled %** and **Deflection vs break-even** tiles ([scenario 10](TRY-IT.md#scenario-10)).

**Do with the customer.**
1. Work out the break-even together. A chat costs about 3 actions × $0.10 = $0.30. The nurse visit it replaces is 5 minutes at $55 an hour, $4.58. So the agent breaks even when it handles about 7% of chats alone, and each handled chat above that saves about $4.28.
2. Read real conversations to find where they end. The [agent evals](AGENT-EVALS.md) found that "Please escalate it" handed the chat to a human instead of opening a Case: a finding only real conversations show.
3. Change one thing at a time and measure a week before the next change.
4. Check the estimate monthly against Setup → **Digital Wallet**: Apex can't read Flex Credit use per conversation.

**Measure.** Share of chats the agent handled without a nurse, against the break-even line.

**Cost.** A portal member is about $10 a month, an agent action about $0.10 ([COST-MODEL.md §7](COST-MODEL.md#7-patient-portal-react-site-enhanced-chat-and-agentforce-voice)).

<a id="use-case-4"></a>
### 4. Trust before the AI talks to anyone

**Situation.** IT and compliance won't let an AI agent near patients until they know what it can see, what it can do, and how anyone knows it is right.

**Show.** [Scenario 2](TRY-IT.md#scenario-2): the Patient Care Agent cites the procedure it used (SOP-WARD-001, say) and asks for confirmation before it escalates. Then the [agent evals results](AGENT-EVALS.md#results) and [Guardrails](GUARDRAILS-AND-MCP.md).

**Do with the customer.** Answer three questions on one page, then offer a small pilot with an off switch.
1. **What it can see.** The portal agent takes the patient's identity from the verified chat, so it reads only that patient's devices. Personal data is masked before the agent gets it.
2. **What it can do.** Every device command is checked outside the model (allowed commands, settings, ranges) before it is published.
3. **How you know it's right.** Answers cite the procedure and its version. The SOP retrieval eval scored hit@1 93%, hit@3 100% and MRR 0.96 on 15 cases, and the out-of-scope question correctly got no passage.

**Measure.** Retrieval quality (hit@1, hit@3, MRR) and the test cases passing, rerun after every change (`scripts/eval-agents.sh Dev`).

**Cost.** The SOP search costs under a cent a month; each agent action about $0.10.

## Adoption

<a id="use-case-5"></a>
### 5. Meet the team where it works

**Situation.** Three months after go-live, the team still misses updates: they work in Slack, not in Salesforce.

**Show.** [Scenario 6](TRY-IT.md#scenario-6): `/patient-status PatientExternalESP32` answers privately with the live reading, and the Patient Care Agent answers a DM as the person's own Salesforce user.

**Do with the customer.**
1. Watch two or three people do their real work, and note where they look first.
2. Bring the answer there: the Slack command and the agent in Slack need no change to the Salesforce side.

**Measure.** Share of lookups done outside Salesforce, and alerts picked up within the agreed time.

**Cost.** Each `/patient-status` is well under a thousandth of a cent in AWS and one Salesforce API call; the free Slack plan is enough.

## Review

<a id="use-case-6"></a>
### 6. The executive business review

**Situation.** It's month three. The executive who signed wants to know what they got for the money, and whether to roll it out further.

**Show.** [Scenario 10](TRY-IT.md#scenario-10): the app's **Home** tab. Costs and limits, the Business Value dashboard (net value over 7 days, chats handled, response time before and after, hours avoided) and the Data Cloud value card.

**Do with the customer.** Send the numbers a week ahead, then run the review in four parts:
1. **The goals** agreed at kickoff ([use case 1](#use-case-1)).
2. **The result against the baseline**, led by one number: net value a week (staff time value minus Agentforce and AWS cost). On the Data Cloud card, two devices replace 36 staff hours of manual checks a month, worth $1,980 at $55 an hour, against about $10 of Data Cloud credits.
3. **What changed and why**, including what is still an estimate. Every snapshot keeps an Assumptions text with the exact values it used, so any number can be traced.
4. **Next quarter**, with one ask.

**Measure.** Net value a week, return on Data Cloud, AWS per device per month.

**Cost.** Reading the budget is free; the spend card costs under a cent a month ([SPEND-AND-LIMITS.md](SPEND-AND-LIMITS.md)).

## Support

<a id="use-case-7"></a>
### 7. An escalation: "it worked in the demo"

**Situation.** After go-live in a new org, patients open the portal chat, but no agent ever joins. The customer is unhappy. This happened on a real install.

**Show.** [Scenario 11](TRY-IT.md#scenario-11): work outward from the symptom to the first hop that went quiet: the Asset's Connection, the alarms, the logs, the firmware and the deployed commits. Then [Troubleshooting](TROUBLESHOOTING.md), where every issue found has its cause and fix.

**Do with the customer.**
1. Acknowledge it, give one named contact and a time for the next update.
2. Reproduce it on the standard setup. The cause here: the routing flow set the agent in two fields, while Flow Builder saves an Agentforce Service Agent in one, so the chat went as plain queue work to a queue where nobody was online.
3. Fix it so it can't come back: the template now has Flow Builder's shape, and a test checks it.
4. Write up the cause and the fix, so the next customer never meets it.

**Measure.** Time to resolve, and repeat issues: none, because each fix ships with a test.

**Cost.** Reading alarms and logs costs nothing extra; the alarms email whoever `ALARM_EMAIL` named.

## Expansion

<a id="use-case-8"></a>
### 8. From pilot to production

**Situation.** The pilot worked. The customer wants more teams and more devices, and asks what it will cost and what will break first.

**Show.** The [cost model's worked examples](COST-MODEL.md#5-worked-examples-monthly-cad-), [Salesforce limits at 1, 10,000 and 1,000,000 devices](SALESFORCE-LIMITS.md) and the [Migration runbook](MIGRATION-RUNBOOK.md).

**Do with the customer.**
1. Price both stages. Pilot: 2 internal users and 100 customers, about CA$485 a month, with the free Foundations credits covering the agent. Production: 10 users and 10,000 customers, about CA$11,060 a month, with Agentforce the largest line.
2. Say what breaks first before they find it. A million devices fit in 49% of a one-licence org's daily API calls, but data storage runs out first, platform event deliveries reach 80%, and Data Cloud credits need rollups ([SCALING.md](SCALING.md)).
3. Plan the rollout in phases, each with a rollback tested before it runs. Do the one irreversible step (certificates on the fleet) in batches, starting with one, and remove the old setup last.

**Measure.** Cost per customer a month (about CA$0.82 to 3.43) and the headroom on each limit: a test fails the change if any tier goes over 80%.

**Cost.** As above; the agent's cost follows conversations, the same as its value.

## Feedback

<a id="use-case-9"></a>
### 9. The customer's ideas back to the product

**Situation.** Users keep asking for something the platform doesn't do yet.

**Show.** The repo's [community suggestions](https://github.com/CloudArchitect101/Cloud-Agentic-IoT/issues?q=label%3Acommunity-suggestion): each is a public issue that credits the person who suggested it and links their comment, for example the alert when a monitored device stops sending readings ([#172](https://github.com/CloudArchitect101/Cloud-Agentic-IoT/issues/172)).

**Do with the customer.**
1. Write the suggestion up as a requirement: who asked, what it costs them today, and any workaround.
2. Decide, build or explain why not, and link the change to the issue.
3. Go back to the person who asked with what was done. People keep giving feedback when they see it used.

**Measure.** Suggestions answered, and days from suggestion to reply.

**Cost.** Time only.

---

[← Docs home](index.md) · [Use case scenarios](TRY-IT.md) · [Business Value](BUSINESS-VALUE.md) · [Cost model](COST-MODEL.md) · [Troubleshooting](TROUBLESHOOTING.md)
