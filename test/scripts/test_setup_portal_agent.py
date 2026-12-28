"""
Tests for scripts/setup-portal-agent.sh: the portal agent's Einstein Agent
user, its permission sets, the agent's publish and its routing flow.

`sf` is a fake that answers from a small JSON state, and the two scripts it
chains (publish-portal-agent.sh, deploy-portal-routing.sh) are stubs that log
how they were called. Nothing touches a real org.
"""

import json
import os
import shutil
import subprocess
import tempfile
import textwrap
import unittest

REPO = os.path.abspath(os.path.join(os.path.dirname(__file__), '..', '..'))
ORG_ID = '00DAB000001xYzAEAU'
SETS = ['AgentforceServiceAgentBase', 'AgentforceServiceAgentUser', 'EinsteinGPTPromptTemplateUser',
        'Patient_Portal_Agent', 'AWS_IoT_Relay_Callers']

STUB = textwrap.dedent('''\
    #!/usr/bin/env bash
    printf '%s\\n' "$(basename "$0") $* user=${PORTAL_AGENT_USER:-}" >> "$FAKE_STATE/calls.log"
    ''')

FAKE_SF = textwrap.dedent(r'''
    #!/usr/bin/env python3
    import json, os, re, sys
    d = os.environ['FAKE_STATE']
    path = os.path.join(d, 'state.json')
    state = json.load(open(path))
    args = sys.argv[1:]
    open(os.path.join(d, 'calls.log'), 'a').write('sf ' + ' '.join(args) + '\n')
    def opt(name):
        return args[args.index(name) + 1] if name in args else None
    def answer(records):
        print(json.dumps({'result': {'totalSize': len(records), 'records': records}})); sys.exit(0)
    if args[:2] == ['org', 'display']:
        print(json.dumps({'result': {'username': 'admin@example.com', 'id': state['org_id']}})); sys.exit(0)
    if args[:2] == ['data', 'query']:
        q = opt('--query')
        if q.startswith('SELECT Username FROM User WHERE Profile.Name'):
            answer([{'Username': u} for u in state['agent_users']])
        if q.startswith('SELECT Id FROM Profile'):
            answer([{'Id': '00eAGENT'}] if state['agent_profile'] else [])
        if q.startswith('SELECT Email'):
            answer([{'Email': 'me@example.com', 'TimeZoneSidKey': 'America/Vancouver', 'LocaleSidKey': 'en_CA',
                     'EmailEncodingKey': 'UTF-8', 'LanguageLocaleKey': 'en_US'}])
        if q.startswith('SELECT Id FROM PermissionSet WHERE'):
            name = re.search(r"Name = '([^']+)'", q).group(1)
            answer([{'Id': 'x'}] if name in state['permsets'] else [])
        if q.startswith('SELECT Id FROM PermissionSetAssignment'):
            name = re.search(r"PermissionSet.Name = '([^']+)'", q).group(1)
            who = re.search(r"Assignee.Username = '([^']+)'", q).group(1)
            answer([{'Id': 'x'}] if who in state['assigned'].get(name, []) else [])
        if q.startswith('SELECT VersionNumber FROM BotVersion'):
            # Two versions: without --version the real CLI asks which (Dec 28).
            print(json.dumps({'result': {'records': [{'VersionNumber': 2}]}})); sys.exit(0)
        if q.startswith('SELECT Id FROM BotVersion'):
            assert "DeveloperName = 'Patient_Portal_Agent'" in q
            if state.get('bot_query_fails'):
                print(json.dumps({'status': 1, 'message': 'sObject type BotVersion is not supported'})); sys.exit(1)
            answer([{'Id': 'x'}] if state.get('agent_active') else [])
    if args[:3] == ['data', 'create', 'record']:
        assert opt('--sobject') == 'User'
        values = dict(re.findall(r"(\w+)='([^']*)'", opt('--values')))
        state['created'] = values
        state['agent_users'].append(values['Username'])
        json.dump(state, open(path, 'w'))
        print('{}'); sys.exit(0)
    if args[:3] == ['org', 'assign', 'permset']:
        state['assigned'].setdefault(opt('--name'), []).append(opt('--on-behalf-of'))
        json.dump(state, open(path, 'w'))
        sys.exit(0)
    if args[:2] == ['agent', 'activate']:
        sys.exit(0)
    sys.stderr.write('fake sf: unexpected call ' + ' '.join(args) + '\n'); sys.exit(2)
    ''').lstrip()


class SetupPortalAgentTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, self.tmp)
        self.repo = os.path.join(self.tmp, 'repo')
        os.makedirs(os.path.join(self.repo, 'scripts', 'lib'))
        shutil.copy(os.path.join(REPO, 'scripts', 'setup-portal-agent.sh'), os.path.join(self.repo, 'scripts'))
        shutil.copy(os.path.join(REPO, 'scripts', 'lib', 'common.sh'), os.path.join(self.repo, 'scripts', 'lib'))
        for name in ('publish-portal-agent.sh', 'deploy-portal-routing.sh'):
            self._write(os.path.join(self.repo, 'scripts', name), STUB)
        self.state_dir = os.path.join(self.tmp, 'state')
        self.bin = os.path.join(self.tmp, 'bin')
        os.makedirs(self.state_dir)
        os.makedirs(self.bin)
        self._write(os.path.join(self.bin, 'sf'), FAKE_SF)
        self.state = {'org_id': ORG_ID, 'agent_users': [], 'agent_profile': True,
                      'permsets': list(SETS), 'assigned': {}}

    def _write(self, path, text):
        with open(path, 'w') as f:
            f.write(text)
        os.chmod(path, 0o755)

    def run_script(self, **extra):
        with open(os.path.join(self.state_dir, 'state.json'), 'w') as f:
            json.dump(self.state, f)
        open(os.path.join(self.state_dir, 'calls.log'), 'w').close()
        env = {k: v for k, v in os.environ.items() if not k.startswith(('SF_', 'PORTAL_', 'REPUBLISH_'))}
        env.update({'PATH': self.bin + os.pathsep + env['PATH'], 'FAKE_STATE': self.state_dir}, **extra)
        result = subprocess.run(['bash', 'scripts/setup-portal-agent.sh', 'my-org'], cwd=self.repo, env=env,
                                capture_output=True, text=True, stdin=subprocess.DEVNULL)
        with open(os.path.join(self.state_dir, 'calls.log')) as f:
            calls = f.read().splitlines()
        with open(os.path.join(self.state_dir, 'state.json')) as f:
            state = json.load(f)
        return result, calls, state

    def test_a_new_org_gets_the_user_its_sets_the_agent_and_the_routing(self):
        result, calls, state = self.run_script()
        self.assertEqual(result.returncode, 0, result.stderr)
        user = 'portal-agent.00dab000001xyza@example.com'
        created = state['created']
        self.assertEqual(created['Username'], user)
        self.assertEqual(created['ProfileId'], '00eAGENT')
        # Your email and locale: nothing is sent anywhere new.
        self.assertEqual(created['Email'], 'me@example.com')
        self.assertEqual(created['TimeZoneSidKey'], 'America/Vancouver')
        for name in SETS:
            self.assertEqual(state['assigned'][name], [user], name)
        stubs = [c for c in calls if not c.startswith('sf ')]
        self.assertEqual(stubs, [f'publish-portal-agent.sh my-org user={user}', 'deploy-portal-routing.sh my-org user='])
        self.assertIn('sf agent activate --api-name Patient_Portal_Agent --version 2 --target-org my-org', calls)

    def test_a_second_run_reuses_the_user_and_leaves_the_running_agent(self):
        self.state['agent_users'] = ['made-in-setup@example.com']
        self.state['assigned'] = {name: ['made-in-setup@example.com'] for name in SETS}
        self.state['agent_active'] = True
        result, calls, state = self.run_script()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertNotIn('created', state)
        self.assertFalse([c for c in calls if c.startswith(('sf org assign', 'sf agent activate', 'publish-portal-agent'))])
        self.assertIn('REPUBLISH_PORTAL_AGENT=yes', result.stdout + result.stderr)
        self.assertIn('deploy-portal-routing.sh my-org user=', calls)

    def test_republish_when_asked(self):
        self.state['agent_users'] = ['a@example.com']
        self.state['agent_active'] = True
        _, calls, _ = self.run_script(REPUBLISH_PORTAL_AGENT='yes')
        self.assertIn('publish-portal-agent.sh my-org user=a@example.com', calls)

    def test_an_org_that_cannot_say_is_not_published_to(self):
        self.state['agent_users'] = ['a@example.com']
        self.state['bot_query_fails'] = True
        result, calls, _ = self.run_script()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertFalse([c for c in calls if c.startswith(('publish-portal-agent', 'deploy-portal-routing'))])
        self.assertIn('REPUBLISH_PORTAL_AGENT=yes', result.stdout + result.stderr)

    def test_without_agentforce_it_says_so_and_makes_nothing(self):
        self.state['agent_profile'] = False
        result, calls, state = self.run_script()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('step 3', result.stdout + result.stderr)
        self.assertNotIn('created', state)
        self.assertFalse([c for c in calls if not c.startswith('sf data query') and not c.startswith('sf org display')])

    def test_a_missing_set_is_named_not_fatal(self):
        self.state['permsets'].remove('AWS_IoT_Relay_Callers')
        result, _, state = self.run_script()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('no AWS_IoT_Relay_Callers', result.stdout + result.stderr)
        self.assertNotIn('AWS_IoT_Relay_Callers', state['assigned'])


if __name__ == '__main__':
    unittest.main()
