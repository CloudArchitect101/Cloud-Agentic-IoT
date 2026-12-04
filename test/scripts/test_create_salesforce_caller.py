"""
Tests for scripts/create-salesforce-caller.sh: the IAM user Salesforce signs
its calls to AWS with, its one assume-role policy, and one access key whose
secret is shown once on the terminal and never written anywhere.

`aws` is a fake that answers from a small JSON state. Nothing touches a real
account.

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
ROLE = 'arn:aws:iam::123456789012:role/cloud-agentic-iot-salesforce-caller-Dev'
USER = 'cloud-agentic-iot-salesforce-caller'
SECRET = 'wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY'

FAKE_AWS = textwrap.dedent(r'''
    #!/usr/bin/env python3
    import json, os, sys
    d = os.environ['FAKE_STATE']
    path = os.path.join(d, 'state.json')
    s = json.load(open(path))
    a = sys.argv[1:]
    open(os.path.join(d, 'calls.log'), 'a').write('aws ' + ' '.join(x if 'Secret' not in x else '<doc>' for x in a) + '\n')
    def opt(n): return a[a.index(n) + 1] if n in a else None
    def save(): json.dump(s, open(path, 'w'))
    cmd = ' '.join(a[:2])
    if cmd == 'cloudformation describe-stacks':
        assert opt('--stack-name') == 'cloud-agentic-iot-queue-relay-Dev'
        print(s.get('role') or 'None'); sys.exit(0)
    if cmd == 'iam get-user':
        sys.exit(0 if opt('--user-name') in s['users'] else 254)
    if cmd == 'iam create-user':
        if s.get('deny_users'):
            sys.stderr.write('AccessDenied: explicit deny in NoBillingNoUsers\n'); sys.exit(254)
        s['users'][opt('--user-name')] = {'policies': {}, 'keys': []}; save(); print('{}'); sys.exit(0)
    if cmd == 'iam put-user-policy':
        s['users'][opt('--user-name')]['policies'][opt('--policy-name')] = json.loads(opt('--policy-document')); save(); sys.exit(0)
    if cmd == 'iam list-access-keys':
        keys = s['users'][opt('--user-name')]['keys']
        print('\t'.join(keys) if keys else 'None'); sys.exit(0)
    if cmd == 'iam delete-access-key':
        s['users'][opt('--user-name')]['keys'].remove(opt('--access-key-id')); save(); sys.exit(0)
    if cmd == 'iam create-access-key':
        u = s['users'][opt('--user-name')]
        if len(u['keys']) >= 2:
            sys.stderr.write('LimitExceeded\n'); sys.exit(254)
        kid = 'AKIAEXAMPLE%d' % (len(u['keys']) + s.setdefault('made', 0) + 1)
        s['made'] += 1
        u['keys'].append(kid); save()
        print(json.dumps({'AccessKey': {'UserName': opt('--user-name'), 'AccessKeyId': kid, 'SecretAccessKey': os.environ['FAKE_SECRET']}}))
        sys.exit(0)
    sys.stderr.write('fake aws: unexpected call %s\n' % a); sys.exit(2)
    ''').lstrip()


class CreateSalesforceCallerTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp()
        self.repo = os.path.join(self.tmp, 'repo')
        os.makedirs(os.path.join(self.repo, 'scripts', 'lib'))
        shutil.copytree(os.path.join(REPO, 'config'), os.path.join(self.repo, 'config'))
        shutil.copy(os.path.join(REPO, 'scripts', 'create-salesforce-caller.sh'), os.path.join(self.repo, 'scripts'))
        shutil.copy(os.path.join(REPO, 'scripts', 'lib', 'common.sh'), os.path.join(self.repo, 'scripts', 'lib'))
        self.state_dir = os.path.join(self.tmp, 'state')
        self.bin = os.path.join(self.tmp, 'bin')
        os.makedirs(self.state_dir)
        os.makedirs(self.bin)
        p = os.path.join(self.bin, 'aws')
        with open(p, 'w') as f:
            f.write(FAKE_AWS)
        os.chmod(p, 0o755)
        self.state = {'role': ROLE, 'users': {}}

    def tearDown(self):
        shutil.rmtree(self.tmp)

    def run_script(self, *args, **extra):
        with open(os.path.join(self.state_dir, 'state.json'), 'w') as f:
            json.dump(self.state, f)
        open(os.path.join(self.state_dir, 'calls.log'), 'w').close()
        environ = {k: v for k, v in os.environ.items() if not k.startswith(('GITHUB_', 'AWS_', 'NEW_KEY'))}
        environ.update({'PATH': self.bin + os.pathsep + environ['PATH'], 'FAKE_STATE': self.state_dir, 'FAKE_SECRET': SECRET})
        environ.update(extra)
        result = subprocess.run(['bash', 'scripts/create-salesforce-caller.sh', *args], cwd=self.repo, env=environ,
                                capture_output=True, text=True, stdin=subprocess.DEVNULL)
        with open(os.path.join(self.state_dir, 'calls.log')) as f:
            calls = f.read().splitlines()
        with open(os.path.join(self.state_dir, 'state.json')) as f:
            self.state = json.load(f)
        return result, calls

    def files_holding_the_secret(self):
        found = []
        for root, _, files in os.walk(self.tmp):
            for name in files:
                with open(os.path.join(root, name), errors='ignore') as f:
                    if SECRET in f.read():
                        found.append(name)
        return found

    def test_makes_the_user_its_one_policy_and_one_key_and_shows_the_secret_once(self):
        result, _ = self.run_script('Dev')
        self.assertEqual(result.returncode, 0, result.stderr)
        user = self.state['users'][USER]
        self.assertEqual(user['policies'], {'assume-salesforce-caller-role': {
            'Version': '2012-10-17', 'Statement': [{'Effect': 'Allow', 'Action': 'sts:AssumeRole', 'Resource': ROLE}]}})
        self.assertEqual(len(user['keys']), 1)
        self.assertEqual(result.stdout.count(SECRET), 1)
        self.assertNotIn(SECRET, result.stderr)
        self.assertIn('STS Access Key', result.stdout)
        self.assertIn(ROLE, result.stdout)
        self.assertEqual(self.files_holding_the_secret(), [], 'the secret is written to no file')

    def test_a_rerun_keeps_the_key_and_shows_no_secret(self):
        self.run_script('Dev')
        result, calls = self.run_script('Dev')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(len(self.state['users'][USER]['keys']), 1)
        self.assertNotIn(SECRET, result.stdout)
        self.assertIn('already has access key', result.stdout)
        self.assertIn('NEW_KEY=yes scripts/create-salesforce-caller.sh Dev', result.stdout)
        self.assertFalse(any('create-access-key' in c or 'create-user' in c for c in calls))
        self.assertTrue(any('put-user-policy' in c for c in calls), 'the policy follows the role every run')

    def test_new_key_replaces_a_lost_one(self):
        self.run_script('Dev')
        old = self.state['users'][USER]['keys'][0]
        result, _ = self.run_script('Dev', NEW_KEY='yes')
        self.assertEqual(result.returncode, 0, result.stderr)
        keys = self.state['users'][USER]['keys']
        self.assertEqual(len(keys), 1)
        self.assertNotEqual(keys[0], old)
        self.assertIn(SECRET, result.stdout)

    def test_no_stack_yet_creates_nothing(self):
        self.state['role'] = None
        result, calls = self.run_script('Dev')
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('deploy AWS first', result.stderr)
        self.assertEqual(self.state['users'], {})

    def test_an_identity_that_may_not_make_users_is_told_so(self):
        self.state['deny_users'] = True
        result, _ = self.run_script('Dev')
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('may not make users', result.stderr)

    def test_never_in_ci(self):
        result, calls = self.run_script('Dev', GITHUB_ACTIONS='true')
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(calls, [])


if __name__ == '__main__':
    unittest.main()
