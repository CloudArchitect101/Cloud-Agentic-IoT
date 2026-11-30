'use strict';

// agent-access.js - which permission sets open an agent, and keeping them out
// of a deploy until that agent exists.
//
// A permission set's <agentAccesses> names an agent's Bot. Salesforce refuses
// the whole permission set when the org has no Bot of that name ("In field:
// botDefinition - no Bot named Patient_Care_Agent found"), and the Bot only
// appears when the Agent Script bundle is published, which needs the Apex
// that the deploy ships. So on an empty org the deploy goes first without
// those permission sets, and scripts/publish-agent.sh deploys them once the
// agent is published. docs/TROUBLESHOOTING.md has the story.
//
//   node scripts/lib/agent-access.js list <force-app>
//       one line per permission set that opens an agent: "<set> <agent> [<agent>...]"
//   node scripts/lib/agent-access.js strip <package.xml> [<permission set>...]
//       removes Agent Script bundles (published, never deployed) and the
//       permission sets named from a manifest, in place

const fs = require('node:fs');
const path = require('node:path');

const PERMSET_SUFFIX = '.permissionset-meta.xml';

function permissionSetFiles(sourceDir) {
  const found = [];
  const walk = (dir) => {
    for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
      const full = path.join(dir, entry.name);
      if (entry.isDirectory()) {
        if (entry.name !== 'node_modules') walk(full);
      } else if (entry.name.endsWith(PERMSET_SUFFIX)) {
        found.push(full);
      }
    }
  };
  if (fs.existsSync(sourceDir)) walk(sourceDir);
  return found.sort();
}

// The agents a permission set's XML opens, in file order.
function agentsOpenedBy(xml) {
  const agents = [];
  const blocks = xml.replace(/<!--[\s\S]*?-->/g, '').match(/<agentAccesses>[\s\S]*?<\/agentAccesses>/g) || [];
  for (const block of blocks) {
    const name = block.match(/<agentName>\s*([^<\s]+)\s*<\/agentName>/);
    if (name) agents.push(name[1]);
  }
  return agents;
}

// [{ name, agents }] for every permission set under sourceDir that opens an agent.
function agentAccessSets(sourceDir) {
  return permissionSetFiles(sourceDir)
    .map((file) => ({
      name: path.basename(file, PERMSET_SUFFIX),
      agents: agentsOpenedBy(fs.readFileSync(file, 'utf8')),
    }))
    .filter((set) => set.agents.length > 0);
}

function escape(text) {
  return text.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
}

// The manifest without Agent Script bundles and without the named permission
// sets. A <types> left with no members is removed whole.
function stripFromManifest(xml, permissionSets = []) {
  let out = xml.replace(/\s*<types>(?:(?!<\/types>)[\s\S])*<name>AiAuthoringBundle<\/name>\s*<\/types>/, '');
  if (permissionSets.length === 0) return out;
  return out.replace(/(\s*)<types>((?:(?!<\/types>)[\s\S])*?)<name>PermissionSet<\/name>\s*<\/types>/, (whole, lead, body) => {
    let members = body;
    for (const set of permissionSets) {
      members = members.replace(new RegExp(`\\s*<members>${escape(set)}</members>`, 'g'), '');
    }
    if (!/<members>/.test(members)) return '';
    return `${lead}<types>${members}<name>PermissionSet</name>\n    </types>`;
  });
}

module.exports = { agentAccessSets, agentsOpenedBy, stripFromManifest };

if (require.main === module) {
  const [command, ...args] = process.argv.slice(2);
  if (command === 'list' && args.length === 1) {
    for (const set of agentAccessSets(args[0])) console.log([set.name, ...set.agents].join(' '));
  } else if (command === 'strip' && args.length >= 1) {
    const [manifest, ...sets] = args;
    fs.writeFileSync(manifest, stripFromManifest(fs.readFileSync(manifest, 'utf8'), sets));
  } else {
    console.error('Usage: agent-access.js list <force-app> | strip <package.xml> [<permission set>...]');
    process.exit(2);
  }
}
