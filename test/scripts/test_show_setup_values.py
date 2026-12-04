"""
Tests for scripts/show-setup-values.sh: it prints again the values
scripts/install.sh ends with, read-only, with no secret, from the same code
install.sh prints with (print_setup_values in scripts/lib/setup-values.sh).

`aws` is a fake that answers from a small JSON state and logs every call, so
the tests can check that only reads were made. Nothing touches a real account.

Run with: python3 -m unittest discover -s test/scripts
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
ROLE = 'arn:aws:iam::123456789012:role/cloud-agentic-iot-salesforce-caller-Dev'
USER = 'cloud-agentic-iot-salesforce-caller'
READS = {('sts', 'get-caller-identity'), ('cloudformation', 'describe-stacks'), ('iam', 'list-access-keys')}

FAKE_AWS = textwrap.dedent(r'''
    #!/usr/bin/env python3
    import json, os, re, sys
    d = os.environ['FAKE_STATE']
    s = json.load(open(os.path.join(d, 'state.json')))
    a = sys.argv[1:]
    open(os.path.join(d, 'calls.log'), 'a').write(' '.join(a) + '\n')
    def opt(n): return a[a.index(n) + 1] if n in a else None
    if s.get('signed_out'):
        sys.stderr.write('Unable to locate credentials\n'); sys.exit(253)
    if a[:2] == ['sts', 'get-caller-identity']:
        print('123456789012'); sys.exit(0)
    if a[:2] == ['cloudformation', 'describe-stacks']:
        key = re.search(r"OutputKey=='([^']+)'", opt('--query')).group(1)
        print(s['outputs'].get(opt('--stack-name') + '|' + key, 'None')); sys.exit(0)
    if a[:2] == ['iam', 'list-access-keys']:
        if opt('--user-name') not in s['keys']:
            sys.stderr.write('NoSuchEntity\n'); sys.exit(254)
        keys = s['keys'][opt('--user-name')]
        print('\t'.join(keys) if keys else 'None'); sys.exit(0)
    sys.stderr.write('fake aws: unexpected call %s\n' % a); sys.exit(2)
    ''').lstrip()

OUTPUTS = {
    'cloud-agentic-iot-queue-relay-Dev|SalesforceCallerRoleArn': ROLE,
    'cloud-agentic-iot-slack-integration-Dev|SlackCommandsUrl': 'https://slack.execute-api.example/Dev/slack/commands',
    'cloud-agentic-iot-patient-vitals-Dev|ArchiveBucketName': 'cloud-agentic-iot-archive-dev',
    'cloud-agentic-iot-patient-vitals-Dev|DataCloudFolder': 'datacloud/room-readings/',
    'cloud-agentic-iot-mcp-server-Dev|McpServerEndpoint': 'https://mcp.lambda-url.example/',
    'cloud-agentic-iot-mcp-server-Dev|McpClientRoleArn': 'arn:aws:iam::123456789012:role/cloud-agentic-iot-mcp-client-Dev',
}


class ShowSetupValuesTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp()
        self.repo = os.path.join(self.tmp, 'repo')
        os.makedirs(os.path.join(self.repo, 'scripts', 'lib'))
        shutil.copytree(os.path.join(REPO, 'config'), os.path.join(self.repo, 'config'))
        shutil.copy(os.path.join(REPO, 'scripts', 'show-setup-values.sh'), os.path.join(self.repo, 'scripts'))
        shutil.copy(os.path.join(REPO, 'scripts', 'lib', 'common.sh'), os.path.join(self.repo, 'scripts', 'lib'))
        shutil.copy(os.path.join(REPO, 'scripts', 'lib', 'setup-values.sh'), os.path.join(self.repo, 'scripts', 'lib'))
        self.state_dir = os.path.join(self.tmp, 'state')
        self.bin = os.path.join(self.tmp, 'bin')
        os.makedirs(self.state_dir)
        os.makedirs(self.bin)
        p = os.path.join(self.bin, 'aws')
        with open(p, 'w') as f:
            f.write(FAKE_AWS)
        os.chmod(p, 0o755)
        self.state = {'outputs': dict(OUTPUTS), 'keys': {USER: ['AKIAEXAMPLE1']}}

    def tearDown(self):
        shutil.rmtree(self.tmp)

    def run_script(self, *args):
        with open(os.path.join(self.state_dir, 'state.json'), 'w') as f:
            json.dump(self.state, f)
        open(os.path.join(self.state_dir, 'calls.log'), 'w').close()
        environ = {k: v for k, v in os.environ.items() if not k.startswith(('GITHUB_', 'AWS_', 'NEW_KEY'))}
        environ.update({'PATH': self.bin + os.pathsep + environ['PATH'], 'FAKE_STATE': self.state_dir,
                        'AWS_PROFILE': 'test-cloud-agentic-iot'})
        result = subprocess.run(['bash', 'scripts/show-setup-values.sh', *args], cwd=self.repo, env=environ,
                                capture_output=True, text=True, stdin=subprocess.DEVNULL)
        with open(os.path.join(self.state_dir, 'calls.log')) as f:
            calls = f.read().splitlines()
        return result, calls

    def value(self, stdout, label):
        m = re.search(r'^  %s\s+(.*)$' % re.escape(label), stdout, re.M)
        self.assertIsNotNone(m, 'no "%s" line in:\n%s' % (label, stdout))
        return m.group(1)

    def test_prints_every_value_install_sh_ends_with(self):
        result, _ = self.run_script('Dev')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('Values for the Setup steps', result.stdout)
        self.assertIn('AWS account 123456789012, profile test-cloud-agentic-iot, environment Dev', result.stdout)
        self.assertEqual(self.value(result.stdout, 'Step 7b, STS Access Key'), 'AKIAEXAMPLE1')
        self.assertEqual(self.value(result.stdout, 'Step 7b, IAM Role ARN'), ROLE)
        self.assertEqual(self.value(result.stdout, 'Step 8a, Slack Request URL'), OUTPUTS['cloud-agentic-iot-slack-integration-Dev|SlackCommandsUrl'])
        self.assertEqual(self.value(result.stdout, 'Step 9, Data Cloud bucket'), 'cloud-agentic-iot-archive-dev')
        self.assertEqual(self.value(result.stdout, 'Step 9, Data Cloud folder'), 'datacloud/room-readings/')
        self.assertEqual(self.value(result.stdout, 'Step 11, MCP endpoint'), 'https://mcp.lambda-url.example/')
        self.assertEqual(self.value(result.stdout, 'Step 11, MCP client role'), OUTPUTS['cloud-agentic-iot-mcp-server-Dev|McpClientRoleArn'])

    def test_says_the_secret_was_shown_once_and_how_to_get_a_new_key(self):
        result, _ = self.run_script('Dev')
        self.assertEqual(self.value(result.stdout, 'Step 7b, STS Access Secret'), 'shown once, when the key was made')
        self.assertIn('NEW_KEY=yes scripts/create-salesforce-caller.sh Dev', result.stdout)

    def test_only_reads(self):
        _, calls = self.run_script('Dev')
        self.assertTrue(calls)
        for call in calls:
            self.assertIn(tuple(call.split()[:2]), READS, call)
        self.assertIn('iam list-access-keys --user-name %s' % USER, ' '.join(calls))

    def test_a_stack_not_deployed_yet_says_so_and_still_exits_cleanly(self):
        del self.state['outputs']['cloud-agentic-iot-mcp-server-Dev|McpServerEndpoint']
        self.state['keys'] = {}
        result, _ = self.run_script('Dev')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.value(result.stdout, 'Step 11, MCP endpoint'), '(not deployed)')
        self.assertEqual(self.value(result.stdout, 'Step 7b, STS Access Key'), '(not made yet)')

    def test_signed_out_of_aws_it_says_to_sign_in(self):
        self.state['signed_out'] = True
        result, _ = self.run_script('Dev')
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('aws login', result.stderr)

    def test_names_the_environment(self):
        result, calls = self.run_script()
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(calls, [])


class SameTableAsInstallTest(unittest.TestCase):
    """One table, one place: install.sh and show-setup-values.sh both print it
    through print_setup_values, so a value added to one is in the other."""

    def read(self, rel):
        with open(os.path.join(REPO, rel)) as f:
            return f.read()

    def test_both_scripts_print_through_the_shared_function(self):
        install = self.read('scripts/install.sh')
        show = self.read('scripts/show-setup-values.sh')
        self.assertRegex(install, r'(?m)^print_setup_values "\$ENV"$')
        self.assertRegex(show, r'(?m)^print_setup_values "\$ENV"$')
        for text in (install, show):
            self.assertNotIn('SalesforceCallerRoleArn', text, 'the table belongs in print_setup_values only')
            self.assertNotIn('McpServerEndpoint', text)

    def test_the_shared_table_never_prints_a_secret(self):
        common = self.read('scripts/lib/setup-values.sh')
        body = common[common.index('print_setup_values() {'):common.index('_setup_value() {')]
        self.assertNotIn('SecretAccessKey', body)
        self.assertNotIn('create-access-key', body)
        self.assertNotIn('ssm get-parameter', body)


if __name__ == '__main__':
    unittest.main()
