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
 * Added, because the install makes them outside force-app: the two published
 * agents, the Integration External Client App and its policy
 * (salesforce-templates/integration-app) and the portal's routing flow
 * (salesforce-templates/portal-routing).
 *
 * uninstall-manifest.js --list <file> <out dir>
 *
 * The same two files for a later pass: <file> holds one "Type<TAB>member"
 * per line, the components the previous pass could not delete yet.
 *
 * Exported for the tests: parse(), build(), render().
 */

const fs = require('node:fs');
const path = require('node:path');

const API_VERSION = '67.0';

const EXTRA = [
  ['Bot', 'Patient_Care_Agent'],
  ['Bot', 'Patient_Portal_Agent'],
  ['ExternalClientApplication', 'Cloud_Agentic_IoT_Integration'],
  ['ExtlClntAppOauthConfigurablePolicies', 'Cloud_Agentic_IoT_Integration_oauthPlcy'],
  ['Flow', 'Route_Patient_Portal_Chat'],
];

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

if (require.main === module) {
  const args = process.argv.slice(2);
  const fromList = args[0] === '--list';
  const [source, outDir] = fromList ? args.slice(1) : args;
  if (!source || !outDir) {
    console.error('usage: uninstall-manifest.js <package.xml> <out dir> | --list <file> <out dir>');
    process.exit(2);
  }
  const text = fs.readFileSync(source, 'utf8');
  const members = fromList
    ? text.split(/\r?\n/).filter(Boolean).map((line) => line.split('\t'))
    : build(parse(text));
  fs.writeFileSync(path.join(outDir, 'destructiveChanges.xml'), render(members));
  fs.writeFileSync(path.join(outDir, 'package.xml'), render([]));
  console.log(members.length);
}

module.exports = { parse, build, render, EXTRA };
