"""
Tests for scripts/assign-data-cloud-user.sh: Salesforce's standard Data Cloud
User permission set, which the Patient Care Agent's Get Device History needs.

`sf` is a fake that answers from a small JSON state. Nothing touches a real org.

Run with: python3 -m unittest discover -s test/scripts
"""

import json
import os
import shutil
import subprocess
import tempfile
import textwrap
import unittest

REPO = os.path.abspath(os.path.join(os.path.dirname(__file__), '..', '..'))
PSL_ID = '0PL000000000001AAA'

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
    def save():
        json.dump(state, open(path, 'w'))
    if args[:2] == ['org', 'display']:
        print(json.dumps({'result': {'username': 'admin@example.com'}})); sys.exit(0)
    if args[:2] == ['data', 'query']:
        q = opt('--query')
        if q.startswith('SELECT Name, LicenseId FROM PermissionSet WHERE'):
            assert "Label = 'Data Cloud User'" in q and 'IsOwnedByProfile = false' in q
            answer([state['set']] if state.get('set') else [])
        if q.startswith('SELECT DeveloperName FROM PermissionSetLicense'):
            answer([{'DeveloperName': state['licence']}])
        if q.startswith('SELECT Id FROM PermissionSetLicenseAssign'):
            who = re.search(r"Assignee.Username = '([^']+)'", q).group(1)
            answer([{'Id': 'x'}] if who in state['licensed'] else [])
        if q.startswith('SELECT Id FROM PermissionSetAssignment'):
            assert "PermissionSet.Name = '%s'" % state['set']['Name'] in q
            who = re.search(r"Assignee.Username = '([^']+)'", q).group(1)
            answer([{'Id': 'x'}] if who in state['assigned'] else [])
    if args[:3] == ['org', 'assign', 'permsetlicense']:
        who = opt('--on-behalf-of')
        if state.get('no_licences_left'):
            print('Error: no licences available'); sys.exit(1)
        state['licensed'].append(who); save()
        print('assigned'); sys.exit(0)
    if args[:3] == ['org', 'assign', 'permset']:
        assert opt('--name') == state['set']['Name']
        who = opt('--on-behalf-of')
        lic = state['set'].get('LicenseId')
        if (lic or '').startswith('0PL') and who not in state['licensed']:
            print('Error: the user needs the permission set license'); sys.exit(1)
        state['assigned'].append(who); save()
        print('assigned'); sys.exit(0)
    sys.stderr.write('fake sf: unexpected call %s\n' % args); sys.exit(2)
    ''').lstrip()


class AssignDataCloudUserTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp()
        self.repo = os.path.join(self.tmp, 'repo')
        os.makedirs(os.path.join(self.repo, 'scripts', 'lib'))
        shutil.copy(os.path.join(REPO, 'scripts', 'assign-data-cloud-user.sh'), os.path.join(self.repo, 'scripts'))
        shutil.copy(os.path.join(REPO, 'scripts', 'lib', 'common.sh'), os.path.join(self.repo, 'scripts', 'lib'))
        self.state_dir = os.path.join(self.tmp, 'state')
        self.bin = os.path.join(self.tmp, 'bin')
        os.makedirs(self.state_dir)
        os.makedirs(self.bin)
        path = os.path.join(self.bin, 'sf')
        with open(path, 'w') as f:
            f.write(FAKE_SF)
        os.chmod(path, 0o755)
        self.state = {'set': {'Name': 'GenieUserEnhancedSecurity', 'LicenseId': None}, 'licence': 'GenieDataPlatformStarterPsl',
                      'licensed': [], 'assigned': []}

    def tearDown(self):
        shutil.rmtree(self.tmp)

    def run_script(self, *args):
        with open(os.path.join(self.state_dir, 'state.json'), 'w') as f:
            json.dump(self.state, f)
        open(os.path.join(self.state_dir, 'calls.log'), 'w').close()
        environ = {k: v for k, v in os.environ.items() if not k.startswith(('SF_', 'GITHUB_'))}
        environ.update({'PATH': self.bin + os.pathsep + environ['PATH'], 'FAKE_STATE': self.state_dir})
        result = subprocess.run(['bash', 'scripts/assign-data-cloud-user.sh', *args], cwd=self.repo, env=environ,
                                capture_output=True, text=True, stdin=subprocess.DEVNULL)
        with open(os.path.join(self.state_dir, 'calls.log')) as f:
            calls = f.read().splitlines()
        with open(os.path.join(self.state_dir, 'state.json')) as f:
            state = json.load(f)
        return result, calls, state

    def test_needs_an_org(self):
        result, calls, _ = self.run_script()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('Name the org', result.stderr)
        self.assertEqual(calls, [])

    def test_before_data_cloud_is_set_up_it_says_when_to_run_again_and_does_not_fail(self):
        self.state['set'] = None
        result, calls, _ = self.run_script('test-org')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('no Data Cloud User permission set yet', result.stdout)
        self.assertIn('run: scripts/assign-data-cloud-user.sh test-org', result.stdout)
        self.assertFalse(any('assign' in c.split()[1:3] for c in calls))

    def test_gives_it_to_you_once(self):
        result, _, state = self.run_script('test-org')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(state['assigned'], ['admin@example.com'])
        self.assertIn('admin@example.com now holds Data Cloud User', result.stdout)
        self.state = state
        result, calls, state = self.run_script('test-org')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(state['assigned'], ['admin@example.com'])
        self.assertIn('already holds Data Cloud User', result.stdout)
        self.assertFalse(any(c.startswith('sf org assign') for c in calls))

    def test_gives_it_to_the_care_team_members_named(self):
        self.state['assigned'] = ['nurse.a@example.com']
        result, _, state = self.run_script('test-org', 'nurse.a@example.com', 'nurse.b@example.com')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(state['assigned'], ['nurse.a@example.com', 'nurse.b@example.com'])

    def test_assigns_the_licence_the_set_needs_first(self):
        self.state['set']['LicenseId'] = PSL_ID
        result, calls, state = self.run_script('test-org')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(state['licensed'], ['admin@example.com'])
        self.assertEqual(state['assigned'], ['admin@example.com'])
        lic = next(i for i, c in enumerate(calls) if c.startswith('sf org assign permsetlicense --name GenieDataPlatformStarterPsl'))
        pset = next(i for i, c in enumerate(calls) if c.startswith('sf org assign permset '))
        self.assertLess(lic, pset)

    def test_a_user_licence_needs_no_permission_set_licence(self):
        self.state['set']['LicenseId'] = '100000000000001AAA'
        result, calls, state = self.run_script('test-org')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertFalse(any('permsetlicense' in c for c in calls))
        self.assertEqual(state['assigned'], ['admin@example.com'])

    def test_no_licence_left_fails_with_where_to_look(self):
        self.state['set']['LicenseId'] = PSL_ID
        self.state['no_licences_left'] = True
        result, _, state = self.run_script('test-org')
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('Permission Set Licenses', result.stderr)
        self.assertEqual(state['assigned'], [])

    def test_refuses_a_username_that_would_break_the_query(self):
        result, calls, state = self.run_script('test-org', "x' OR Name != '")
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(state['assigned'], [])
        self.assertFalse(any(c.startswith('sf org assign') for c in calls))


if __name__ == '__main__':
    unittest.main()
