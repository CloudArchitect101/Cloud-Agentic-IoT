"""
Tests for scripts/assign-portal-guest-user.sh: the patient portal site's guest
user gets Patient_Portal_Guest_Api, found from the site, never typed in.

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
SET_ID = '0PS000000000001AAA'
GUEST_ID = '005000000000009AAA'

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
    if args[:2] == ['data', 'query']:
        q = opt('--query')
        if q.startswith('SELECT Id FROM PermissionSet WHERE'):
            assert "Name = 'Patient_Portal_Guest_Api'" in q
            answer([{'Id': state['set_id']}] if state.get('set_id') else [])
        if q.startswith('SELECT GuestUserId FROM Site'):
            site = re.search(r"Name = '([^']+)'", q).group(1)
            if state.get('site_query_fails'):
                print(json.dumps({'status': 1, 'message': 'INVALID_TYPE'})); sys.exit(1)
            answer([{'GuestUserId': state['sites'][site]}] if site in state['sites'] else [])
        if q.startswith('SELECT Id FROM User WHERE'):
            assert "UserType = 'Guest'" in q
            name = re.search(r"Name = '([^']+)'", q).group(1)
            answer([{'Id': state['guests'][name]}] if name in state['guests'] else [])
        if q.startswith('SELECT Username FROM User WHERE'):
            answer([{'Username': 'patientportal@example.force.com'}])
        if q.startswith('SELECT Id FROM PermissionSetAssignment'):
            assert "PermissionSetId = '%s'" % state['set_id'] in q
            who = re.search(r"AssigneeId = '([^']+)'", q).group(1)
            answer([{'Id': 'x'}] if who in state['assigned'] else [])
    if args[:3] == ['data', 'create', 'record']:
        assert opt('--sobject') == 'PermissionSetAssignment'
        values = dict(v.split('=', 1) for v in opt('--values').split())
        assert values['PermissionSetId'] == state['set_id']
        if state.get('create_fails'):
            print('Error: INSUFFICIENT_ACCESS'); sys.exit(1)
        state['assigned'].append(values['AssigneeId']); json.dump(state, open(path, 'w'))
        print('created'); sys.exit(0)
    sys.stderr.write('fake sf: unexpected call %s\n' % args); sys.exit(2)
    ''').lstrip()


class AssignPortalGuestUserTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp()
        self.repo = os.path.join(self.tmp, 'repo')
        os.makedirs(os.path.join(self.repo, 'scripts', 'lib'))
        shutil.copy(os.path.join(REPO, 'scripts', 'assign-portal-guest-user.sh'), os.path.join(self.repo, 'scripts'))
        shutil.copy(os.path.join(REPO, 'scripts', 'lib', 'common.sh'), os.path.join(self.repo, 'scripts', 'lib'))
        self.state_dir = os.path.join(self.tmp, 'state')
        self.bin = os.path.join(self.tmp, 'bin')
        os.makedirs(self.state_dir)
        os.makedirs(self.bin)
        path = os.path.join(self.bin, 'sf')
        with open(path, 'w') as f:
            f.write(FAKE_SF)
        os.chmod(path, 0o755)
        self.state = {'set_id': SET_ID, 'sites': {'patientPortal': GUEST_ID}, 'guests': {}, 'assigned': []}

    def tearDown(self):
        shutil.rmtree(self.tmp)

    def run_script(self, *args):
        with open(os.path.join(self.state_dir, 'state.json'), 'w') as f:
            json.dump(self.state, f)
        open(os.path.join(self.state_dir, 'calls.log'), 'w').close()
        environ = {k: v for k, v in os.environ.items() if not k.startswith(('SF_', 'GITHUB_'))}
        environ.update({'PATH': self.bin + os.pathsep + environ['PATH'], 'FAKE_STATE': self.state_dir})
        result = subprocess.run(['bash', 'scripts/assign-portal-guest-user.sh', *args], cwd=self.repo, env=environ,
                                capture_output=True, text=True, stdin=subprocess.DEVNULL)
        with open(os.path.join(self.state_dir, 'calls.log')) as f:
            calls = f.read().splitlines()
        with open(os.path.join(self.state_dir, 'state.json')) as f:
            state = json.load(f)
        return result, calls, state

    def creates(self, calls):
        return [c for c in calls if c.startswith('sf data create')]

    def test_needs_an_org(self):
        result, calls, _ = self.run_script()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('Name the org', result.stderr)
        self.assertEqual(calls, [])

    def test_finds_the_guest_user_from_the_site_and_assigns_once(self):
        result, _, state = self.run_script('test-org')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(state['assigned'], [GUEST_ID])
        self.assertIn('the guest user is patientportal@example.force.com', result.stdout)
        self.assertIn('it now holds Patient_Portal_Guest_Api', result.stdout)
        self.state = state
        result, calls, state = self.run_script('test-org')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(state['assigned'], [GUEST_ID])
        self.assertIn('already holds Patient_Portal_Guest_Api', result.stdout)
        self.assertEqual(self.creates(calls), [])

    def test_falls_back_to_the_guest_user_name_when_the_site_query_gives_nothing(self):
        self.state['site_query_fails'] = True
        self.state['guests'] = {'patientPortal Site Guest User': GUEST_ID}
        result, _, state = self.run_script('test-org')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(state['assigned'], [GUEST_ID])

    def test_another_site_by_its_api_name(self):
        self.state['sites'] = {'otherPortal': '005000000000008AAA'}
        result, _, state = self.run_script('test-org', 'otherPortal')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(state['assigned'], ['005000000000008AAA'])

    def test_no_site_yet_is_a_note_with_the_rerun_not_a_failure(self):
        self.state['sites'] = {}
        result, calls, state = self.run_script('test-org')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('no patientPortal site with a guest user yet', result.stdout)
        self.assertIn('run: scripts/assign-portal-guest-user.sh test-org', result.stdout)
        self.assertEqual(self.creates(calls), [])
        self.assertEqual(state['assigned'], [])

    def test_no_permission_set_means_the_deploy_has_not_run(self):
        self.state['set_id'] = None
        result, calls, _ = self.run_script('test-org')
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('no Patient_Portal_Guest_Api permission set', result.stderr)
        self.assertEqual(self.creates(calls), [])

    def test_a_refused_assignment_fails_with_the_manual_path(self):
        self.state['create_fails'] = True
        result, _, state = self.run_script('test-org')
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Setup -> Users -> 'patientPortal Site Guest User' -> Permission Set Assignments", result.stderr)
        self.assertEqual(state['assigned'], [])

    def test_refuses_a_site_name_that_would_break_the_query(self):
        result, calls, _ = self.run_script('test-org', "x' OR Name != '")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('not a site API name', result.stderr)
        self.assertEqual(calls, [])


if __name__ == '__main__':
    unittest.main()
