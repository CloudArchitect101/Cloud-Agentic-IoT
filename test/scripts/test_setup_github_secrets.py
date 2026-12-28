"""
Tests for scripts/setup-github-secrets.sh's Test choice in an AWS project
(docs/INSTALL-GUIDE.md#install-test): with no OIDC role in the account, it
makes an access key for github-actions-install-test and stores it in the Test
GitHub Environment, never showing the secret, then deletes the older key.

Runs the real script against fakes on PATH: a `gh` that logs each call and
what it was given on stdin, and an `aws` that knows one IAM user. Nothing
reaches GitHub or AWS.

Run with: python3 -m unittest discover -s test/scripts
"""

import json
import os
import subprocess
import tempfile
import textwrap
import unittest

REPO = os.path.abspath(os.path.join(os.path.dirname(__file__), '..', '..'))
SECRET = 'fake-secret-value-never-shown-0123456789'
NEW_KEY = 'AKIAEXAMPLENEWKEY000'
OLD_KEY = 'AKIAEXAMPLEOLDKEY000'

FAKE_GH = textwrap.dedent(r'''
    #!/usr/bin/env python3
    import json, os, sys
    args = sys.argv[1:]
    data = sys.stdin.read() if args[:2] == ['secret', 'set'] else ''
    with open(os.environ['FAKE_LOG'], 'a') as f:
        f.write(json.dumps({'tool': 'gh', 'args': args, 'stdin': data}) + '\n')
    if args[:2] == ['auth', 'status']:
        print('Logged in to github.com as someone', file=sys.stderr)
    elif args[:1] == ['api'] and any('deployment-branch-policies' in a for a in args) and '--jq' in args:
        pass   # no branch policy yet
    elif args[:2] == ['secret', 'delete']:
        sys.exit(1)   # there was no AWS_ROLE_ARN
''').lstrip()

FAKE_AWS = textwrap.dedent(r'''
    #!/usr/bin/env python3
    import json, os, sys
    args = sys.argv[1:]
    with open(os.environ['FAKE_LOG'], 'a') as f:
        f.write(json.dumps({'tool': 'aws', 'args': args}) + '\n')
    if args[:2] == ['cloudformation', 'describe-stacks']:
        print('None')   # a project: the bootstrap stack has no DeployRoleArn
    elif args[:2] == ['iam', 'list-access-keys']:
        print(os.environ.get('FAKE_KEYS', ''))
    elif args[:2] == ['iam', 'create-access-key']:
        print(json.dumps({'AccessKey': {'AccessKeyId': os.environ['NEW_KEY'], 'SecretAccessKey': os.environ['SECRET']}}))
    elif args[:2] == ['iam', 'delete-access-key']:
        pass
    else:
        sys.exit('fake aws: not prepared for ' + ' '.join(args))
''').lstrip()


class InstallTestKeyInAProject(unittest.TestCase):

    def setUp(self):
        self.tmp = tempfile.mkdtemp()
        bin_dir = os.path.join(self.tmp, 'bin')
        os.mkdir(bin_dir)
        for name, body in (('gh', FAKE_GH), ('aws', FAKE_AWS)):
            path = os.path.join(bin_dir, name)
            with open(path, 'w') as f:
                f.write(body)
            os.chmod(path, 0o755)
        self.log = os.path.join(self.tmp, 'log.jsonl')
        self.keyfile = os.path.join(self.tmp, 'devhub.key')
        with open(self.keyfile, 'w') as f:
            f.write('-----BEGIN PRIVATE KEY-----\nnot-a-real-key\n-----END PRIVATE KEY-----\n')
        self.env = {**os.environ, 'PATH': bin_dir + os.pathsep + os.environ['PATH'], 'FAKE_LOG': self.log,
                    'SECRET': SECRET, 'NEW_KEY': NEW_KEY, 'FAKE_KEYS': OLD_KEY}

    def run_script(self, answer_key='y'):
        # Test; Dev Hub consumer key, username, key file; make the key?; Region; weekly?
        answers = ['3', 'consumer-key', 'devhub@example.com', self.keyfile, answer_key, 'ca-central-1', 'n']
        run = subprocess.run(['bash', 'scripts/setup-github-secrets.sh'], cwd=REPO, env=self.env,
                             input='\n'.join(answers) + '\n', capture_output=True, text=True, timeout=60)
        return run, self.calls()

    def calls(self):
        if not os.path.exists(self.log):
            return []
        with open(self.log) as f:
            return [json.loads(line) for line in f]

    def test_the_key_goes_straight_into_github_and_is_never_shown(self):
        run, calls = self.run_script()
        self.assertEqual(run.returncode, 0, run.stdout + run.stderr)
        self.assertNotIn(SECRET, run.stdout + run.stderr)
        sets = {c['args'][2]: c for c in calls if c['tool'] == 'gh' and c['args'][:2] == ['secret', 'set']}
        self.assertEqual(sets['AWS_ACCESS_KEY_ID']['stdin'], NEW_KEY)
        self.assertEqual(sets['AWS_SECRET_ACCESS_KEY']['stdin'], SECRET)
        self.assertEqual(sets['AWS_SECRET_ACCESS_KEY']['args'][3:], ['--env', 'Test'])
        # The secret is never an argument of any call.
        self.assertFalse([c for c in calls if any(SECRET in a for a in c['args'])])
        self.assertNotIn('AWS_ROLE_ARN', sets)

    def test_the_older_key_is_deleted_only_after_the_new_one_is_stored(self):
        _, calls = self.run_script()
        order = [i for i, c in enumerate(calls) if c['args'][:3] == ['secret', 'set', 'AWS_SECRET_ACCESS_KEY']]
        delete = [i for i, c in enumerate(calls) if c['args'][:2] == ['iam', 'delete-access-key']]
        self.assertEqual(len(delete), 1)
        self.assertIn(OLD_KEY, calls[delete[0]]['args'])
        self.assertLess(order[0], delete[0])

    def test_the_test_environment_lets_dev_and_pull_requests_in(self):
        _, calls = self.run_script()
        added = [c['args'] for c in calls
                 if any('environments/Test/deployment-branch-policies' in a for a in c['args']) and 'POST' in c['args']]
        self.assertEqual(sorted(a[a.index('-f') + 1] for a in added), ['name=Dev', 'name=refs/pull/*/merge'])

    def test_saying_no_makes_no_key(self):
        run, calls = self.run_script(answer_key='n')
        self.assertEqual(run.returncode, 0, run.stdout + run.stderr)
        self.assertFalse([c for c in calls if c['args'][:2] == ['iam', 'create-access-key']])
        self.assertFalse([c for c in calls if c['args'][:3] == ['secret', 'set', 'AWS_SECRET_ACCESS_KEY']])

    def test_a_user_with_two_keys_gets_no_third(self):
        self.env['FAKE_KEYS'] = f'{OLD_KEY}\tAKIAEXAMPLEOLDKEY001'
        # No key question is asked, so the answers shift by one.
        answers = ['3', 'consumer-key', 'devhub@example.com', self.keyfile, 'ca-central-1', 'n']
        run = subprocess.run(['bash', 'scripts/setup-github-secrets.sh'], cwd=REPO, env=self.env,
                             input='\n'.join(answers) + '\n', capture_output=True, text=True, timeout=60)
        calls = self.calls()
        self.assertEqual(run.returncode, 0, run.stdout + run.stderr)
        self.assertIn('already has two keys', run.stdout)
        self.assertFalse([c for c in calls if c['args'][:2] == ['iam', 'create-access-key']])


if __name__ == '__main__':
    unittest.main()
