#!/usr/bin/env node
'use strict';

/*
 * uninstall-manifest.js <package.xml> <out dir>
 *
 * Turns the manifest `sf project generate manifest` made from the repo's
 * Salesforce source into what scripts/uninstall-salesforce.sh deploys to
 * delete it: <out dir>/destructiveChanges.xml with every member the repo
 * created, and <out dir>/package.xml, empty, which a destructive deploy needs.
 *
 * Kept out of the list, because they are Salesforce's own and only extended
 * here, never created by the install:
 *   - standard objects (CustomObject: Asset, Case): their custom fields,
 *     record types and validation rules are listed one by one instead;
 *   - standard value sets (CaseOrigin): Salesforce never deletes one.
 *
 * Also kept out, because Salesforce refuses to delete them through the API,
 * and reset instead (see reset() below):
 *   - fields of standard objects (Asset.AccountId: its lookup filter stays);
 *   - page layouts of standard objects (an object's only layout);
 *   - record types (deactivated instead).
 *
 * Added, because the install makes them outside force-app: the two published
 * agents, the Integration External Client App and its policy
 * (salesforce-templates/integration-app) and the portal's routing flow
 * (salesforce-templates/portal-routing).
 *
 * An optional third argument names a file of more "Type<TAB>member" lines
 * found in the org, such as the agents' planners (one per published version).
 *
 * uninstall-manifest.js --list <file> <out dir>
 *
 * The same two files for a later pass: <file> holds one "Type<TAB>member"
 * per line, the components the previous pass could not delete yet.
 *
 * uninstall-manifest.js --reset <source dir> <out dir>
 *
 * Writes <out dir>/reset/, a metadata-API folder to deploy before the delete:
 * each Experience Cloud site taken offline, each standard object's page layout without the project's fields, quick
 * actions and related lists, and each record type deactivated. Prints how
 * many components it holds.
 *
 * Exported for the tests: parse(), build(), render(), resetLayout().
 */

const fs = require('node:fs');
const path = require('node:path');

const API_VERSION = '67.0';

const EXTRA = [
  ['Bot', 'Patient_Care_Agent'],
  ['Bot', 'Patient_Portal_Agent'],
  ['ExternalClientApplication', 'Cloud_Agentic_IoT_Integration'],
  ['ExtlClntAppOauthConfigurablePolicies', 'Cloud_Agentic_IoT_Integration_oauthPlcy'],
  // Salesforce makes these three with the app. Left out, the delete deploy
  // reported the app deleted while it stayed (first real run, Dec 3).
  ['ExtlClntAppOauthSettings', 'Cloud_Agentic_IoT_Integration_oauth'],
  ['ExtlClntAppGlobalOauthSettings', 'Cloud_Agentic_IoT_Integration_glbloauth'],
  ['ExtlClntAppConfigurablePolicies', 'Cloud_Agentic_IoT_Integration_defaultPolicy'],
  ['Flow', 'Route_Patient_Portal_Chat'],
];

// What the patient portal site keeps in the org: no API or Setup page
// deletes an Experience Cloud site, and Salesforce refuses to delete what a
// site still uses. The uninstall takes the site offline, lists these as kept
// and still finishes cleanly (Vitaly, Dec 3). Anything else left is a failure.
const SITE_HELD = [
  ['Network', /^patientPortal$/],
  ['CustomSite', /^patientPortal$/],
  ['UIBundle', /^patientPortal$/],
  ['DigitalExperience', /^site\/patientPortal1(\.|$)/],
  ['DigitalExperienceBundle', /^site\/patientPortal1$/],
  ['DigitalExperienceConfig', /^patientPortal1$/],
  ['PermissionSet', /^Patient_Portal_User$/],
  ['Flow', /^Route_Patient_Portal_Chat$/],
  ['QueueRoutingConfig', /^Care_Team_Chat$/],
  ['Bot', /^(Patient_Care_Agent|Patient_Portal_Agent)$/],
  // A published version's planner stays with its kept Bot ("invalid cross
  // reference id" on the delete, scratch org, Dec 28).
  ['GenAiPlannerBundle', /^(Patient_Care_Agent|Patient_Portal_Agent)(_v\d+)?$/],
];
const siteHeld = (type, member) => SITE_HELD.some(([t, re]) => t === type && re.test(member));

const NEVER_DELETED_TYPES = new Set(['StandardValueSet']);

/** A custom object's API name ends in __c, __mdt, __e, __b, __x or __kav. */
const isCustomObject = (name) => /__[a-z]+$/i.test(name);

/** [[type, member], ...] from a package.xml's text. */
function parse(xml) {
  const out = [];
  const typeBlocks = xml.match(/<types>[\s\S]*?<\/types>/g) || [];
  for (const block of typeBlocks) {
    const name = (block.match(/<name>([^<]+)<\/name>/) || [])[1];
    if (!name) continue;
    for (const m of block.matchAll(/<members>([^<]+)<\/members>/g)) out.push([name.trim(), m[1].trim()]);
  }
  return out;
}

/** What to delete: the repo's members minus Salesforce's own, plus EXTRA, sorted, no repeats. */
function build(members) {
  const keep = members.filter(([type, member]) => {
    if (NEVER_DELETED_TYPES.has(type)) return false;
    if (member === '*') return false;
    if (type === 'CustomObject' && !isCustomObject(member)) return false;
    if (type === 'CustomField' && !/__c$/i.test(member)) return false;
    if (type === 'Layout' && !isCustomObject(member.split('-')[0])) return false;
    if (type === 'RecordType') return false;
    return true;
  });
  const seen = new Set();
  const out = [];
  for (const [type, member] of [...keep, ...EXTRA]) {
    const key = `${type}:${member}`;
    if (seen.has(key)) continue;
    seen.add(key);
    out.push([type, member]);
  }
  return out.sort((a, b) => (a[0] + a[1]).localeCompare(b[0] + b[1]));
}

const escapeXml = (s) => s.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;');

/** A package.xml's text for these members (none: an empty package). */
function render(members) {
  const byType = new Map();
  for (const [type, member] of members) {
    if (!byType.has(type)) byType.set(type, []);
    byType.get(type).push(member);
  }
  const types = [...byType.keys()].sort().map((type) => {
    const lines = byType.get(type).map((m) => `        <members>${escapeXml(m)}</members>`).join('\n');
    return `    <types>\n${lines}\n        <name>${type}</name>\n    </types>\n`;
  }).join('');
  return '<?xml version="1.0" encoding="UTF-8"?>\n'
    + '<Package xmlns="http://soap.sforce.com/2006/04/metadata">\n'
    + `${types}    <version>${API_VERSION}</version>\n</Package>\n`;
}

/**
 * A standard object's layout with the project's custom fields, quick actions
 * and related lists taken off. RecordTypeId goes too: the record types are the
 * project's, and the same deploy deactivates them, after which Salesforce
 * refuses the field on the layout ("no CustomField named Asset.RecordTypeId").
 */
function resetLayout(xml) {
  let out = xml
    .replace(/[ \t]*<layoutItems>(?:(?!<\/layoutItems>)[\s\S])*?<field>(?:[A-Za-z0-9_]+__c|RecordTypeId)<\/field>[\s\S]*?<\/layoutItems>\r?\n/g, '')
    .replace(/[ \t]*<platformActionListItems>(?:(?!<\/platformActionListItems>)[\s\S])*?<actionType>QuickAction<\/actionType>[\s\S]*?<\/platformActionListItems>\r?\n/g, '')
    .replace(/[ \t]*<relatedLists>(?:(?!<\/relatedLists>)[\s\S])*?<relatedList>[A-Za-z0-9_]+__c\.[A-Za-z0-9_]+<\/relatedList>[\s\S]*?<\/relatedLists>\r?\n/g, '');
  let n = 0;
  out = out.replace(/<platformActionList>[\s\S]*?<\/platformActionList>/, (list) => list.replace(/<sortOrder>\d+<\/sortOrder>/g, () => `<sortOrder>${n++}</sortOrder>`));
  return out;
}

/** The --reset folder: standard objects' layouts reset, record types deactivated. Returns its members. */
function writeReset(sourceDir, outDir) {
  const dir = path.join(outDir, 'reset');
  fs.mkdirSync(path.join(dir, 'layouts'), { recursive: true });
  fs.mkdirSync(path.join(dir, 'objects'), { recursive: true });
  const members = [];
  // Each Experience Cloud site taken offline (DownForMaintenance): the
  // Metadata API can take a site offline but never delete it, and Setup's
  // Delete button needs it offline first.
  const networks = path.join(sourceDir, 'networks');
  for (const f of fs.existsSync(networks) ? fs.readdirSync(networks) : []) {
    const name = f.replace(/\.network-meta\.xml$/, '');
    if (name === f) continue;
    fs.mkdirSync(path.join(dir, 'networks'), { recursive: true });
    const xml = fs.readFileSync(path.join(networks, f), 'utf8').replace(/<status>[^<]*<\/status>/, '<status>DownForMaintenance</status>');
    fs.writeFileSync(path.join(dir, 'networks', `${name}.network`), xml);
    members.push(['Network', name]);
  }
  const layouts = path.join(sourceDir, 'layouts');
  for (const f of fs.existsSync(layouts) ? fs.readdirSync(layouts) : []) {
    const name = f.replace(/\.layout-meta\.xml$/, '');
    if (name === f || isCustomObject(name.split('-')[0])) continue;
    fs.writeFileSync(path.join(dir, 'layouts', `${name}.layout`), resetLayout(fs.readFileSync(path.join(layouts, f), 'utf8')));
    members.push(['Layout', name]);
  }
  const objects = path.join(sourceDir, 'objects');
  for (const obj of fs.existsSync(objects) ? fs.readdirSync(objects) : []) {
    const rtDir = path.join(objects, obj, 'recordTypes');
    if (!fs.existsSync(rtDir)) continue;
    const types = [];
    for (const f of fs.readdirSync(rtDir)) {
      const name = f.replace(/\.recordType-meta\.xml$/, '');
      if (name === f) continue;
      const label = (fs.readFileSync(path.join(rtDir, f), 'utf8').match(/<label>([^<]+)<\/label>/) || [])[1] || name;
      types.push(`    <recordTypes>\n        <fullName>${name}</fullName>\n        <active>false</active>\n        <label>${label}</label>\n    </recordTypes>\n`);
      members.push(['RecordType', `${obj}.${name}`]);
    }
    if (types.length) {
      fs.writeFileSync(path.join(dir, 'objects', `${obj}.object`),
        '<?xml version="1.0" encoding="UTF-8"?>\n<CustomObject xmlns="http://soap.sforce.com/2006/04/metadata">\n'
        + types.join('') + '</CustomObject>\n');
    }
  }
  fs.writeFileSync(path.join(dir, 'package.xml'), render(members));
  return members;
}

/**
 * Split what the passes could not delete into kept and left. Kept is the
 * site's own (SITE_HELD) and, from there on, whatever Salesforce says it keeps
 * because of something already kept: a published agent version holds its
 * actions' Apex classes, a kept class holds the fields and objects it names,
 * a kept object holds its only layout (scratch org, Dec 28: 65 components).
 * Anything left for another reason is a failure.
 */
function splitHeld(rows) {
  const kept = rows.filter(([t, m]) => siteHeld(t, m));
  let left = rows.filter((r) => !kept.includes(r));
  const agentsKept = () => kept.some(([t]) => t === 'Bot' || t === 'GenAiPlannerBundle');
  const keptNames = () => new Set(kept.flatMap(([, m]) => [m, m.split('.').pop()]));
  const heldBy = ([type, member, reason = '']) => {
    if (/Generative AI (Function|Conversation|Planner)/i.test(reason)) return agentsKept();
    const names = keptNames();
    if (type === 'Layout' && /only layout/i.test(reason)) return names.has(member.split('-')[0]);
    if (!/referenced elsewhere|used by another feature|relationships? to it/i.test(reason)) return false;
    const user = reason.split(': ').pop().split(' - ').pop().trim().replace(/[.\s]+$/, '');
    return names.has(user);
  };
  for (;;) {
    const more = left.filter(heldBy);
    if (!more.length) break;
    kept.push(...more);
    left = left.filter((r) => !more.includes(r));
  }
  return { kept, left };
}

const NOT_FOUND = /not found|no .* named|does not exist|cannot find/i;

/** What one delete deploy's answer means for the members it named. */
function readAnswer(batch, answer) {
  const body = answer.result || answer.data || {};
  let failures = (body.details || {}).componentFailures || [];
  if (!Array.isArray(failures)) failures = [failures];
  const clean = (t) => String(t || '').replace(/[\t\n]/g, ' ');
  const gone = new Set();
  const stays = [];
  for (const f of failures) {
    const problem = clean(f.problem);
    if (NOT_FOUND.test(problem)) {
      // Already gone. Salesforce lists some of these without a component
      // type, the member only in the text ("No Bot named: X found").
      if (f.componentType) gone.add(f.fullName);
      const named = problem.match(/named:? ([^ ]+) found/i);
      if (named) gone.add(named[1]);
    } else if (f.componentType) {
      stays.push([f.componentType, f.fullName, problem]);
    }
  }
  const refused = failures.length === 0 && answer.status != null && answer.status !== 0;
  const failedWhole = body.status === 'Failed' || refused;
  if (!failedWhole) return { failedWhole, why: '', stays, retry: [] };
  const why = [answer.message, body.errorMessage, body.errorStatusCode, answer.name]
    .filter(Boolean).map(clean).join(' / ') || 'Salesforce gave no reason';
  // A custom metadata record whose type is already deleted fails the whole
  // deploy ("Custom metadata type X__mdt is not available in this
  // organization", Dec 28): the record went with its type.
  const noType = why.match(/Custom metadata type (\w+)__mdt is not available/i);
  if (noType) for (const [t, m] of batch) if (t === 'CustomMetadata' && m.startsWith(`${noType[1]}.`)) gone.add(m);
  const complained = new Set(stays.map(([t, m]) => `${t}\t${m}`));
  const retry = batch.filter(([t, m]) => !complained.has(`${t}\t${m}`) && !gone.has(m)).map(([t, m]) => [t, m]);
  return { failedWhole, why, stays, retry };
}

if (require.main === module) {
  const args = process.argv.slice(2);
  if (args[0] === '--extra') {
    // The members made outside force-app, one "Type<TAB>member" per line.
    for (const [t, m] of EXTRA) console.log(`${t}\t${m}`);
    process.exit(0);
  }
  if (args[0] === '--site-held') {
    // --site-held <remaining.tsv> <kept.tsv> <left.tsv>: split the components
    // the passes could not delete into the site's (kept) and the rest (left).
    const [file, keptFile, leftFile] = args.slice(1);
    const lines = fs.readFileSync(file, 'utf8').split(/\r?\n/).filter(Boolean);
    // One line per component: Salesforce can answer twice for one, with two
    // reasons (UIBundle patientPortal, scratch org, Dec 28).
    const seen = new Set();
    const once = lines.filter((l) => { const k = l.split('\t').slice(0, 2).join('\t'); return !seen.has(k) && seen.add(k); });
    const { kept, left } = splitHeld(once.map((l) => l.split('\t')));
    fs.writeFileSync(keptFile, kept.map((l) => `${l.join('\t')}\n`).join(''));
    fs.writeFileSync(leftFile, left.map((l) => `${l.join('\t')}\n`).join(''));
    process.exit(0);
  }
  if (args[0] === '--answer') {
    // --answer <batch.tsv> <answer.json> <stays.tsv> <retry.tsv>: read one
    // delete deploy's answer. Prints "applied", or "failed<TAB>why" when the
    // deploy failed as a whole: then nothing in it was deleted, whatever its
    // component list says (scratch org, Dec 28), and retry.tsv names the
    // members Salesforce had no complaint about, to send again without the rest.
    const [batchFile, answerFile, staysFile, retryFile] = args.slice(1);
    const batch = fs.readFileSync(batchFile, 'utf8').split(/\r?\n/).filter(Boolean).map((l) => l.split('\t'));
    const { failedWhole, why, stays, retry } = readAnswer(batch, JSON.parse(fs.readFileSync(answerFile, 'utf8')));
    fs.writeFileSync(staysFile, stays.map((l) => `${l.join('\t')}\n`).join(''));
    fs.writeFileSync(retryFile, retry.map((l) => `${l.join('\t')}\n`).join(''));
    console.log(failedWhole ? `failed\t${why}` : 'applied');
    process.exit(0);
  }
  if (args[0] === '--reset') {
    if (!args[1] || !args[2]) {
      console.error('usage: uninstall-manifest.js --reset <source dir> <out dir>');
      process.exit(2);
    }
    console.log(writeReset(args[1], args[2]).length);
    process.exit(0);
  }
  const fromList = args[0] === '--list';
  const [source, outDir, extraFile] = fromList ? args.slice(1) : args;
  if (!source || !outDir) {
    console.error('usage: uninstall-manifest.js <package.xml> <out dir> | --list <file> <out dir>');
    process.exit(2);
  }
  const text = fs.readFileSync(source, 'utf8');
  const members = fromList
    ? text.split(/\r?\n/).filter(Boolean).map((line) => line.split('\t'))
    : build(parse(text).concat(extraFile && fs.existsSync(extraFile)
      ? fs.readFileSync(extraFile, 'utf8').split(/\r?\n/).filter(Boolean).map((line) => line.split('\t'))
      : []));
  fs.writeFileSync(path.join(outDir, 'destructiveChanges.xml'), render(members));
  if (!fromList) fs.writeFileSync(path.join(outDir, 'members.tsv'), members.map((m) => `${m.join('\t')}\n`).join(''));
  fs.writeFileSync(path.join(outDir, 'package.xml'), render([]));
  console.log(members.length);
}

module.exports = { parse, build, render, resetLayout, writeReset, siteHeld, splitHeld, readAnswer, EXTRA };
