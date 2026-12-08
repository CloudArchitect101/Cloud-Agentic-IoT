'use strict';

// Dec 2: a patient asked the portal chat for a nurse, said "Confirm", and the
// agent answered "I have sent your request to the care team", yet no Case was
// made. The debug log showed only Get My Devices: Request a Nurse never ran.
// The one-word "Confirm" was routed away from My Room, the only subagent that
// can send the request, and the subagent it reached said "sent" anyway.
// These checks keep the routing and the "no Case number, no claim" rule.

const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const agent = fs.readFileSync(path.join(__dirname, '../..',
  'force-app/main/default/aiAuthoringBundles/Patient_Portal_Agent/Patient_Portal_Agent.agent'), 'utf8');

/** The text of one top-level block (start_agent or subagent), up to the next. */
function block(header) {
  const start = agent.indexOf(header);
  assert.ok(start >= 0, `${header} exists`);
  const next = agent.slice(start + header.length).search(/\n(subagent|start_agent) /);
  return next < 0 ? agent.slice(start) : agent.slice(start, start + header.length + next);
}

test('only My Room can send a nurse request', () => {
  for (const m of agent.matchAll(/@actions\.request_nurse\b/g)) {
    const before = agent.slice(0, m.index);
    const owner = [...before.matchAll(/\n(subagent \w+|start_agent \w+):/g)].pop()[1];
    assert.equal(owner, 'subagent my_room', 'request_nurse is used outside my_room');
  }
});

test('the router sends a confirmation back to My Room', () => {
  const router = block('start_agent agent_router:');
  assert.match(router, /Confirming a nurse request always goes to my room/);
  assert.match(router, /go_to_my_room: @utils\.transition to @subagent\.my_room/);
});

test('every other subagent hands nurse requests to My Room and never claims one was sent', () => {
  for (const name of ['off_topic', 'ambiguous_question']) {
    const b = block(`subagent ${name}:`);
    assert.match(b, /go_to_my_room: @utils\.transition to @subagent\.my_room/, `${name} can go to my_room`);
    assert.match(b, /Never say a request was sent/, `${name} never claims a request was sent`);
  }
});

test('My Room claims a request only with the Case number the action returned', () => {
  const room = block('subagent my_room:');
  assert.match(room, /Never say a request was sent, or that a nurse is coming, unless \{!@actions\.request_nurse\} ran and returned a Case number/);
});

// Dec 8: the patient answered the confirmation question with "yes" and the
// agent replied "Someone will come to help you soon" with no Case number, and
// no Case was made. Typing "Confirm" right after did make one. My Room must
// treat any short yes as the confirmation and run the action in that turn.
test('My Room treats any short yes as the confirmation and runs the action in that turn', () => {
  const room = block('subagent my_room:');
  assert.match(room, /Any short yes to that question is a confirmation: yes, yeah, yep, ok, okay, sure, confirm/);
  assert.match(room, /On a confirmation, run \{!@actions\.request_nurse\} in that same turn, before you write any reply/);
  assert.match(room, /do not answer a confirmation in words alone/);
});
