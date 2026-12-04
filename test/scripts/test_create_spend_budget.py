"""
Tests for scripts/create-spend-budget.sh: the cloud-agentic-iot-monthly budget
the Home page's spend card reads, made once per AWS account with 20 USD and
the deploying Salesforce user's email unless told otherwise.

`aws` and `sf` are fakes that answer from a small JSON state. Nothing touches
a real account or org.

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

FAKE_AWS = textwrap.dedent(r'''
    #!/usr/bin/env python3
    import json, os, sys
    d = os.environ['FAKE_STATE']
    path = os.path.join(d, 'state.json')
    s = json.load(open(path))
    a = sys.argv[1:]
    open(os.path.join(d, 'calls.log'), 'a').write('aws ' + ' '.join(a) + '\n')
    def opt(n): return a[a.index(n) + 1] if n in a else None
    if a[:2] == ['sts', 'get-caller-identity']:
        print('123456789012'); sys.exit(0)
    if a[:1] == ['budgets']:
        assert opt('--region') == 'us-east-1' and opt('--account-id') == '123456789012'
    if a[:2] == ['budgets', 'describe-budget']:
        b = s['budgets'].get(opt('--budget-name'))
        if b is None:
            sys.stderr.write('NotFoundException\n'); sys.exit(254)
        print(b['BudgetLimit']['Amount'] if opt('--query') else json.dumps({'Budget': b})); sys.exit(0)
    if a[:2] == ['budgets', 'create-budget']:
        if s.get('create_fails'):
            sys.stderr.write('An error occurred (AccessDeniedException)\n'); sys.exit(254)
        b = json.loads(opt('--budget'))
        b['alerts'] = json.loads(opt('--notifications-with-subscribers'))
        s['budgets'][b['BudgetName']] = b
        json.dump(s, open(path, 'w')); sys.exit(0)
    sys.stderr.write('fake aws: unexpected call\n'); sys.exit(2)
    ''').lstrip()

FAKE_SF = textwrap.dedent(r'''
    #!/usr/bin/env python3
    import json, os, sys
    d = os.environ['FAKE_STATE']
    s = json.load(open(os.path.join(d, 'state.json')))
    a = sys.argv[1:]
    open(os.path.join(d, 'calls.log'), 'a').write('sf ' + ' '.join(a) + '\n')
    def opt(n): return a[a.index(n) + 1] if n in a else None
    if a[:2] == ['org', 'display']:
        print(json.dumps({'result': {'username': 'admin@example.com'}})); sys.exit(0)
    if a[:2] == ['data', 'query']:
        assert "Username = 'admin@example.com'" in opt('--query')
        records = [{'Email': s['email']}] if s.get('email') else []
        print(json.dumps({'result': {'records': records}})); sys.exit(0)
    sys.stderr.write('fake sf: unexpected call\n'); sys.exit(2)
    ''').lstrip()


class CreateSpendBudgetTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp()
        self.repo = os.path.join(self.tmp, 'repo')
        os.makedirs(os.path.join(self.repo, 'scripts', 'lib'))
        os.makedirs(os.path.join(self.repo, 'config'))
        for env in ('Dev', 'Prod'):
            shutil.copy(os.path.join(REPO, 'config', f'{env}.json'), os.path.join(self.repo, 'config'))
        shutil.copy(os.path.join(REPO, 'scripts', 'create-spend-budget.sh'), os.path.join(self.repo, 'scripts'))
        shutil.copy(os.path.join(REPO, 'scripts', 'lib', 'common.sh'), os.path.join(self.repo, 'scripts', 'lib'))
        self.state_dir = os.path.join(self.tmp, 'state')
        self.bin = os.path.join(self.tmp, 'bin')
        os.makedirs(self.state_dir)
        os.makedirs(self.bin)
        for name, body in (('aws', FAKE_AWS), ('sf', FAKE_SF)):
            p = os.path.join(self.bin, name)
            with open(p, 'w') as f:
                f.write(body)
            os.chmod(p, 0o755)
        self.state = {'budgets': {}, 'email': 'admin@example.com'}

    def tearDown(self):
        shutil.rmtree(self.tmp)

    def run_script(self, *args, **extra):
        with open(os.path.join(self.state_dir, 'state.json'), 'w') as f:
            json.dump(self.state, f)
        open(os.path.join(self.state_dir, 'calls.log'), 'w').close()
        environ = {k: v for k, v in os.environ.items() if not k.startswith(('SF_', 'GITHUB_', 'BUDGET_', 'AWS_'))}
        environ.update({'PATH': self.bin + os.pathsep + environ['PATH'], 'FAKE_STATE': self.state_dir})
        environ.update(extra)
        result = subprocess.run(['bash', 'scripts/create-spend-budget.sh', *args], cwd=self.repo, env=environ,
                                capture_output=True, text=True, stdin=subprocess.DEVNULL)
        with open(os.path.join(self.state_dir, 'calls.log')) as f:
            calls = f.read().splitlines()
        with open(os.path.join(self.state_dir, 'state.json')) as f:
            state = json.load(f)
        return result, calls, state

    def test_creates_20_usd_with_the_deploying_users_email(self):
        result, _, state = self.run_script('Dev', 'test-org')
        self.assertEqual(result.returncode, 0, result.stderr)
        b = state['budgets']['cloud-agentic-iot-monthly']
        self.assertEqual(b['BudgetLimit'], {'Amount': '20', 'Unit': 'USD'})
        self.assertEqual((b['BudgetType'], b['TimeUnit']), ('COST', 'MONTHLY'))
        self.assertEqual(b['FilterExpression']['Not']['Dimensions']['Values'], ['Credit', 'Refund', 'Tax'])
        self.assertEqual([(n['Notification']['NotificationType'], n['Notification']['Threshold']) for n in b['alerts']],
                         [('ACTUAL', 80), ('FORECASTED', 100)])
        self.assertEqual({sub['Address'] for n in b['alerts'] for sub in n['Subscribers']}, {'admin@example.com'})
        self.assertIn('20 USD a month, alerts to admin@example.com', result.stdout)

    def test_an_existing_budget_is_left_as_it_is(self):
        self.state['budgets'] = {'cloud-agentic-iot-monthly': {'BudgetName': 'cloud-agentic-iot-monthly',
                                                               'BudgetLimit': {'Amount': '50.0', 'Unit': 'USD'}}}
        result, calls, state = self.run_script('Dev', 'test-org')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('already exists', result.stdout)
        self.assertIn('50.0 USD', result.stdout)
        self.assertFalse(any('create-budget' in c for c in calls))
        self.assertFalse(any(c.startswith('sf ') for c in calls), 'no email is needed for a budget that exists')

    def test_budget_usd_and_budget_email_override(self):
        result, calls, state = self.run_script('Dev', 'test-org', BUDGET_USD='50', BUDGET_EMAIL='ops@example.com')
        self.assertEqual(result.returncode, 0, result.stderr)
        b = state['budgets']['cloud-agentic-iot-monthly']
        self.assertEqual(b['BudgetLimit']['Amount'], '50')
        self.assertEqual({sub['Address'] for n in b['alerts'] for sub in n['Subscribers']}, {'ops@example.com'})
        self.assertFalse(any(c.startswith('sf ') for c in calls))

    def test_a_bad_amount_or_email_creates_nothing(self):
        for extra in ({'BUDGET_USD': 'twenty'}, {'BUDGET_USD': '0'}, {'BUDGET_EMAIL': 'x" ,"Address":"y'}):
            result, calls, state = self.run_script('Dev', 'test-org', **extra)
            self.assertNotEqual(result.returncode, 0, extra)
            self.assertEqual(state['budgets'], {})

    def test_a_user_without_an_email_says_how_to_name_one(self):
        self.state['email'] = None
        result, _, state = self.run_script('Dev', 'test-org')
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('BUDGET_EMAIL=you@example.com scripts/create-spend-budget.sh Dev test-org', result.stderr)
        self.assertEqual(state['budgets'], {})

    def test_a_refused_create_names_the_rerun(self):
        self.state['create_fails'] = True
        result, _, _ = self.run_script('Dev', 'test-org')
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('AccessDeniedException', result.stderr)
        self.assertIn('run: scripts/create-spend-budget.sh Dev test-org', result.stderr)

    def test_needs_an_environment(self):
        result, calls, _ = self.run_script()
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(calls, [])


if __name__ == '__main__':
    unittest.main()
