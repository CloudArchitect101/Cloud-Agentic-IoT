'use strict';

// Dec 4: on a fresh org the portal chat opened but the Patient Portal Agent
// never joined. The first chat went to Care_Team_Queue as plain queue routing,
// and Flow Builder showed the routing flow's Fallback Queue empty. The template
// set the agent in both botId and copilotId; Flow Builder saves an Agentforce
// Service Agent as copilotId only, with the queue in queueId and
// fallbackQueueId. After saving that shape in Flow Builder, a new chat went
// straight to the agent. These checks keep the template in that shape.

const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const flow = fs.readFileSync(path.join(__dirname, '../..',
  'salesforce-templates/portal-routing/Route_Patient_Portal_Chat.flow'), 'utf8');

/** The value of one Route Work input, or undefined when the flow lacks it. */
function input(name) {
  const re = new RegExp(`<name>${name}</name>\\s*<value>\\s*<(\\w+)>([^<]*)</\\1>`);
  const m = flow.match(re);
  return m ? m[2] : undefined;
}

test('routes to the agent as Copilot by copilotId, never by botId', () => {
  assert.equal(input('routingType'), 'Copilot');
  assert.equal(input('copilotId'), '__BOT_ID__');
  assert.equal(input('botId'), undefined, 'botId next to copilotId made the chat fall back to the queue');
});

test('names Care_Team_Queue as both the queue and the fallback queue', () => {
  assert.equal(input('queueId'), '__QUEUE_ID__');
  assert.equal(input('fallbackQueueId'), '__QUEUE_ID__');
  assert.equal(input('isQueueVariable'), 'false');
});

test('is deployed active', () => {
  assert.match(flow, /<status>Active<\/status>/);
});
