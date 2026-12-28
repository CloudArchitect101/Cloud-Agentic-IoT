"""
Tests for scripts/setup-integration-user.sh: find or make the integration
user and give it the Salesforce API Integration licence. `sf` is a fake that
answers from a small JSON state; nothing touches a real org.
"""

import json
import os
import re
import shutil
import subprocess
import tempfile
import textwrap
import unittest

REPO = os.path.abspath(os.path.join(os.path.dirname(__file__), '..', '..'))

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
    if args[:2] == ['org', 'list']:
        scratch = [{'alias': 'my-org', 'username': 'test-x@example.com'}] if state.get('scratch') else []
        print(json.dumps({'result': {'scratchOrgs': scratch, 'nonScratchOrgs': []}})); sys.exit(0)
    if args[:2] == ['org', 'display']:
        print(json.dumps({'result': {'username': 'admin@example.com', 'id': '00DAB000001xYzAEAU'}})); sys.exit(0)
    if args[:2] == ['data', 'query']:
        q = opt('--query')
        if state.get('org_down'):
            sys.exit(1)
        users = state['users']
        m = re.match(r"SELECT Id, Username FROM User WHERE Username = '([^']+)'", q) or re.match(r"SELECT Id FROM User WHERE Username = '([^']+)'", q)
        if m:
            answer([{'Id': 'id-' + m.group(1), 'Username': m.group(1)}] if m.group(1) in users else [])
        if q.startswith('SELECT Username FROM User WHERE Profile.Name'):
            answer([{'Username': u} for u in users if u.startswith('integration')])
        if q.startswith('SELECT Id FROM Profile'):
            name = re.search(r"Name = '([^']+)'", q).group(1)
            answer([{'Id': ('00eINT' if name.startswith('Salesforce API') else '00eAPI' if 'API Only' in name else '00e' + name[:3].upper())}] if name in state.get('profiles', ['Salesforce API Only System Integrations']) else [])
        if q.startswith('SELECT Email'):
            answer([{'Email': state['my_email'], 'TimeZoneSidKey': 'America/Vancouver', 'LocaleSidKey': 'en_CA',
                     'EmailEncodingKey': 'UTF-8', 'LanguageLocaleKey': 'en_US'}])
        if q.startswith('SELECT Id FROM PermissionSetLicense '):
            answer([{'Id': '0PLAPI'}] if state['licence'] else [])
        if q.startswith('SELECT Id FROM PermissionSetLicenseAssign'):
            who = re.search(r"AssigneeId = '([^']+)'", q).group(1)
            answer([{'Id': 'x'}] if who in state['licensed'] else [])
    if args[:3] == ['data', 'create', 'record']:
        values = dict(re.findall(r"(\w+)='([^']*)'", opt('--values')))
        if opt('--sobject') == 'User':
            state['created'] = values
            state['users'].append(values['Username'])
        else:
            assert opt('--sobject') == 'PermissionSetLicenseAssign' and values['PermissionSetLicenseId'] == '0PLAPI'
            state['licensed'].append(values['AssigneeId'])
        json.dump(state, open(path, 'w'))
        print('{}'); sys.exit(0)
    sys.stderr.write('fake sf: unexpected call ' + ' '.join(args) + '\n'); sys.exit(2)
    ''').lstrip()


class SetupIntegrationUserTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, self.tmp)
        self.state_dir = os.path.join(self.tmp, 'state')
        self.bin = os.path.join(self.tmp, 'bin')
        os.makedirs(self.state_dir)
        os.makedirs(self.bin)
        sf = os.path.join(self.bin, 'sf')
        with open(sf, 'w') as f:
            f.write(FAKE_SF)
        os.chmod(sf, 0o755)
        self.state = {'users': ['admin@example.com'], 'my_email': 'me@example.com', 'licence': True, 'licensed': []}

    def run_script(self, **extra):
        with open(os.path.join(self.state_dir, 'state.json'), 'w') as f:
            json.dump(self.state, f)
        env = {k: v for k, v in os.environ.items() if not k.startswith(('SF_', 'INTEGRATION_'))}
        env.update({'PATH': self.bin + os.pathsep + env['PATH'], 'FAKE_STATE': self.state_dir}, **extra)
        result = subprocess.run(['bash', os.path.join(REPO, 'scripts', 'setup-integration-user.sh'), 'my-org'],
                                env=env, capture_output=True, text=True, stdin=subprocess.DEVNULL)
        with open(os.path.join(self.state_dir, 'state.json')) as f:
            return result, json.load(f)

    def test_a_new_org_gets_the_user_and_its_licence_and_stdout_is_only_the_username(self):
        result, state = self.run_script()
        self.assertEqual(result.returncode, 0, result.stderr)
        user = 'integration.00dab000001xyza@example.com'
        self.assertEqual(result.stdout, user + '\n')
        created = state['created']
        self.assertEqual(created['ProfileId'], '00eINT')
        # A plus address of yours, never your own: Slack refuses an email two active users share.
        self.assertEqual(created['Email'], 'me+integration@example.com')
        self.assertEqual(state['licensed'], ['id-' + user])

    def test_an_existing_plus_address_is_kept(self):
        self.state['my_email'] = 'me+sf@example.com'
        _, state = self.run_script()
        self.assertEqual(state['created']['Email'], 'me+sf@example.com')

    def test_a_second_run_reuses_the_user_and_the_licence(self):
        self.state['users'].append('integration@iot-dev.example.com')
        self.state['licensed'] = ['id-integration@iot-dev.example.com']
        result, state = self.run_script()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout, 'integration@iot-dev.example.com\n')
        self.assertNotIn('created', state)
        self.assertEqual(state['licensed'], ['id-integration@iot-dev.example.com'])

    def test_the_user_ssm_names_wins_and_a_placeholder_is_ignored(self):
        self.state['users'] += ['integration-a@example.com', 'svc@example.com']
        result, _ = self.run_script(INTEGRATION_USER='svc@example.com')
        self.assertEqual(result.stdout, 'svc@example.com\n')
        result, _ = self.run_script(INTEGRATION_USER='placeholder')
        self.assertEqual(result.stdout, 'integration-a@example.com\n')

    def test_without_the_licence_it_warns_and_still_names_the_user(self):
        self.state['licence'] = False
        result, state = self.run_script()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('Salesforce API Integration', result.stderr)
        self.assertEqual(state['licensed'], [])
        self.assertTrue(result.stdout.startswith('integration.'))

    def test_the_profile_under_its_other_name_is_used_and_gets_the_licence(self):
        # Local scratch org, Dec 28: it has 'Minimum Access - API Only Integrations' on the Salesforce
        # Integration licence, and the first fallback took the last Salesforce licence instead.
        self.state.update(scratch=True, profiles=['Minimum Access - API Only Integrations', 'Minimum Access - Salesforce'])
        run, state = self.run_script()
        self.assertEqual(run.returncode, 0, run.stderr)
        self.assertEqual(state['created']['ProfileId'], '00eAPI')
        self.assertEqual(state['licensed'], ['id-' + state['created']['Username']])
        self.assertNotIn('scratch org without', run.stderr)

    def test_a_scratch_org_without_the_integration_profile_gets_a_profile_it_has(self):
        # Install test, Dec 27: a Developer Edition Dev Hub's scratch org has no Salesforce Integration licence.
        self.state.update(scratch=True, profiles=['Standard User', 'Minimum Access - Salesforce'], licence=False)
        run, state = self.run_script()
        self.assertEqual(run.returncode, 0, run.stderr)
        self.assertEqual(state['created']['ProfileId'], '00eMIN')
        self.assertIn("gets the profile 'Minimum Access - Salesforce'", run.stderr)
        self.assertEqual(run.stdout.strip(), state['created']['Username'])

    def test_a_scratch_org_user_on_another_profile_is_not_given_the_licence(self):
        # Install test, Dec 28: the scratch org has the licence, but refuses it to a user without the
        # Salesforce Integration user licence ("user license doesn't support it").
        self.state.update(scratch=True, profiles=['Minimum Access - Salesforce'], licence=True)
        run, state = self.run_script()
        self.assertEqual(run.returncode, 0, run.stderr)
        self.assertEqual(state['licensed'], [])
        self.assertIn('no Salesforce API Integration', run.stderr)

    def test_an_org_you_keep_without_the_profile_still_stops(self):
        self.state.update(scratch=False, profiles=['Standard User'])
        run, state = self.run_script()
        self.assertNotEqual(run.returncode, 0)
        self.assertIn("has no 'Salesforce API Only System Integrations' or", run.stderr)
        self.assertNotIn('created', state)

    def test_an_org_that_does_not_answer_stops_without_creating(self):
        self.state['org_down'] = True
        result, state = self.run_script()
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(result.stdout, '')
        self.assertNotIn('created', state)


if __name__ == '__main__':
    unittest.main()
