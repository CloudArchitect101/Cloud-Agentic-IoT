"""
Tests for scripts/install.sh, the Quick install's one-run deploy.

It only chains other scripts, so here those scripts are stubs that log how
they were called, and `aws` and `sf` are fakes that answer from a small JSON
state. The real scripts/lib/common.sh is used, so the Prod guard is the real
one. Nothing touches a real account or org.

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
CHAINED = ['setup-integration-user.sh', 'deploy-integration-app.sh', 'seed-ssm.sh', 'check.sh', 'deploy-aws.sh', 'deploy-salesforce.sh',
           'deploy-integration-app.sh', 'bootstrap-salesforce.sh', 'publish-agent.sh', 'assign-data-cloud-user.sh', 'setup-portal-agent.sh',
           'assign-portal-guest-user.sh']

# Run on every install, SKIP_AGENT too, so it is checked on its own, not in CHAINED.
SAMPLE_PERSON = 'setup-sample-person.sh'
QUEUE = 'assign-care-team-queue.sh'
BUDGET = 'create-spend-budget.sh'
CALLER = 'create-salesforce-caller.sh'

STUB = textwrap.dedent('''\
    #!/usr/bin/env bash
    printf '%s\\n' "$(basename "$0") $* org=${SF_TARGET_ORG:-} key=${SF_INTEGRATION_JWT_KEY_FILE:-} reader=${DATA_CLOUD_READER_USER:-} user=${SF_INTEGRATION_USERNAME:-}" >> "$FAKE_STATE/calls.log"
    # deploy-aws.sh names why it skipped the SOP index in this file, as the real one does.
    if [ "$(basename "$0")" = deploy-aws.sh ] && [ -f "$FAKE_STATE/sop-index-skipped" ]; then
      cp "$FAKE_STATE/sop-index-skipped" "$SOP_INDEX_SKIPPED_FILE"
    fi
    ''')

FAKE_AWS = textwrap.dedent(r'''
    #!/usr/bin/env python3
    import json, os, re, sys
    d = os.environ['FAKE_STATE']
    state = json.load(open(os.path.join(d, 'state.json')))
    args = sys.argv[1:]
    open(os.path.join(d, 'calls.log'), 'a').write('aws ' + ' '.join(args) + '\n')
    def opt(name):
        return args[args.index(name) + 1] if name in args else None
    if args[:2] == ['iam', 'get-user']:
        sys.exit(0 if opt('--user-name') in state['iam_users'] else 254)
    if args[:2] == ['iam', 'create-user']:
        state['iam_users'].append(opt('--user-name'))
        json.dump(state, open(os.path.join(d, 'state.json'), 'w'))
        print('{}'); sys.exit(0)
    if args[:2] == ['ssm', 'get-parameter']:
        value = state['ssm'].get(opt('--name'))
        if value is None:
            sys.exit(254)
        print(value); sys.exit(0)
    if args[:2] == ['cloudformation', 'describe-stacks']:
        key = re.search(r"OutputKey=='([^']+)'", opt('--query')).group(1)
        print(state['outputs'].get(opt('--stack-name') + '|' + key, 'None')); sys.exit(0)
    if args[:2] == ['bedrock', 'get-foundation-model-availability']:
        if 'bedrock_auth' not in state:
            sys.exit(254)
        print(state['bedrock_auth']); sys.exit(0)
    if args[:2] == ['s3', 'cp']:
        state.setdefault('s3', []).append(args[3])
        json.dump(state, open(os.path.join(d, 'state.json'), 'w'))
        sys.exit(0)
    if args[:2] == ['iam', 'list-access-keys']:
        print('None'); sys.exit(0)
    if args[:3] == ['configure', 'get', 'region']:
        print(state.get('region', '')); sys.exit(0)
    sys.stderr.write('fake aws: unexpected call\n'); sys.exit(2)
    ''').lstrip()

FAKE_SF = textwrap.dedent(r'''
    #!/usr/bin/env python3
    import json, os, re, sys
    d = os.environ['FAKE_STATE']
    state = json.load(open(os.path.join(d, 'state.json')))
    args = sys.argv[1:]
    open(os.path.join(d, 'calls.log'), 'a').write('sf ' + ' '.join(args) + '\n')
    def opt(name):
        return args[args.index(name) + 1] if name in args else None
    if args[:2] == ['data', 'query']:
        q = opt('--query')
        if q.startswith('SELECT Id FROM BotVersion WHERE'):
            assert "DeveloperName = 'Patient_Care_Agent'" in q and "Status = 'Active'" in q
            if state.get('agent_query_fails'):
                print(json.dumps({'status': 1, 'name': 'INVALID_TYPE', 'message': 'sObject type BotVersion is not supported'}))
                sys.exit(1)
            n = 1 if state.get('agent_active') else 0
        elif q.startswith('SELECT Id FROM ApexClass WHERE'):
            n = 0 if state.get('no_snapshot_class') else 1
        elif q.startswith('SELECT Id FROM CronTrigger WHERE'):
            assert "CronJobDetail.Name = 'Business Value snapshot'" in q
            n = 1 if state.get('snapshot_scheduled') else 0
        elif q.startswith('SELECT Id FROM PermissionSet WHERE'):
            name = re.search(r"Name = '([^']+)'", q).group(1)
            n = 1 if name in state['permsets'] else 0
        else:
            name = re.search(r"PermissionSet.Name = '([^']+)'", q).group(1)
            m = re.search(r"Assignee.Username = '([^']+)'", q)
            who = m.group(1) if m else 'autoproc'
            n = 1 if who in state['assigned'].get(name, []) else 0
        print(json.dumps({'result': {'totalSize': n}})); sys.exit(0)
    if args[:3] == ['org', 'assign', 'permset']:
        name, who = opt('--name'), opt('--on-behalf-of') or 'me'
        if who in state['assigned'].get(name, []):
            print('Error: Duplicate PermissionSetAssignment'); sys.exit(1)
        state['assigned'].setdefault(name, []).append(who)
        json.dump(state, open(os.path.join(d, 'state.json'), 'w'))
        print('Permset Assignment ' + name); sys.exit(0)
    if args[:2] == ['apex', 'run']:
        body = sys.stdin.read()
        if 'ValueSnapshotJob' in body:
            assert "System.schedule('Business Value snapshot', '0 0 1 * * ?', new ValueSnapshotJob());" in body
            assert 'ValueSnapshotService.takeSnapshot();' in body
            if state.get('snapshot_fails'):
                sys.exit(1)
            state['snapshot_scheduled'] = True
            state['snapshots'] = state.get('snapshots', 0) + 1
            json.dump(state, open(os.path.join(d, 'state.json'), 'w'))
            sys.exit(0)
        assert 'AutomatedProcess' in body
        name = re.search(r"FROM PermissionSet WHERE Name = '([^']+)'", body).group(1)
        state['assigned'].setdefault(name, []).append('autoproc')
        json.dump(state, open(os.path.join(d, 'state.json'), 'w'))
        sys.exit(0)
    sys.stderr.write('fake sf: unexpected call\n'); sys.exit(2)
    ''').lstrip()


class InstallTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp()
        self.repo = os.path.join(self.tmp, 'repo')
        os.makedirs(os.path.join(self.repo, 'scripts', 'lib'))
        shutil.copy(os.path.join(REPO, 'scripts', 'install.sh'), os.path.join(self.repo, 'scripts'))
        shutil.copy(os.path.join(REPO, 'scripts', 'lib', 'common.sh'), os.path.join(self.repo, 'scripts', 'lib'))
        shutil.copy(os.path.join(REPO, 'scripts', 'lib', 'setup-values.sh'), os.path.join(self.repo, 'scripts', 'lib'))
        for name in CHAINED:
            self._write(os.path.join(self.repo, 'scripts', name), STUB)
        for name in (SAMPLE_PERSON, QUEUE, BUDGET, CALLER):
            self._write(os.path.join(self.repo, 'scripts', name), STUB)
        # Its stdout is the username install.sh hands to seed-ssm.sh.
        self._write(os.path.join(self.repo, 'scripts', 'setup-integration-user.sh'),
                    STUB + 'echo "${INTEGRATION_USER:-integration.made@example.com}"\n')
        self.state_dir = os.path.join(self.tmp, 'state')
        self.bin = os.path.join(self.tmp, 'bin')
        os.makedirs(self.state_dir)
        os.makedirs(self.bin)
        self._write(os.path.join(self.bin, 'aws'), FAKE_AWS)
        self._write(os.path.join(self.bin, 'sf'), FAKE_SF)
        self.state = {
            'iam_users': [],
            'ssm': {'/cloud-agentic-iot/salesforce/username': 'integration@iot-dev.example.com'},
            'outputs': {'cloud-agentic-iot-queue-relay-Dev|QueueDepthEndpoint': 'https://abc.execute-api.example/Dev',
                        'cloud-agentic-iot-queue-relay-Dev|SalesforceCallerRoleArn': ROLE},
            'region': 'us-east-2',
            'permsets': ['Device_Platform_Admin', 'Platform_Usage_Viewer', 'Business_Value_Viewer', 'Patient_Care_Agent',
                         'Device_Integration', 'AWS_IoT_Relay_Credential_Reader'],
            'assigned': {},
        }

    def tearDown(self):
        shutil.rmtree(self.tmp)

    def _write(self, path, text):
        with open(path, 'w') as f:
            f.write(text)
        os.chmod(path, 0o755)

    def run_install(self, env='Dev', **extra):
        with open(os.path.join(self.state_dir, 'state.json'), 'w') as f:
            json.dump(self.state, f)
        open(os.path.join(self.state_dir, 'calls.log'), 'w').close()
        environ = {k: v for k, v in os.environ.items() if not k.startswith(('SF_', 'DATA_CLOUD', 'SKIP_', 'REPUBLISH_', 'GITHUB_', 'AWS_'))}
        environ.update({'PATH': self.bin + os.pathsep + environ['PATH'], 'FAKE_STATE': self.state_dir})
        environ.update(extra)
        result = subprocess.run(['bash', 'scripts/install.sh', env], cwd=self.repo, env=environ,
                                capture_output=True, text=True, stdin=subprocess.DEVNULL)
        with open(os.path.join(self.state_dir, 'calls.log')) as f:
            calls = f.read().splitlines()
        with open(os.path.join(self.state_dir, 'state.json')) as f:
            state = json.load(f)
        return result, calls, state

    def chained(self, calls):
        return [c.split()[0] for c in calls if c.split()[0] in CHAINED]

    def test_refuses_prod_from_a_laptop(self):
        result, calls, _ = self.run_install('Prod')
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('pipeline', result.stderr)
        self.assertEqual(calls, [])

    def test_runs_the_scripts_in_the_quick_install_order(self):
        result, calls, _ = self.run_install(SF_TARGET_ORG='test-me')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.chained(calls), CHAINED)
        for call in calls:
            if call.split()[0] in CHAINED:
                self.assertIn('org=test-me', call)
        self.assertIn('Values for the Setup steps', result.stdout)
        self.assertRegex(result.stdout, r'Step 7b, IAM Role ARN +' + ROLE)
        # The named credential is made for you, so its URL is not a value to type.
        self.assertNotIn('named credential URL', result.stdout)
        self.assertNotIn('Step 7c', result.stdout)
        self.assertRegex(result.stdout, r'Step 8a, Slack Request URL +\(not deployed\)')
        self.assertNotIn('None', result.stdout)

    def test_names_a_skipped_sop_index_at_the_end_and_still_finishes(self):
        # What deploy-aws.sh writes when Bedrock refused the account: a hold,
        # or a new account's zero quota that throttles every call.
        skipped = os.path.join(self.state_dir, 'sop-index-skipped')
        self._write(skipped, "Amazon Bedrock refused the Dev account's embedding calls, so it can't use Bedrock yet.\n")
        result, calls, _ = self.run_install()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.chained(calls), CHAINED)
        self.assertIn("Bedrock refused the Dev account's embedding calls", result.stderr)
        self.assertIn('scripts/index-sops.sh Dev --force', result.stderr)
        self.assertIn('Dev is installed', result.stdout)
        os.remove(skipped)
        result, _, _ = self.run_install()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertNotIn('index-sops.sh', result.stderr)

    def test_offers_the_integration_key_file_when_it_is_there(self):
        self._write(os.path.join(self.repo, 'scripts', 'server-integration.key'), 'not-a-real-key\n')
        self._write(os.path.join(self.repo, 'scripts', 'server-integration.crt'), 'not-a-real-cert\n')
        _, calls, _ = self.run_install()
        seed = next(c for c in calls if c.startswith('seed-ssm.sh'))
        self.assertIn('key=scripts/server-integration.key', seed)
        # An existing pair is kept: a new one would need a new upload to the app.
        with open(os.path.join(self.repo, 'scripts', 'server-integration.key')) as f:
            self.assertEqual(f.read(), 'not-a-real-key\n')

    def test_makes_the_integration_certificate_once_and_keeps_the_key_private(self):
        result, calls, _ = self.run_install()
        self.assertEqual(result.returncode, 0, result.stderr)
        key = os.path.join(self.repo, 'scripts', 'server-integration.key')
        with open(os.path.join(self.repo, 'scripts', 'server-integration.crt')) as f:
            self.assertIn('BEGIN CERTIFICATE', f.read())
        self.assertEqual(os.stat(key).st_mode & 0o077, 0)
        self.assertIn('key=scripts/server-integration.key', next(c for c in calls if c.startswith('seed-ssm.sh')))

    def test_half_a_certificate_pair_stops_before_anything_is_seeded(self):
        self._write(os.path.join(self.repo, 'scripts', 'server-integration.crt'), 'not-a-real-cert\n')
        result, calls, _ = self.run_install()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('pair', result.stdout + result.stderr)
        self.assertNotIn('seed-ssm.sh', self.chained(calls))

    def test_says_where_the_consumer_key_comes_from_only_until_ssm_has_it(self):
        result, _, _ = self.run_install()
        self.assertIn('Enable JWT Bearer Flow', result.stdout + result.stderr)
        self.state['ssm']['/cloud-agentic-iot/salesforce/consumer-key'] = '3MVG-real'
        result, _, _ = self.run_install()
        self.assertNotIn('Enable JWT Bearer Flow', result.stdout + result.stderr)

    def test_skips_check_and_agent_when_asked(self):
        _, calls, _ = self.run_install(SKIP_CHECK='yes', SKIP_AGENT='yes')
        self.assertEqual(self.chained(calls), ['setup-integration-user.sh', 'deploy-integration-app.sh', 'seed-ssm.sh', 'deploy-aws.sh',
                                               'deploy-salesforce.sh', 'deploy-integration-app.sh', 'bootstrap-salesforce.sh',
                                               'assign-data-cloud-user.sh', 'assign-portal-guest-user.sh'])

    def test_seeds_the_integration_user_it_found_or_made(self):
        _, calls, _ = self.run_install()
        self.assertIn('user=integration@iot-dev.example.com', next(c for c in calls if c.startswith('seed-ssm.sh')))
        del self.state['ssm']['/cloud-agentic-iot/salesforce/username']
        _, calls, _ = self.run_install()
        self.assertIn('user=integration.made@example.com', next(c for c in calls if c.startswith('seed-ssm.sh')))
        # A username you name yourself is used as it is.
        _, calls, _ = self.run_install(SF_INTEGRATION_USERNAME='mine@example.com')
        self.assertNotIn('setup-integration-user.sh', self.chained(calls))
        self.assertIn('user=mine@example.com', next(c for c in calls if c.startswith('seed-ssm.sh')))

    def test_creates_the_credential_pieces_with_this_environments_values(self):
        _, calls, _ = self.run_install(SF_TARGET_ORG='test-me')
        call = next(c for c in calls if c.startswith('bootstrap-salesforce.sh'))
        self.assertIn('test-me --url https://abc.execute-api.example/Dev --region us-east-2', call)
        # Before the permission sets, so a first run can already assign AWS_IoT_Relay_Callers.
        first_assign = next(i for i, c in enumerate(calls) if c.startswith('sf org assign permset'))
        self.assertLess(calls.index(call), first_assign)

    def test_values_the_stack_lacks_are_left_as_placeholders(self):
        self.state['outputs'] = {}
        self.state['region'] = ''
        _, calls, _ = self.run_install(SF_TARGET_ORG='test-me')
        call = next(c for c in calls if c.startswith('bootstrap-salesforce.sh'))
        self.assertEqual(call.split(' org=')[0], 'bootstrap-salesforce.sh test-me')

    def test_a_failed_bootstrap_does_not_stop_the_install(self):
        self._write(os.path.join(self.repo, 'scripts', 'bootstrap-salesforce.sh'),
                    STUB + 'exit 1\n')
        result, calls, _ = self.run_install()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('publish-agent.sh', self.chained(calls))
        self.assertIn('Make them in Setup', result.stdout + result.stderr)

    def test_skip_bootstrap_leaves_the_credential_to_setup(self):
        _, calls, _ = self.run_install(SKIP_BOOTSTRAP='yes')
        self.assertNotIn('bootstrap-salesforce.sh', self.chained(calls))

    def test_an_org_that_already_runs_the_agent_keeps_it(self):
        self.state['agent_active'] = True
        result, calls, _ = self.run_install()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertNotIn('publish-agent.sh', self.chained(calls))
        self.assertIn('REPUBLISH_AGENT=yes', result.stdout + result.stderr)

    def test_an_org_that_cannot_say_is_not_published_to(self):
        self.state['agent_query_fails'] = True
        result, calls, _ = self.run_install()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertNotIn('publish-agent.sh', self.chained(calls))
        self.assertIn('Could not tell', result.stdout + result.stderr)
        self.assertNotIn('already has an active version', result.stdout + result.stderr)

    def test_republish_agent_replaces_a_running_agent_when_asked(self):
        self.state['agent_active'] = True
        _, calls, _ = self.run_install(REPUBLISH_AGENT='yes')
        self.assertEqual(self.chained(calls), CHAINED)

    def test_creates_the_data_cloud_reader_before_the_aws_deploy(self):
        result, calls, state = self.run_install(DATA_CLOUD_READER_USER='cloud-agentic-iot-data-cloud-reader')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('cloud-agentic-iot-data-cloud-reader', state['iam_users'])
        create = next(i for i, c in enumerate(calls) if c.startswith('aws iam create-user'))
        deploy = next(i for i, c in enumerate(calls) if c.startswith('deploy-aws.sh'))
        self.assertLess(create, deploy)
        self.assertIn('reader=cloud-agentic-iot-data-cloud-reader', calls[deploy])

    def test_keeps_an_existing_data_cloud_reader(self):
        self.state['iam_users'] = ['cloud-agentic-iot-data-cloud-reader']
        _, calls, _ = self.run_install(DATA_CLOUD_READER_USER='cloud-agentic-iot-data-cloud-reader')
        self.assertFalse(any(c.startswith('aws iam create-user') for c in calls))

    def test_assigns_permission_sets_once_and_reports_a_missing_one(self):
        result, _, state = self.run_install()
        self.assertEqual(result.returncode, 0, result.stderr)
        for name in ['Device_Platform_Admin', 'Platform_Usage_Viewer', 'Business_Value_Viewer', 'Patient_Care_Agent']:
            self.assertEqual(state['assigned'][name], ['me'])
        self.assertEqual(sorted(state['assigned']['AWS_IoT_Relay_Credential_Reader']), ['integration@iot-dev.example.com', 'me'])
        self.assertEqual(state['assigned']['Device_Integration'], ['integration@iot-dev.example.com'])
        self.assertNotIn('AWS_IoT_Relay_Callers', state['assigned'])
        self.assertIn('no AWS_IoT_Relay_Callers yet', result.stderr)

        # A second run, after step 6 made the set: only what is new is assigned.
        self.state = state
        self.state['permsets'].append('AWS_IoT_Relay_Callers')
        result, calls, state = self.run_install()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(state['assigned']['Device_Platform_Admin'], ['me'])
        self.assertEqual(state['assigned']['Device_Integration'], ['integration@iot-dev.example.com'])
        self.assertEqual(sorted(state['assigned']['AWS_IoT_Relay_Callers']),
                         ['autoproc', 'integration@iot-dev.example.com', 'me'])
        # The Automated Process user's callouts need the credential Read too,
        # which lives in the repo set, not in AWS_IoT_Relay_Callers.
        self.assertEqual(sorted(state['assigned']['AWS_IoT_Relay_Credential_Reader']),
                         ['autoproc', 'integration@iot-dev.example.com', 'me'])
        self.assertIn('already holds Device_Platform_Admin', result.stdout)

        # A third run changes nothing.
        self.state = state
        result, calls, state = self.run_install()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertFalse(any(c.startswith('sf apex run') for c in calls))
        self.assertEqual(state['snapshots'], 1, 'the snapshot is scheduled and taken once, on the first run')

    def test_turns_the_business_value_dashboard_on(self):
        # Dec 2, a fresh org: every Business Value tile said "This report
        # cannot be used as the source for this component" until the admin
        # held Business_Value_Viewer.
        result, calls, state = self.run_install()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(state['assigned']['Business_Value_Viewer'], ['me'])
        self.assertTrue(state['snapshot_scheduled'])
        self.assertEqual(state['snapshots'], 1)
        self.assertIn('scheduled the nightly Business Value snapshot', result.stdout)

        self.state = state
        result, _, state = self.run_install()
        self.assertEqual(state['snapshots'], 1, 'never scheduled twice')
        self.assertIn('already scheduled', result.stdout)

    def test_a_failed_snapshot_does_not_stop_the_install(self):
        self.state['snapshot_fails'] = True
        result, calls, _ = self.run_install()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('Could not schedule the Business Value snapshot', result.stderr)
        self.assertIn('assign-portal-guest-user.sh', ' '.join(calls))

    def test_no_snapshot_before_the_class_is_deployed(self):
        self.state['no_snapshot_class'] = True
        result, calls, state = self.run_install()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertNotIn('snapshots', state)
        self.assertIn('no ValueSnapshotJob class yet', result.stderr)

    def test_one_run_on_an_empty_org_gives_the_aws_callers_set_to_you_and_the_integration_user(self):
        # Nov 30, a new org: the set comes from bootstrap-salesforce.sh, which
        # runs after the deploy, so the assignments must come after it too.
        self._write(os.path.join(self.repo, 'scripts', 'bootstrap-salesforce.sh'), STUB + textwrap.dedent('''\
            python3 - <<'PY'
            import json, os
            p = os.path.join(os.environ['FAKE_STATE'], 'state.json')
            s = json.load(open(p)); s['permsets'].append('AWS_IoT_Relay_Callers'); json.dump(s, open(p, 'w'))
            PY
            '''))
        result, _, state = self.run_install()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(sorted(state['assigned']['AWS_IoT_Relay_Callers']),
                         ['autoproc', 'integration@iot-dev.example.com', 'me'])
        self.assertNotIn('no AWS_IoT_Relay_Callers yet', result.stderr)

    def test_the_agents_permission_set_is_assigned_after_the_agent_is_published(self):
        # Salesforce takes Patient_Care_Agent only once the agent exists
        # (publish-agent.sh deploys it), so it is assigned after the publish.
        result, calls, state = self.run_install()
        self.assertEqual(result.returncode, 0, result.stderr)
        publish = next(i for i, c in enumerate(calls) if c.startswith('publish-agent.sh'))
        assign = next(i for i, c in enumerate(calls) if c.startswith('sf org assign permset --name Patient_Care_Agent '))
        self.assertLess(publish, assign)
        self.assertEqual(state['assigned']['Patient_Care_Agent'], ['me'])

    def test_gives_you_slack_access_when_the_org_has_it(self):
        self.state['permsets'].append('SlackAccess')
        result, _, state = self.run_install()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(state['assigned']['SlackAccess'], ['me'])

    def test_an_org_without_slack_access_still_installs(self):
        result, _, state = self.run_install()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertNotIn('SlackAccess', state['assigned'])
        self.assertIn('no SlackAccess (Slack Access)', result.stdout + result.stderr)

    def test_gives_the_portal_guest_user_its_set_after_the_portal_agent(self):
        # Dec 2: the step 10 click path (site -> Administration -> Pages -> Public Access)
        # is not in the new Experience Builder, so install.sh does it on every run.
        result, calls, _ = self.run_install(SF_TARGET_ORG='test-me')
        self.assertEqual(result.returncode, 0, result.stderr)
        guest = next(i for i, c in enumerate(calls) if c.startswith('assign-portal-guest-user.sh'))
        self.assertTrue(calls[guest].startswith('assign-portal-guest-user.sh test-me '))
        portal = next(i for i, c in enumerate(calls) if c.startswith('setup-portal-agent.sh'))
        self.assertLess(portal, guest)

    def test_a_failed_guest_user_assignment_does_not_stop_the_install(self):
        self._write(os.path.join(self.repo, 'scripts', 'assign-portal-guest-user.sh'), STUB + 'exit 1\n')
        result, _, _ = self.run_install(SF_TARGET_ORG='test-me')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('run: scripts/assign-portal-guest-user.sh test-me', result.stderr)
    def test_gives_you_data_cloud_user_after_the_other_sets(self):
        # Dec 2: the step 9 click path is now scripts/assign-data-cloud-user.sh,
        # which install.sh runs for you on every run (a note until Data Cloud is set up).
        result, calls, _ = self.run_install(SF_TARGET_ORG='test-me')
        self.assertEqual(result.returncode, 0, result.stderr)
        dc = next(i for i, c in enumerate(calls) if c.startswith('assign-data-cloud-user.sh'))
        self.assertTrue(calls[dc].startswith('assign-data-cloud-user.sh test-me '))
        slack = max(i for i, c in enumerate(calls) if 'SlackAccess' in c)
        self.assertLess(slack, dc)

    def test_a_failed_data_cloud_user_assignment_does_not_stop_the_install(self):
        self._write(os.path.join(self.repo, 'scripts', 'assign-data-cloud-user.sh'), STUB + 'exit 1\n')
        result, calls, _ = self.run_install(SF_TARGET_ORG='test-me')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('run: scripts/assign-data-cloud-user.sh test-me', result.stderr)
        self.assertIn('Values for the Setup steps', result.stdout)

    def test_puts_the_sample_file_in_the_data_cloud_folder(self):
        # Data Cloud won't create a stream on an empty folder (Dec 2).
        self.state['outputs']['cloud-agentic-iot-patient-vitals-Dev|ArchiveBucketName'] = 'archive-bucket'
        self.state['outputs']['cloud-agentic-iot-patient-vitals-Dev|DataCloudFolder'] = 'datacloud/room-readings/'
        result, _, state = self.run_install()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(state['s3'], ['s3://archive-bucket/datacloud/room-readings/room-readings-sample.csv'])

    def test_no_sample_file_when_the_data_cloud_copy_is_off(self):
        self.state['outputs']['cloud-agentic-iot-patient-vitals-Dev|ArchiveBucketName'] = 'archive-bucket'
        self.state['outputs']['cloud-agentic-iot-patient-vitals-Dev|DataCloudFolder'] = 'off: set DataCloudExport to true'
        result, _, state = self.run_install()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertNotIn('s3', state)

    def test_without_the_agents_permission_set_the_install_says_how_to_get_it(self):
        self.state['permsets'].remove('Patient_Care_Agent')
        result, _, state = self.run_install()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertNotIn('Patient_Care_Agent', state['assigned'])
        self.assertIn('deploys right after the agent is published', result.stderr)
        self.assertNotIn('no Patient_Care_Agent yet, so you did not get it', result.stderr)

    def test_waits_for_a_real_integration_username(self):
        self.state['ssm'] = {'/cloud-agentic-iot/salesforce/username': 'placeholder'}
        result, _, state = self.run_install()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertNotIn('Device_Integration', state['assigned'])
        self.assertIn('No integration username in SSM yet', result.stderr)


    def test_gives_you_a_role_and_makes_the_sample_person_after_the_portal_agent(self):
        # Dec 2: step 10's role and test Person Account clicks are now
        # scripts/setup-sample-person.sh, run for you on every install.
        result, calls, _ = self.run_install(SF_TARGET_ORG='test-me')
        self.assertEqual(result.returncode, 0, result.stderr)
        names = [c.split()[0] for c in calls]
        person = names.index(SAMPLE_PERSON)
        self.assertTrue(calls[person].startswith(SAMPLE_PERSON + ' test-me '))
        self.assertLess(names.index('setup-portal-agent.sh'), person)
        self.assertLess(max(i for i, c in enumerate(calls) if 'AWS_IoT_Relay_Callers' in c), person)
        _, calls, _ = self.run_install(SKIP_AGENT='yes')
        self.assertIn(SAMPLE_PERSON, [c.split()[0] for c in calls])

    def test_a_failed_sample_person_does_not_stop_the_install(self):
        self._write(os.path.join(self.repo, 'scripts', SAMPLE_PERSON), STUB + 'exit 1\n')
        result, _, _ = self.run_install(SF_TARGET_ORG='test-me')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('run: scripts/setup-sample-person.sh test-me', result.stderr)
        self.assertIn('Values for the Setup steps', result.stdout)

    def test_puts_you_on_the_care_team_queue_after_every_deploy_that_touches_it(self):
        # Dec 4: Quick Install's "Setup -> Queues -> Care_Team_Queue" step is
        # now scripts/assign-care-team-queue.sh, run for you on every install.
        result, calls, _ = self.run_install(SF_TARGET_ORG='test-me')
        self.assertEqual(result.returncode, 0, result.stderr)
        names = [c.split()[0] for c in calls]
        queue = names.index(QUEUE)
        self.assertTrue(calls[queue].startswith(QUEUE + ' test-me '))
        for before in ('deploy-salesforce.sh', 'setup-portal-agent.sh', SAMPLE_PERSON):
            self.assertLess(names.index(before), queue, before)
        _, calls, _ = self.run_install(SKIP_AGENT='yes')
        self.assertIn(QUEUE, [c.split()[0] for c in calls])

    def test_a_failed_queue_membership_does_not_stop_the_install(self):
        self._write(os.path.join(self.repo, 'scripts', QUEUE), STUB + 'exit 1\n')
        result, _, _ = self.run_install(SF_TARGET_ORG='test-me')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('run: scripts/assign-care-team-queue.sh test-me', result.stderr)

    def test_creates_the_spend_budget_for_this_environment_and_org(self):
        result, calls, _ = self.run_install(SF_TARGET_ORG='test-me')
        self.assertEqual(result.returncode, 0, result.stderr)
        budget = next(c for c in calls if c.split()[0] == BUDGET)
        self.assertTrue(budget.startswith(BUDGET + ' Dev test-me '))
        names = [c.split()[0] for c in calls]
        self.assertLess(names.index('deploy-aws.sh'), names.index(BUDGET))

    def test_a_failed_budget_does_not_stop_the_install(self):
        self._write(os.path.join(self.repo, 'scripts', BUDGET), STUB + 'exit 1\n')
        result, _, _ = self.run_install(SF_TARGET_ORG='test-me')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('run: scripts/create-spend-budget.sh Dev test-me', result.stderr)
        self.assertIn('Values for the Setup steps', result.stdout)

    def test_makes_the_salesforce_caller_after_the_aws_deploy_and_before_the_values(self):
        # Dec 4: Quick Install step 7a's IAM user and key are now made for you.
        result, calls, _ = self.run_install(SF_TARGET_ORG='test-me')
        self.assertEqual(result.returncode, 0, result.stderr)
        names = [c.split()[0] for c in calls]
        self.assertTrue(calls[names.index(CALLER)].startswith(CALLER + ' Dev '))
        self.assertLess(names.index('deploy-aws.sh'), names.index(CALLER))

    def test_a_failed_caller_does_not_stop_the_install(self):
        self._write(os.path.join(self.repo, 'scripts', CALLER), STUB + 'exit 1\n')
        result, _, _ = self.run_install(SF_TARGET_ORG='test-me')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('run: scripts/create-salesforce-caller.sh Dev', result.stderr)

    def test_defaults_to_the_quick_install_names(self):
        # Dec 4: `scripts/install.sh Dev` alone, with nothing typed in front.
        result, calls, state = self.run_install()
        self.assertEqual(result.returncode, 0, result.stderr)
        for call in calls:
            if call.split()[0] in CHAINED:
                self.assertIn('org=test-cloud-agentic-iot', call)
                self.assertIn('reader=cloud-agentic-iot-data-cloud-reader', call)
        self.assertEqual(state['iam_users'], ['cloud-agentic-iot-data-cloud-reader'])

    def test_the_names_can_still_be_overridden_or_the_reader_left_out(self):
        _, calls, state = self.run_install(SF_TARGET_ORG='other-org', DATA_CLOUD_READER_USER='')
        deploy = next(c for c in calls if c.startswith('deploy-aws.sh'))
        self.assertIn('org=other-org', deploy)
        self.assertIn('reader= ', deploy)
        self.assertEqual(state['iam_users'], [])
        self.assertFalse(any(c.startswith('aws iam') for c in calls))


if __name__ == '__main__':
    unittest.main()
