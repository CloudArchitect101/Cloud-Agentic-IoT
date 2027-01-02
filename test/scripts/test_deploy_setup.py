"""
Tests for the scripts that set an environment up and guard its deploys:
scripts/seed-ssm.sh, scripts/bootstrap-aws.sh, scripts/deploy-salesforce.sh's
org pairing and scripts/deploy-aws.sh's guards, alarm topic and log retention.

Each test copies the files Git tracks (or would track) under scripts/,
config/, infra/, lambda/ and knowledge/, plus one Salesforce file, into a fresh git
repository, so nothing is written into this checkout and no ignored file (a
key, a .secrets file) is ever copied. It runs the real scripts there against
fakes on PATH: an `aws` that keeps SSM parameters and stacks in a JSON file and
logs every call, an `sf` that knows one org, a `gh` that knows one repository,
and `npm` and `zip` that only pretend to package a function. A call a fake was
not prepared for fails the run.

Run with: python3 -m unittest discover -s test/scripts
"""

import base64
import json
import os
import shutil
import subprocess
import tempfile
import textwrap
import unittest

REPO = os.path.abspath(os.path.join(os.path.dirname(__file__), '..', '..'))
# Documentation account IDs: no real account appears here.
ACCOUNT = '111122223333'
REGION = 'ca-central-1'
ORG_ID = '00D000000000001EAA'
OTHER_ORG_ID = '00D000000000002EAA'
PEM = '-----BEGIN PRIVATE KEY-----\nnot-a-real-key\n-----END PRIVATE KEY-----\n'
SF = '/cloud-agentic-iot/salesforce'
LABEL = '/cloud-agentic-iot/environment'
TOPIC = f'arn:aws:sns:{REGION}:{ACCOUNT}:cloud-agentic-iot-alarms'
OTA_BUCKET = 'cloud-agentic-iot-ota-dev-firmwarebucket-abc123'
OTA_ROLE = 'arn:aws:iam::111122223333:role/cloud-agentic-iot-ota-Dev-OtaPresignRole-XYZ'

FAKE_AWS = textwrap.dedent(r'''
    #!/usr/bin/env python3
    import json, os, re, sys

    state_dir = os.environ['FAKE_AWS_STATE']
    path = os.path.join(state_dir, 'state.json')
    with open(path) as f:
        state = json.load(f)

    def save():
        with open(path, 'w') as f:
            json.dump(state, f)

    # Every option keeps all the words after it, so --parameter-overrides A=1 B=2
    # reads as a list.
    args, positional, options = sys.argv[1:], [], {}
    i = 0
    while i < len(args):
        if args[i].startswith('--'):
            name, values = args[i][2:], []
            i += 1
            while i < len(args) and not args[i].startswith('--'):
                values.append(args[i])
                i += 1
            options[name] = values
        else:
            positional.append(args[i])
            i += 1
    one = lambda name: (options.get(name) or [None])[0]

    def value_of(text):
        if text.startswith('file://'):
            with open(text[len('file://'):]) as f:
                return f.read()
        return text

    call = ' '.join(positional[:2])
    entry = {'call': call, 'options': options}
    if call == 'ssm put-parameter':
        entry['raw_value'] = one('value')
    with open(os.path.join(state_dir, 'calls.jsonl'), 'a') as f:
        f.write(json.dumps(entry) + '\n')

    def fail(message, code=254):
        sys.stderr.write(message + '\n')
        sys.exit(code)

    params = state.setdefault('params', {})
    if call == 'sts get-caller-identity':
        print(f"{state['account']}\tarn:aws:sts::{state['account']}:assumed-role/Operator/someone")
    elif call == 'configure get':
        print(state['region'])
    elif call == 'ssm get-parameter':
        if state.get('scp_denies'):
            fail(f"An error occurred (AccessDeniedException) when calling the GetParameter operation: "
                 f"User: arn:aws:sts::{state['account']}:assumed-role/Operator/someone is not authorized to perform: "
                 f"ssm:GetParameter with an explicit deny in a service control policy")
        p = params.get(one('name'))
        if p is None:
            fail('An error occurred (ParameterNotFound) when calling the GetParameter operation')
        print(p['name'] if one('query') == 'Parameter.Name' else p['value'])
    elif call == 'ssm put-parameter':
        name = one('name')
        if name in params and 'overwrite' not in options:
            fail('An error occurred (ParameterAlreadyExists) when calling the PutParameter operation')
        if name in params and params[name]['type'] != one('type'):
            fail('An error occurred (HierarchyTypeMismatchException) when calling the PutParameter operation')
        params[name] = {'name': name, 'type': one('type'), 'value': value_of(one('value'))}
        save()
    elif call == 'ssm describe-parameters':
        name = re.search(r'Values=(.+)$', one('parameter-filters')).group(1)
        print(params[name]['type'] if name in params else 'None')
    elif call == 'ssm delete-parameter':
        params.pop(one('name'))
        save()
    elif call == 'cloudformation validate-template':
        pass
    elif call == 'cloudformation describe-stacks':
        stack = state.setdefault('stacks', {}).get(one('stack-name'))
        if stack is None:
            fail('An error occurred (ValidationError): Stack with id %s does not exist' % one('stack-name'))
        if one('query'):
            key = re.search(r"OutputKey=='([^']+)'", one('query')).group(1)
            print(stack.get(key, 'None'))
    elif call == 'cloudformation deploy':
        name = one('stack-name')
        state.setdefault('stacks', {}).setdefault(name, dict(state.get('outputs', {}).get(name, {})))
        save()
    elif call == 'iam list-open-id-connect-providers':
        print(state.get('oidc_provider', ''))
    elif call == 'lambda get-function':
        if positional and one('function-name') not in state.get('functions', []):
            fail('An error occurred (ResourceNotFoundException): Function not found')
    elif call in ('lambda wait', 'lambda update-function-code', 'logs put-retention-policy'):
        pass
    elif call == 'lambda invoke':
        # scripts/index-sops.sh: the payload is a file, the answer goes to the
        # last argument. state['invoke_answer'] says what the function answers.
        payload = one('payload')
        with open(payload[len('fileb://'):]) as f:
            entry_payload = json.load(f)
        with open(os.path.join(state_dir, 'invoked.jsonl'), 'a') as f:
            f.write(json.dumps({'function': one('function-name'), 'payload': entry_payload}) + '\n')
        with open(sys.argv[-1], 'w') as f:
            json.dump(state.get('invoke_answer', {'ok': True, 'unchanged': False, 'documents': 7, 'chunks': 24}), f)
        status = {'StatusCode': 200, 'ExecutedVersion': '$LATEST'}
        if state.get('invoke_error'):
            status['FunctionError'] = 'Unhandled'
        print(json.dumps(status))
    elif call == 'bedrock get-foundation-model-availability':
        # What AWS says about the SOP embedding model: a new account is often
        # NOT_AUTHORIZED. Unset, the CLI says nothing (no permission).
        if 'bedrock_auth' not in state:
            fail('fake aws: no Bedrock answer prepared', 2)
        print(state['bedrock_auth'])
    elif call == 'budgets describe-budget':
        if one('budget-name') not in state.get('budgets', []):
            fail('An error occurred (NotFoundException) when calling the DescribeBudget operation')
        print(json.dumps({'Budget': {'BudgetName': one('budget-name')}}))
    elif call == 'logs create-log-group':
        groups = state.setdefault('log_groups', [])
        if one('log-group-name') in groups:
            fail('An error occurred (ResourceAlreadyExistsException) when calling the CreateLogGroup operation')
        groups.append(one('log-group-name'))
        save()
    else:
        fail('fake aws: no answer prepared for: ' + ' '.join(sys.argv[1:]), 2)
''').lstrip()

FAKE_SF = textwrap.dedent(r'''
    #!/usr/bin/env python3
    import json, os, sys

    state_dir = os.environ['FAKE_AWS_STATE']
    with open(os.path.join(state_dir, 'state.json')) as f:
        org = json.load(f)['org']
    with open(os.path.join(state_dir, 'sf.jsonl'), 'a') as f:
        f.write(json.dumps(sys.argv[1:]) + '\n')
    args = sys.argv[1:]
    if args[:2] == ['org', 'display']:
        print(json.dumps({'status': 0, 'result': {'username': org['username'], 'id': org['id']}}))
    elif args[:3] == ['project', 'deploy', 'start']:
        if '--manifest' in args:
            with open(args[args.index('--manifest') + 1]) as f, open(os.path.join(state_dir, 'deployed.xml'), 'w') as out:
                out.write(f.read())
        if '--metadata-dir' in args:
            d = args[args.index('--metadata-dir') + 1]
            with open(os.path.join(d, 'settings', 'Deployment.settings')) as f, open(os.path.join(state_dir, 'settings.xml'), 'w') as out:
                out.write(f.read())
            if os.path.exists(os.path.join(state_dir, 'settings-refused')):
                sys.exit(1)
        if '--async' in args:
            print(json.dumps({'status': 0, 'result': {'id': '0AfDEPLOY', 'status': 'Queued'}}))
        else:
            print('Deployed.')
    elif args[:3] == ['project', 'deploy', 'validate']:
        print(json.dumps({'status': 0, 'result': {'id': '0AfVALIDATION'}}))
    elif args[:3] == ['project', 'deploy', 'resume']:
        # 'resume-drops' holds how many waits lose the connection (Dec 7:
        # "Metadata API request failed: fetch failed" while the deploy ran on).
        drops = os.path.join(state_dir, 'resume-drops')
        left = int(open(drops).read()) if os.path.exists(drops) else 0
        if left > 0:
            with open(drops, 'w') as f:
                f.write(str(left - 1))
            sys.stderr.write('Error (MetadataTransferError): Metadata API request failed: fetch failed\n')
            sys.exit(1)
        if os.path.exists(os.path.join(state_dir, 'deploy-fails')):
            sys.stderr.write('Component Failures [1]\n')
            sys.exit(1)
        print('Done.')
    elif args[:3] == ['project', 'deploy', 'report']:
        report = os.path.join(state_dir, 'report-status')
        status = open(report).read().strip() if os.path.exists(report) else 'InProgress'
        print(json.dumps({'status': 0, 'result': {'id': args[args.index('--job-id') + 1], 'status': status}}))
    elif args[:3] == ['project', 'deploy', 'quick']:
        print('Done.')
    elif args[:2] == ['data', 'query'] and 'FROM BotDefinition' in args[args.index('--query') + 1]:
        size = 1 if os.path.exists(os.path.join(state_dir, 'agent-exists')) else 0
        print(json.dumps({'status': 0, 'result': {'totalSize': size, 'records': []}}))
    elif args[:2] == ['data', 'query']:
        size = 1 if os.path.exists(os.path.join(state_dir, 'callers-exist')) else 0
        print(json.dumps({'status': 0, 'result': {'totalSize': size, 'records': []}}))
    elif args[:2] == ['apex', 'run'] and '--file' not in args:
        # The Data Cloud probe: one line of Apex on stdin.
        if os.path.exists(os.path.join(state_dir, 'no-data-cloud')):
            # The CLI's real answer on a scratch org, Dec 28.
            assert 'ConnectApi.CdpQuery.queryAnsiSql' in sys.stdin.read()
            print(json.dumps({'status': 1, 'name': 'executeCompileFailure', 'message':
                              'Compilation failed at Line 1 column 31 with the error:\n\nType is not visible: ConnectApi.CdpQuery'}))
            sys.exit(1)
        print(json.dumps({'status': 0, 'result': {'success': True, 'compiled': True, 'compileProblem': ''}}))
    elif args[:2] == ['apex', 'run']:
        with open(args[args.index('--file') + 1]) as f, open(os.path.join(state_dir, 'apex.txt'), 'w') as out:
            out.write(f.read())
        print('Compiled successfully.')
    elif args[:3] == ['project', 'generate', 'manifest']:
        out = args[args.index('--output-dir') + 1]
        source = args[args.index('--source-dir') + 1]
        sets = sorted(n[:-len('.permissionset-meta.xml')] for _, _, files in os.walk(source) for n in files
                      if n.endswith('.permissionset-meta.xml'))
        with open(os.path.join(out, 'package.xml'), 'w') as f:
            f.write('<Package>\n')
            if sets:
                f.write('    <types>\n' + ''.join(f'        <members>{n}</members>\n' for n in sets)
                        + '        <name>PermissionSet</name>\n    </types>\n')
            f.write('    <types>\n        <members>DataCloudConnectQuerier</members>\n        <members>DeviceApi</members>\n'
                    '        <name>ApexClass</name>\n    </types>\n')
            f.write('</Package>\n')
    else:
        sys.stderr.write('fake sf: no answer prepared for: ' + ' '.join(args) + '\n')
        sys.exit(2)
''').lstrip()

FAKE_GH = textwrap.dedent(r'''
    #!/usr/bin/env python3
    import json, os, sys

    state_dir = os.environ['FAKE_AWS_STATE']
    with open(os.path.join(state_dir, 'gh.jsonl'), 'a') as f:
        f.write(json.dumps(sys.argv[1:]) + '\n')
    if sys.argv[1:2] == ['api'] and sys.argv[2].startswith('repos/'):
        print('ExampleOwner/cloud-agentic-iot 1001 2002')
    else:
        sys.stderr.write('fake gh: no answer prepared\n')
        sys.exit(2)
''').lstrip()

FAKE_NPM = '#!/bin/sh\nexit 0\n'
# zip -qr <archive> . : writes a file where the archive goes.
FAKE_ZIP = '#!/bin/sh\necho zip > "$2"\n'


class SetupFixture(unittest.TestCase):

    def setUp(self):
        self.tmp = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, self.tmp)
        self.repo = os.path.join(self.tmp, 'repo')
        listed = subprocess.run(['git', '-C', REPO, 'ls-files', '-z', '--cached', '--others', '--exclude-standard',
                                 '--', 'scripts', 'config', 'infra', 'lambda', 'knowledge'],
                                capture_output=True, check=True).stdout.decode().split('\0')
        listed.append('sfdx-project.json')
        for name in filter(None, listed):
            source = os.path.join(REPO, name)
            if os.path.isfile(source) and '/node_modules/' not in name:
                os.makedirs(os.path.dirname(os.path.join(self.repo, name)) or self.repo, exist_ok=True)
                shutil.copy2(source, os.path.join(self.repo, name))
        # deploy-salesforce.sh deploys nothing from an empty force-app.
        self.write('force-app/main/default/labels/CustomLabels.labels-meta.xml', '<CustomLabels/>\n')
        self.git = ['git', '-C', self.repo, '-c', 'user.name=Test', '-c', 'user.email=test@example.com',
                    '-c', 'commit.gpgsign=false', '-c', 'core.hooksPath=/dev/null']
        subprocess.run(['git', 'init', '-q', self.repo], check=True)
        subprocess.run(self.git + ['add', '-A'], check=True)
        subprocess.run(self.git + ['commit', '-q', '--no-verify', '-m', 'snapshot'], check=True)
        self.head = subprocess.run(self.git + ['rev-parse', 'HEAD'], capture_output=True, text=True,
                                   check=True).stdout.strip()

        self.bin = os.path.join(self.tmp, 'bin')
        self.state_dir = os.path.join(self.tmp, 'aws')
        os.makedirs(self.bin)
        os.makedirs(self.state_dir)
        for name, body in (('aws', FAKE_AWS), ('sf', FAKE_SF), ('gh', FAKE_GH), ('npm', FAKE_NPM), ('zip', FAKE_ZIP)):
            path = os.path.join(self.bin, name)
            with open(path, 'w') as f:
                f.write(body)
            os.chmod(path, 0o755)
        self.state = {'account': ACCOUNT, 'region': REGION, 'params': {},
                      'org': {'username': 'deploy@iot-dev.example.com', 'id': ORG_ID}}

    def write(self, name, text):
        path = os.path.join(self.repo, name)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, 'w') as f:
            f.write(text)

    def param(self, name, value, kind='String'):
        self.state['params'][name] = {'name': name, 'type': kind, 'value': value}

    def run_script(self, script, *args, ci=False, **env_vars):
        with open(os.path.join(self.state_dir, 'state.json'), 'w') as f:
            json.dump(self.state, f)
        env = {k: v for k, v in os.environ.items()
               if k not in ('GITHUB_ACTIONS', 'AWS_PROFILE', 'ALLOW_DIRTY', 'ALLOW_LOCAL_PROD', 'ALLOW_UNPAIRED_ORG',
                            'SF_TARGET_ORG', 'ALARM_EMAIL', 'GITHUB_REPO', 'GITHUB_OIDC', 'BUDGET_USD', 'BUDGET_EMAIL')
               and not k.startswith(('SF_INTEGRATION_', 'SF_LOGIN_URL', 'SLACK_', 'DATA_CLOUD_'))}
        env.update(PATH=self.bin + os.pathsep + os.environ['PATH'], AWS_REGION=REGION, FAKE_AWS_STATE=self.state_dir)
        if ci:
            env['GITHUB_ACTIONS'] = 'true'
        env.update(env_vars)
        result = subprocess.run([os.path.join(self.repo, 'scripts', script), *args], cwd=self.repo, env=env,
                                stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=120)
        with open(os.path.join(self.state_dir, 'state.json')) as f:
            self.after = json.load(f)
        return result.returncode, result.stdout + result.stderr

    def lines(self, name):
        path = os.path.join(self.state_dir, name)
        if not os.path.exists(path):
            return []
        with open(path) as f:
            return [json.loads(line) for line in f]

    def calls(self, name=None):
        return [c for c in self.lines('calls.jsonl') if name is None or c['call'] == name]

    def puts(self):
        return [c['options']['name'][0] for c in self.calls('ssm put-parameter')]

    def value(self, name):
        return self.after['params'][name]['value']


class SeedSsm(SetupFixture):

    def test_a_brand_new_environment_gets_placeholders_so_everything_can_deploy(self):
        code, out = self.run_script('seed-ssm.sh', 'Dev', ci=True)
        self.assertEqual(code, 0, out)
        self.assertEqual(self.value(LABEL), 'Dev')
        for name in ('consumer-key', 'username', 'jwt-private-key'):
            self.assertEqual(self.value(f'{SF}/{name}'), 'placeholder', name)
        self.assertEqual(self.after['params'][f'{SF}/jwt-private-key']['type'], 'SecureString')
        self.assertEqual(self.value(f'{SF}/login-url'), 'https://login.salesforce.com')
        self.assertNotIn('/cloud-agentic-iot/slack/signing-secret', self.after['params'])
        self.assertIn('placeholder', out)

    def test_the_account_label_is_checked_before_anything_is_written(self):
        self.param(LABEL, 'Prod')
        code, out = self.run_script('seed-ssm.sh', 'Dev', ci=True, SF_INTEGRATION_USERNAME='integration@x')
        self.assertNotEqual(code, 0)
        self.assertIn('labelled Prod, not Dev', out)
        self.assertEqual(self.puts(), [])

    def test_the_first_write_into_a_fresh_account_is_its_label(self):
        code, out = self.run_script('seed-ssm.sh', 'Dev', ci=True)
        self.assertEqual(code, 0, out)
        self.assertEqual(self.puts()[0], LABEL)

    def test_real_values_are_written_and_never_pass_through_the_command_line(self):
        code, out = self.run_script(
            'seed-ssm.sh', 'Dev', ci=True,
            SF_INTEGRATION_CONSUMER_KEY='consumer-key-value', SF_INTEGRATION_USERNAME='integration@iot-dev.example.com',
            SF_INTEGRATION_JWT_KEY=base64.b64encode(PEM.encode()).decode(), SLACK_SIGNING_SECRET='slack-value',
            SF_LOGIN_URL='https://example.my.salesforce.com')
        self.assertEqual(code, 0, out)
        self.assertEqual(self.value(f'{SF}/consumer-key'), 'consumer-key-value')
        self.assertEqual(self.value(f'{SF}/username'), 'integration@iot-dev.example.com')
        self.assertEqual(self.value(f'{SF}/login-url'), 'https://example.my.salesforce.com')
        self.assertEqual(self.value(f'{SF}/jwt-private-key'), PEM)
        self.assertEqual(self.value('/cloud-agentic-iot/slack/signing-secret'), 'slack-value')
        for call in self.calls('ssm put-parameter'):
            if call['options']['name'][0] != LABEL:
                self.assertTrue(call['raw_value'].startswith('file://'), call)
        for secret in ('consumer-key-value', 'slack-value', 'not-a-real-key'):
            self.assertNotIn(secret, out)
        self.assertNotIn('placeholder', out)

    def test_a_key_file_works_as_well_as_the_base64_secret(self):
        self.write('integration.pem', PEM)
        code, out = self.run_script('seed-ssm.sh', 'Dev', SF_INTEGRATION_JWT_KEY_FILE='integration.pem')
        self.assertEqual(code, 0, out)
        self.assertEqual(self.value(f'{SF}/jwt-private-key'), PEM)

    def test_values_already_in_ssm_are_never_replaced_by_placeholders(self):
        self.param(LABEL, 'Dev')
        self.param(f'{SF}/consumer-key', 'real-key')
        self.param(f'{SF}/username', 'integration@x')
        self.param(f'{SF}/login-url', 'https://example.my.salesforce.com')
        self.param(f'{SF}/jwt-private-key', PEM, 'SecureString')
        code, out = self.run_script('seed-ssm.sh', 'Dev', ci=True)
        self.assertEqual(code, 0, out)
        self.assertEqual(self.puts(), [])
        self.assertEqual(self.value(f'{SF}/consumer-key'), 'real-key')
        self.assertEqual(self.value(f'{SF}/login-url'), 'https://example.my.salesforce.com')

    def test_a_parameter_whose_type_changed_is_replaced_once(self):
        self.param(LABEL, 'Dev')
        self.param(f'{SF}/jwt-private-key', 'old', 'String')
        code, out = self.run_script('seed-ssm.sh', 'Dev', ci=True,
                                    SF_INTEGRATION_JWT_KEY=base64.b64encode(PEM.encode()).decode())
        self.assertEqual(code, 0, out)
        self.assertEqual([c['options']['name'][0] for c in self.calls('ssm delete-parameter')], [f'{SF}/jwt-private-key'])
        self.assertEqual(self.after['params'][f'{SF}/jwt-private-key']['type'], 'SecureString')

    def test_a_key_that_is_not_a_private_key_is_refused(self):
        code, out = self.run_script('seed-ssm.sh', 'Dev', ci=True,
                                    SF_INTEGRATION_JWT_KEY=base64.b64encode(b'a certificate').decode())
        self.assertNotEqual(code, 0)
        self.assertIn('not a PEM private key', out)
        self.assertNotIn(f'{SF}/jwt-private-key', self.after['params'])

    def test_prod_is_seeded_by_the_pipeline_not_a_laptop(self):
        code, out = self.run_script('seed-ssm.sh', 'Prod')
        self.assertNotEqual(code, 0)
        self.assertIn('ALLOW_LOCAL_PROD=yes', out)
        self.assertEqual(self.calls(), [])


class DeploySalesforceGuards(SetupFixture):

    def setUp(self):
        super().setUp()
        self.param(LABEL, 'Dev')

    def deploys(self):
        # force-app's deploys; the Deployment setting goes on its own, before them.
        return [args for args in self.lines('sf.jsonl') if args[:2] == ['project', 'deploy'] and '--metadata-dir' not in args]

    def settings_deploys(self):
        return [args for args in self.lines('sf.jsonl') if args[:3] == ['project', 'deploy', 'start'] and '--metadata-dir' in args]

    # Dec 4: a second install failed: "This schedulable class has jobs pending
    # or in progress" for every class the nightly Business Value snapshot uses.
    def test_every_deploy_first_allows_deploys_while_apex_jobs_are_scheduled(self):
        code, out = self.run_script('deploy-salesforce.sh', 'Dev', SF_TARGET_ORG='test-org')
        self.assertEqual(code, 0, out)
        sf = [a for a in self.lines('sf.jsonl') if a[:2] == ['project', 'deploy']]
        self.assertIn('--metadata-dir', sf[0], 'the setting goes first, on its own')
        self.assertEqual(len(self.settings_deploys()), 1)
        with open(os.path.join(self.state_dir, 'settings.xml')) as f:
            self.assertIn('<doesSkipAsyncApexValidation>true</doesSkipAsyncApexValidation>', f.read())

    def test_a_refused_setting_names_the_setup_switch_and_the_deploy_goes_on(self):
        open(os.path.join(self.state_dir, 'settings-refused'), 'w').close()
        code, out = self.run_script('deploy-salesforce.sh', 'Dev', SF_TARGET_ORG='test-org')
        self.assertEqual(code, 0, out)
        self.assertIn('Deployment Settings', out)
        self.assertEqual([d[2] for d in self.deploys()], ['start', 'resume'])

    def test_a_dry_run_leaves_the_setting_alone(self):
        code, out = self.run_script('deploy-salesforce.sh', 'Dev', '--dry-run', SF_TARGET_ORG='test-org')
        self.assertEqual(code, 0, out)
        self.assertEqual(self.settings_deploys(), [])

    def test_the_first_deploy_pairs_the_org_with_the_account_and_records_the_commit(self):
        code, out = self.run_script('deploy-salesforce.sh', 'Dev', '--with-tests', SF_TARGET_ORG='test-org')
        self.assertEqual(code, 0, out)
        self.assertEqual(self.value(f'{SF}/org-id'), ORG_ID)
        self.assertEqual(self.value('/cloud-agentic-iot/deployed-commit/salesforce'), self.head)
        # Validate with tests, follow it, then quick-deploy that validation:
        # the Apex tests run once.
        self.assertEqual([d[2] for d in self.deploys()], ['validate', 'resume', 'quick'])
        validate, resume, quick = self.deploys()
        # By manifest, removing what left force-app/ afterwards.
        self.assertEqual(validate[validate.index('--post-destructive-changes') + 1],
                         'manifest/destructiveChangesPost.xml')
        self.assertEqual(validate[validate.index('--test-level') + 1], 'RunLocalTests')
        self.assertEqual(resume[resume.index('--job-id') + 1], '0AfVALIDATION')
        self.assertEqual(quick[quick.index('--job-id') + 1], '0AfVALIDATION')

    def test_portal_patients_and_the_portal_agent_get_the_aws_callers_set(self):
        open(os.path.join(self.state_dir, 'callers-exist'), 'w').close()
        code, out = self.run_script('deploy-salesforce.sh', 'Dev', SF_TARGET_ORG='test-org')
        self.assertEqual(code, 0, out)
        with open(os.path.join(self.state_dir, 'apex.txt')) as f:
            apex = f.read()
        self.assertIn("'Patient_Portal_User', 'Patient_Portal_Agent'", apex)
        self.assertIn('NOT IN (SELECT AssigneeId FROM PermissionSetAssignment WHERE PermissionSetId = :callers)', apex)

    AGENT_SET = ('<?xml version="1.0" encoding="UTF-8"?>\n<PermissionSet xmlns="http://soap.sforce.com/2006/04/metadata">\n'
                 '    <label>Patient Care Agent</label>\n    <agentAccesses>\n        <agentName>Patient_Care_Agent</agentName>\n'
                 '        <enabled>true</enabled>\n    </agentAccesses>\n</PermissionSet>\n')

    def with_agent_set(self):
        self.write('force-app/main/default/permissionsets/Patient_Care_Agent.permissionset-meta.xml', self.AGENT_SET)
        self.write('force-app/main/default/permissionsets/Device_Integration.permissionset-meta.xml',
                   '<PermissionSet><label>Device Integration</label></PermissionSet>\n')
        subprocess.run(self.git + ['add', '-A'], check=True)
        subprocess.run(self.git + ['commit', '-q', '--no-verify', '-m', 'agent set'], check=True)

    def deployed_manifest(self):
        with open(os.path.join(self.state_dir, 'deployed.xml')) as f:
            return f.read()

    def test_a_permission_set_that_opens_a_missing_agent_waits_for_the_publish(self):
        # Nov 30, empty org: "In field: botDefinition - no Bot named
        # Patient_Care_Agent found" failed the whole first deploy.
        self.with_agent_set()
        code, out = self.run_script('deploy-salesforce.sh', 'Dev', SF_TARGET_ORG='test-org')
        self.assertEqual(code, 0, out)
        manifest = self.deployed_manifest()
        self.assertIn('<members>Device_Integration</members>', manifest)
        self.assertNotIn('<members>Patient_Care_Agent</members>', manifest)
        self.assertIn('scripts/publish-agent.sh Dev Patient_Care_Agent', out)

    def test_an_org_without_the_agent_deploys_first_and_leaves_the_tests_to_the_publish(self):
        # Dec 28, scratch org: 38 of 343 tests failed in the validation, each assigning Patient_Care_Agent,
        # the set this deploy holds back.
        self.with_agent_set()
        code, out = self.run_script('deploy-salesforce.sh', 'Dev', '--with-tests', SF_TARGET_ORG='test-org')
        self.assertEqual(code, 0, out)
        self.assertIn('Apex tests run after the agent is published', out)
        self.assertNotIn('Skipping Apex tests (laptop deploy', out)
        kinds = [d[2] for d in self.deploys()]
        self.assertNotIn('validate', kinds)
        self.assertNotIn('quick', kinds)
        start = [d for d in self.deploys() if d[2] == 'start' and '--manifest' in d][0]
        self.assertEqual(start[start.index('--test-level') + 1], 'NoTestRun')

    def test_with_the_agent_there_the_tests_run_in_the_deploy_as_before(self):
        self.with_agent_set()
        open(os.path.join(self.state_dir, 'agent-exists'), 'w').close()
        code, out = self.run_script('deploy-salesforce.sh', 'Dev', '--with-tests', SF_TARGET_ORG='test-org')
        self.assertEqual(code, 0, out)
        self.assertEqual([d[2] for d in self.deploys() if '--metadata-dir' not in d], ['validate', 'resume', 'quick'])

    def test_once_the_agent_exists_its_permission_set_deploys_as_usual(self):
        self.with_agent_set()
        open(os.path.join(self.state_dir, 'agent-exists'), 'w').close()
        code, out = self.run_script('deploy-salesforce.sh', 'Dev', SF_TARGET_ORG='test-org')
        self.assertEqual(code, 0, out)
        self.assertIn('<members>Patient_Care_Agent</members>', self.deployed_manifest())
        self.assertNotIn('waits for agent', out)

    def test_without_the_aws_callers_set_no_portal_user_is_touched(self):
        code, out = self.run_script('deploy-salesforce.sh', 'Dev', SF_TARGET_ORG='test-org')
        self.assertEqual(code, 0, out)
        self.assertFalse([args for args in self.lines('sf.jsonl') if args[:2] == ['apex', 'run'] and '--file' in args])

    def test_an_org_without_data_cloud_is_deployed_without_the_one_class_that_needs_it(self):
        # Dec 28, scratch org: "Type is not visible: ConnectApi.CdpQuery" failed 7 components.
        open(os.path.join(self.state_dir, 'no-data-cloud'), 'w').close()
        code, out = self.run_script('deploy-salesforce.sh', 'Dev', SF_TARGET_ORG='test-org')
        self.assertEqual(code, 0, out)
        manifest = self.deployed_manifest()
        self.assertNotIn('DataCloudConnectQuerier', manifest)
        self.assertIn('<members>DeviceApi</members>', manifest)
        self.assertIn('has no Data Cloud', out)

    def test_an_org_with_data_cloud_keeps_the_class(self):
        code, out = self.run_script('deploy-salesforce.sh', 'Dev', SF_TARGET_ORG='test-org')
        self.assertEqual(code, 0, out)
        self.assertIn('<members>DataCloudConnectQuerier</members>', self.deployed_manifest())
        self.assertNotIn('has no Data Cloud', out)

    def test_an_org_paired_with_another_account_is_refused_before_anything_deploys(self):
        self.param(f'{SF}/org-id', OTHER_ORG_ID)
        code, out = self.run_script('deploy-salesforce.sh', 'Dev', SF_TARGET_ORG='test-org')
        self.assertNotEqual(code, 0)
        self.assertIn('not the org paired with AWS account', out)
        self.assertEqual(self.deploys(), [])

    def test_a_region_the_account_denies_is_named_before_anything_deploys(self):
        # Nov 19: a profile in us-east-1 for an AWS project that allows only
        # us-east-2 hit an explicit SCP deny on the account label.
        self.state['scp_denies'] = True
        code, out = self.run_script('deploy-salesforce.sh', 'Dev', SF_TARGET_ORG='test-org')
        self.assertNotEqual(code, 0)
        self.assertIn(f'an organization policy denies it in {REGION}', out)
        self.assertIn('AWS_PROFILE', out)
        self.assertEqual(self.deploys(), [])

    def test_uncommitted_changes_are_refused_on_a_laptop(self):
        self.write('force-app/main/default/labels/CustomLabels.labels-meta.xml', '<CustomLabels>changed</CustomLabels>\n')
        code, out = self.run_script('deploy-salesforce.sh', 'Dev', SF_TARGET_ORG='test-org')
        self.assertNotEqual(code, 0)
        self.assertIn('ALLOW_DIRTY=yes', out)
        self.assertEqual(self.deploys(), [])
        self.assertEqual(self.calls(), [])

    def test_allow_dirty_deploys_and_says_so_in_the_recorded_commit(self):
        self.write('force-app/main/default/labels/CustomLabels.labels-meta.xml', '<CustomLabels>changed</CustomLabels>\n')
        code, out = self.run_script('deploy-salesforce.sh', 'Dev', SF_TARGET_ORG='test-org', ALLOW_DIRTY='yes')
        self.assertEqual(code, 0, out)
        self.assertEqual(self.value('/cloud-agentic-iot/deployed-commit/salesforce'), f'{self.head}-dirty')

    def test_the_pipeline_deploys_its_checkout_as_it_is(self):
        self.write('scripts/untracked-note.txt', 'made by a step\n')
        code, out = self.run_script('deploy-salesforce.sh', 'Dev', ci=True, SF_TARGET_ORG='target-org')
        self.assertEqual(code, 0, out)
        self.assertEqual(self.value('/cloud-agentic-iot/deployed-commit/salesforce'), self.head)

    def test_a_dry_run_checks_the_pairing_but_writes_nothing(self):
        code, out = self.run_script('deploy-salesforce.sh', 'Dev', '--dry-run', '--with-tests', SF_TARGET_ORG='test-org')
        self.assertEqual(code, 0, out)
        self.assertEqual(self.puts(), [])
        self.assertEqual([d[2] for d in self.deploys()], ['validate', 'resume'])

    def test_a_laptop_deploy_to_dev_skips_apex_tests_in_one_deploy(self):
        code, out = self.run_script('deploy-salesforce.sh', 'Dev', SF_TARGET_ORG='test-org')
        self.assertEqual(code, 0, out)
        self.assertIn('Skipping Apex tests', out)
        start, resume = self.deploys()
        self.assertEqual([start[2], resume[2]], ['start', 'resume'])
        self.assertIn('--async', start)
        self.assertEqual(resume[resume.index('--job-id') + 1], '0AfDEPLOY')
        self.assertEqual(start[start.index('--test-level') + 1], 'NoTestRun')
        self.assertEqual(start[start.index('--post-destructive-changes') + 1], 'manifest/destructiveChangesPost.xml')
        self.assertEqual(self.value('/cloud-agentic-iot/deployed-commit/salesforce'), self.head)

    # Dec 7, new org: the CLI stopped at 325/334 components with "Metadata API
    # request failed: fetch failed", Status In Progress. The deploy ran on.
    def drop_waits(self, count, status):
        with open(os.path.join(self.state_dir, 'resume-drops'), 'w') as f:
            f.write(str(count))
        with open(os.path.join(self.state_dir, 'report-status'), 'w') as f:
            f.write(status)

    def test_a_lost_connection_waits_again_while_the_deploy_runs_on(self):
        self.drop_waits(1, 'InProgress')
        code, out = self.run_script('deploy-salesforce.sh', 'Dev', SF_TARGET_ORG='test-org', FOLLOW_DEPLOY_PAUSE='0')
        self.assertEqual(code, 0, out)
        self.assertIn('Lost track of deploy 0AfDEPLOY', out)
        self.assertEqual([d[2] for d in self.deploys()], ['start', 'resume', 'report', 'resume'])
        self.assertEqual(self.value('/cloud-agentic-iot/deployed-commit/salesforce'), self.head)

    def test_a_lost_connection_after_the_deploy_succeeded_carries_on(self):
        self.drop_waits(1, 'Succeeded')
        code, out = self.run_script('deploy-salesforce.sh', 'Dev', SF_TARGET_ORG='test-org', FOLLOW_DEPLOY_PAUSE='0')
        self.assertEqual(code, 0, out)
        self.assertEqual([d[2] for d in self.deploys()], ['start', 'resume', 'report'])

    def test_a_failed_deploy_stops_and_records_nothing(self):
        self.drop_waits(0, 'Failed')
        open(os.path.join(self.state_dir, 'deploy-fails'), 'w').close()
        code, out = self.run_script('deploy-salesforce.sh', 'Dev', SF_TARGET_ORG='test-org', FOLLOW_DEPLOY_PAUSE='0')
        self.assertNotEqual(code, 0)
        self.assertIn('ended Failed', out)
        self.assertNotIn('/cloud-agentic-iot/deployed-commit/salesforce', self.puts())

    def test_a_connection_that_keeps_dropping_names_the_report_command(self):
        self.drop_waits(5, 'InProgress')
        code, out = self.run_script('deploy-salesforce.sh', 'Dev', SF_TARGET_ORG='test-org', FOLLOW_DEPLOY_PAUSE='0')
        self.assertNotEqual(code, 0)
        self.assertIn('sf project deploy report --job-id 0AfDEPLOY --target-org test-org', out)
        self.assertEqual([d[2] for d in self.deploys()].count('resume'), 3)

    def test_a_laptop_dry_run_without_tests_validates_only(self):
        code, out = self.run_script('deploy-salesforce.sh', 'Dev', '--dry-run', SF_TARGET_ORG='test-org')
        self.assertEqual(code, 0, out)
        self.assertEqual(self.puts(), [])
        (validate,) = self.deploys()
        self.assertEqual(validate[2], 'validate')
        self.assertEqual(validate[validate.index('--test-level') + 1], 'NoTestRun')

    def test_run_tests_yes_runs_them_like_with_tests(self):
        code, out = self.run_script('deploy-salesforce.sh', 'Dev', SF_TARGET_ORG='test-org', RUN_TESTS='yes')
        self.assertEqual(code, 0, out)
        self.assertEqual([d[2] for d in self.deploys()], ['validate', 'resume', 'quick'])

    def test_the_pipeline_always_runs_apex_tests(self):
        code, out = self.run_script('deploy-salesforce.sh', 'Dev', ci=True, SF_TARGET_ORG='target-org')
        self.assertEqual(code, 0, out)
        self.assertEqual([d[2] for d in self.deploys()], ['validate', 'resume', 'quick'])
        validate = self.deploys()[0]
        self.assertEqual(validate[validate.index('--test-level') + 1], 'RunLocalTests')

    def test_an_unknown_option_is_refused_before_anything_deploys(self):
        code, out = self.run_script('deploy-salesforce.sh', 'Dev', '--skip-tests', SF_TARGET_ORG='test-org')
        self.assertNotEqual(code, 0)
        self.assertIn('Unknown option', out)
        self.assertEqual(self.deploys(), [])

    def test_an_org_with_no_aws_side_can_skip_the_pairing(self):
        code, out = self.run_script('deploy-salesforce.sh', 'Dev', SF_TARGET_ORG='scratch', ALLOW_UNPAIRED_ORG='yes')
        self.assertEqual(code, 0, out)
        self.assertEqual(self.calls(), [])
        self.assertIn('ALLOW_UNPAIRED_ORG=yes', out)


class DeployAws(SetupFixture):

    def setUp(self):
        super().setUp()
        self.param(LABEL, 'Dev')
        # What scripts/seed-ssm.sh leaves in a seeded account.
        for name in ('consumer-key', 'username', 'login-url'):
            self.param(f'{SF}/{name}', 'value')
        self.param(f'{SF}/jwt-private-key', PEM, 'SecureString')
        with open(os.path.join(self.repo, 'config', 'Dev.json')) as f:
            self.retention = json.load(f)['lambdaLogRetentionDays']
        declared = subprocess.run(['grep', '-rhoE', 'FunctionName: cloud-agentic-iot-[a-z-]+', '--include=cloudformation.yaml',
                                   self.repo], capture_output=True, text=True, check=True).stdout.split()
        self.functions = sorted({word for word in declared if word.startswith('cloud-agentic-iot-')})
        self.state['functions'] = self.functions
        self.state['outputs'] = {
            'cloud-agentic-iot-alarms-Dev': {'AlarmTopicArn': TOPIC},
            'cloud-agentic-iot-ota-Dev': {'FirmwareBucketName': OTA_BUCKET, 'OtaPresignRoleArn': OTA_ROLE},
        }
        self.state['log_groups'] = ['/aws/lambda/cloud-agentic-iot-patient-vitals']

    def overrides(self, stack):
        for call in self.calls('cloudformation deploy'):
            if call['options']['stack-name'] == [stack]:
                return call['options'].get('parameter-overrides', [])
        self.fail(f'{stack} was not deployed')

    def test_the_alarms_stack_deploys_first_and_every_stack_with_alarms_gets_its_topic(self):
        code, out = self.run_script('deploy-aws.sh', 'Dev', ALARM_EMAIL='oncall@example.com')
        self.assertEqual(code, 0, out)
        stacks = [c['options']['stack-name'][0] for c in self.calls('cloudformation deploy')]
        self.assertEqual(stacks[0], 'cloud-agentic-iot-alarms-Dev')
        self.assertIn('AlarmEmail=oncall@example.com', self.overrides('cloud-agentic-iot-alarms-Dev'))
        for stack in ('cloud-agentic-iot-patient-vitals-Dev', 'cloud-agentic-iot-streaming-Dev',
                      'cloud-agentic-iot-queue-relay-Dev'):
            self.assertIn(f'AlarmTopicArn={TOPIC}', self.overrides(stack), stack)
        # A stack that declares no AlarmTopicArn is not given one.
        self.assertNotIn(f'AlarmTopicArn={TOPIC}', self.overrides('cloud-agentic-iot-ota-Dev'))

    def test_the_silent_device_check_is_a_stack_of_its_own_sized_by_its_own_section(self):
        code, out = self.run_script('deploy-aws.sh', 'Dev')
        self.assertEqual(code, 0, out)
        silence = self.overrides('cloud-agentic-iot-device-silence-Dev')
        with open(os.path.join(self.repo, 'config', 'Dev.json')) as f:
            stacks = json.load(f)['stacks']
        for key, value in stacks['device-silence'].items():
            self.assertIn(f'{key}={value}', silence)
        self.assertIn(f'AlarmTopicArn={TOPIC}', silence)
        self.assertIn(f"SilentDeviceMinutes={stacks['device-silence']['SilentDeviceMinutes']}",
                      self.overrides('cloud-agentic-iot-patient-vitals-Dev'))

    def test_a_template_too_large_for_a_request_stops_the_deploy_before_anything_changes(self):
        with open(os.path.join(self.repo, 'lambda', 'streaming', 'cloudformation.yaml'), 'a') as f:
            f.write('# padding\n' * 6000)
        subprocess.run(self.git + ['commit', '-q', '--no-verify', '-am', 'a large template'], check=True)
        code, out = self.run_script('deploy-aws.sh', 'Dev')
        self.assertNotEqual(code, 0, out)
        self.assertIn('lambda/streaming/cloudformation.yaml is', out)
        self.assertIn('over the 51,200 CloudFormation accepts in a request', out)
        self.assertEqual(self.calls('cloudformation deploy'), [])
        self.assertEqual(self.calls('ssm put-parameter'), [])

    def test_the_ota_saga_gets_the_firmware_bucket_and_signing_role_of_the_ota_stack(self):
        code, out = self.run_script('deploy-aws.sh', 'Dev')
        self.assertEqual(code, 0, out)
        stacks = [c['options']['stack-name'][0] for c in self.calls('cloudformation deploy')]
        self.assertLess(stacks.index('cloud-agentic-iot-ota-Dev'), stacks.index('cloud-agentic-iot-ota-saga-Dev'))
        saga = self.overrides('cloud-agentic-iot-ota-saga-Dev')
        self.assertIn(f'FirmwareBucketName={OTA_BUCKET}', saga)
        self.assertIn(f'OtaPresignRoleArn={OTA_ROLE}', saga)
        self.assertFalse(any(o.startswith('FirmwareBucketName=') for o in self.overrides('cloud-agentic-iot-streaming-Dev')))

    def test_an_ota_stack_without_its_outputs_stops_the_deploy(self):
        self.state['outputs']['cloud-agentic-iot-ota-Dev'] = {}
        code, out = self.run_script('deploy-aws.sh', 'Dev')
        self.assertNotEqual(code, 0)
        self.assertIn('the OTA saga needs both', out)

    def test_without_alarm_email_the_address_the_stack_has_is_kept(self):
        code, out = self.run_script('deploy-aws.sh', 'Dev')
        self.assertEqual(code, 0, out)
        self.assertFalse(any(o.startswith('AlarmEmail=') for o in self.overrides('cloud-agentic-iot-alarms-Dev')))

    def test_what_data_cloud_reads_as_goes_only_to_the_stack_that_declares_it(self):
        provider = f'arn:aws:iam::{ACCOUNT}:oidc-provider/example.my.salesforce.com/services/connectors'
        code, out = self.run_script('deploy-aws.sh', 'Dev', DATA_CLOUD_READER_USER='cloud-agentic-iot-data-cloud-reader',
                                    DATA_CLOUD_OIDC_PROVIDER_ARN=provider, DATA_CLOUD_EXTERNAL_ID='app:0000:1111')
        self.assertEqual(code, 0, out)
        vitals = self.overrides('cloud-agentic-iot-patient-vitals-Dev')
        self.assertIn('DataCloudReaderUserName=cloud-agentic-iot-data-cloud-reader', vitals)
        self.assertIn(f'DataCloudOidcProviderArn={provider}', vitals)
        self.assertIn('DataCloudExternalId=app:0000:1111', vitals)
        for stack in ('cloud-agentic-iot-alarms-Dev', 'cloud-agentic-iot-queue-relay-Dev'):
            self.assertFalse(any(o.startswith('DataCloud') for o in self.overrides(stack)), stack)

    def test_without_data_cloud_names_the_stack_keeps_what_it_has(self):
        code, out = self.run_script('deploy-aws.sh', 'Dev')
        self.assertEqual(code, 0, out)
        vitals = self.overrides('cloud-agentic-iot-patient-vitals-Dev')
        self.assertFalse(any(o.startswith(('DataCloudReaderUserName=', 'DataCloudOidcProviderArn=', 'DataCloudExternalId='))
                             for o in vitals), vitals)
        # The CSV copy itself is configuration, from config/Dev.json.
        self.assertIn('DataCloudExport=true', vitals)

    def test_every_packaged_function_keeps_its_logs_for_the_configured_days(self):
        code, out = self.run_script('deploy-aws.sh', 'Dev')
        self.assertEqual(code, 0, out)
        kept = {c['options']['log-group-name'][0]: c['options']['retention-in-days'][0]
                for c in self.calls('logs put-retention-policy')}
        packaged = [c['options']['function-name'][0] for c in self.calls('lambda update-function-code')]
        self.assertTrue(packaged)
        self.assertEqual(sorted(kept), sorted(f'/aws/lambda/{fn}' for fn in packaged))
        self.assertEqual(set(kept.values()), {str(self.retention)})

    def test_the_guardrails_and_the_mcp_server_are_deployed_packaged_and_the_endpoint_printed(self):
        url = 'https://abc123.lambda-url.ca-central-1.on.aws/'
        role = f'arn:aws:iam::{ACCOUNT}:role/cloud-agentic-iot-mcp-server-Dev-McpClientRole-X'
        self.state['outputs']['cloud-agentic-iot-mcp-server-Dev'] = {'McpServerEndpoint': url, 'McpClientRoleArn': role}
        code, out = self.run_script('deploy-aws.sh', 'Dev')
        self.assertEqual(code, 0, out)
        stacks = [c['options']['stack-name'][0] for c in self.calls('cloudformation deploy')]
        self.assertIn('cloud-agentic-iot-guardrails-Dev', stacks)
        self.assertIn('cloud-agentic-iot-mcp-server-Dev', stacks)
        self.assertIn('MaxRoomsScanned=500', self.overrides('cloud-agentic-iot-mcp-server-Dev'))
        packaged = [c['options']['function-name'][0] for c in self.calls('lambda update-function-code')]
        self.assertIn('cloud-agentic-iot-guardrails', packaged)
        self.assertIn('cloud-agentic-iot-mcp-server', packaged)
        self.assertIn(f'MCP server: {url}', out)
        self.assertIn(role, out)

    def test_every_sop_is_indexed_after_the_functions_are_packaged(self):
        code, out = self.run_script('deploy-aws.sh', 'Dev')
        self.assertEqual(code, 0, out)
        invoked = self.lines('invoked.jsonl')
        self.assertEqual([i['function'] for i in invoked], ['cloud-agentic-iot-knowledge-indexer'])
        files = sorted(d['file'] for d in invoked[0]['payload']['documents'])
        on_disk = sorted(f'knowledge/sops/{name}' for name in os.listdir(os.path.join(self.repo, 'knowledge', 'sops'))
                         if name.endswith('.md'))
        self.assertEqual(files, on_disk)
        self.assertNotIn('force', invoked[0]['payload'])
        order = [c['call'] for c in self.calls()]
        self.assertLess(max(i for i, c in enumerate(order) if c == 'lambda update-function-code'),
                        order.index('lambda invoke'))
        self.assertIn('indexed: 7 SOP(s), 24 passage(s)', out)

    def test_a_failed_index_fails_the_deploy_and_says_why(self):
        self.state['bedrock_auth'] = 'AUTHORIZED'
        self.state['invoke_answer'] = {'ok': False, 'problems': ['knowledge/sops/x.md: front matter has no owner']}
        code, out = self.run_script('deploy-aws.sh', 'Dev')
        self.assertNotEqual(code, 0)
        self.assertIn('front matter has no owner', out)
        self.state['invoke_answer'] = {'errorMessage': "Cannot read properties of undefined (reading 'body')", 'errorType': 'TypeError'}
        self.state['invoke_error'] = True
        code, out = self.run_script('deploy-aws.sh', 'Dev')
        self.assertNotEqual(code, 0)
        self.assertIn('cloud-agentic-iot-knowledge-indexer failed (above)', out)
        self.assertIn('/aws/lambda/cloud-agentic-iot-knowledge-indexer', out)
        self.assertNotIn('/cloud-agentic-iot/deployed-commit/aws', self.after.get('params', {}))

    def test_a_new_account_without_bedrock_still_deploys_everything_else(self):
        self.state['bedrock_auth'] = 'NOT_AUTHORIZED'
        code, out = self.run_script('deploy-aws.sh', 'Dev')
        self.assertEqual(code, 0, out)
        self.assertEqual(self.lines('invoked.jsonl'), [])
        self.assertIn('NOT_AUTHORIZED', out)
        self.assertIn('scripts/index-sops.sh Dev --force', out)
        self.assertTrue(self.calls('lambda update-function-code'))
        self.assertEqual(self.value('/cloud-agentic-iot/deployed-commit/aws'), self.head)

    def test_an_authorized_account_is_indexed(self):
        self.state['bedrock_auth'] = 'AUTHORIZED'
        code, out = self.run_script('deploy-aws.sh', 'Dev')
        self.assertEqual(code, 0, out)
        self.assertEqual(len(self.lines('invoked.jsonl')), 1)
        self.assertIn('indexed: 7 SOP(s)', out)
        self.assertNotIn('SOP index', out)

    # Nov 29: authorizationStatus says AUTHORIZED (or the CLI says nothing),
    # yet a brand new account has no Bedrock quota: every embed call answers
    # ThrottlingException, and the deploy used to stop there.
    BEDROCK_REFUSED = {'ok': False, 'bedrockUnavailable': True, 'model': 'amazon.titan-embed-text-v2:0',
                       'error': 'ThrottlingException', 'message': 'Too many requests, please wait before trying again.',
                       'embedded': 0, 'chunks': 24}

    def test_an_account_bedrock_refuses_still_deploys_everything_else(self):
        for auth in ('AUTHORIZED', None):
            with self.subTest(authorizationStatus=auth):
                if auth:
                    self.state['bedrock_auth'] = auth
                else:
                    self.state.pop('bedrock_auth', None)
                self.state['invoke_answer'] = self.BEDROCK_REFUSED
                skipped = os.path.join(self.tmp, 'sop-index-skipped')
                code, out = self.run_script('deploy-aws.sh', 'Dev', SOP_INDEX_SKIPPED_FILE=skipped)
                self.assertEqual(code, 0, out)
                self.assertIn('ThrottlingException: Too many requests', out)
                self.assertIn('Account and billing', out)
                self.assertIn('scripts/index-sops.sh Dev --force', out)
                self.assertTrue(self.calls('lambda update-function-code'))
                self.assertEqual(self.value('/cloud-agentic-iot/deployed-commit/aws'), self.head)
                with open(skipped) as f:
                    self.assertIn('Bedrock refused', f.read())

    def test_a_held_account_names_the_skip_for_install(self):
        self.state['bedrock_auth'] = 'NOT_AUTHORIZED'
        skipped = os.path.join(self.tmp, 'sop-index-skipped')
        code, out = self.run_script('deploy-aws.sh', 'Dev', SOP_INDEX_SKIPPED_FILE=skipped)
        self.assertEqual(code, 0, out)
        with open(skipped) as f:
            self.assertIn('NOT_AUTHORIZED', f.read())

    def test_the_pipeline_summary_names_a_refused_index_too(self):
        self.state['bedrock_auth'] = 'AUTHORIZED'
        self.state['invoke_answer'] = self.BEDROCK_REFUSED
        summary = os.path.join(self.tmp, 'summary.md')
        code, out = self.run_script('deploy-aws.sh', 'Dev', ci=True, GITHUB_STEP_SUMMARY=summary)
        self.assertEqual(code, 0, out)
        self.assertIn('::warning::', out)
        with open(summary) as f:
            self.assertIn('SOP index skipped', f.read())

    def test_the_pipeline_says_the_index_was_skipped_in_its_summary(self):
        self.state['bedrock_auth'] = 'NOT_AUTHORIZED'
        summary = os.path.join(self.tmp, 'summary.md')
        code, out = self.run_script('deploy-aws.sh', 'Dev', ci=True, GITHUB_STEP_SUMMARY=summary)
        self.assertEqual(code, 0, out)
        self.assertIn('::warning::', out)
        with open(summary) as f:
            self.assertIn('SOP index skipped', f.read())

    def test_index_sops_on_its_own_names_the_bedrock_refusal_with_its_own_exit_code(self):
        self.state['bedrock_auth'] = 'NOT_AUTHORIZED'
        self.state['invoke_answer'] = dict(self.BEDROCK_REFUSED, error='ValidationException', message='Operation not allowed')
        code, out = self.run_script('index-sops.sh', 'Dev')
        self.assertEqual(code, 3, out)
        self.assertIn('ValidationException: Operation not allowed; authorizationStatus NOT_AUTHORIZED', out)
        self.assertIn('Account and billing', out)
        self.assertIn('scripts/index-sops.sh Dev --force', out)

    def test_a_bad_sop_stops_the_index_before_any_aws_call(self):
        self.write('knowledge/sops/SOP-WARD-099-broken.md', '---\nid: SOP-WARD-099\ntitle: Broken\n---\n\n## Steps\n\n1. x\n')
        code, out = self.run_script('index-sops.sh', 'Dev')
        self.assertNotEqual(code, 0)
        self.assertIn('SOP-WARD-099-broken.md: front matter has no version', out)
        self.assertEqual(self.calls(), [])

    def test_index_sops_on_its_own_checks_the_account_and_can_force_a_rebuild(self):
        code, out = self.run_script('index-sops.sh', 'Dev', '--force')
        self.assertEqual(code, 0, out)
        self.assertEqual(self.calls()[0]['call'], 'sts get-caller-identity')
        self.assertTrue(self.lines('invoked.jsonl')[0]['payload']['force'])

    def test_the_deployed_commit_is_recorded(self):
        code, out = self.run_script('deploy-aws.sh', 'Dev')
        self.assertEqual(code, 0, out)
        self.assertEqual(self.value('/cloud-agentic-iot/deployed-commit/aws'), self.head)

    def test_uncommitted_changes_are_refused_before_any_aws_call(self):
        self.write('lambda/shared/scratch.js', '// not committed\n')
        code, out = self.run_script('deploy-aws.sh', 'Dev')
        self.assertNotEqual(code, 0)
        self.assertIn('ALLOW_DIRTY=yes', out)
        self.assertEqual(self.calls(), [])

    def test_missing_salesforce_settings_point_to_seed_ssm(self):
        del self.state['params'][f'{SF}/username']
        code, out = self.run_script('deploy-aws.sh', 'Dev')
        self.assertNotEqual(code, 0)
        self.assertIn('scripts/seed-ssm.sh Dev', out)
        self.assertEqual(self.calls('cloudformation deploy'), [])


class BootstrapAws(SetupFixture):

    STACK = 'cloud-agentic-iot-bootstrap-Dev'

    def overrides(self):
        [deploy] = self.calls('cloudformation deploy')
        self.assertEqual(deploy['options']['template-file'], ['infra/bootstrap/github-deploy.yaml'])
        self.assertEqual(deploy['options']['stack-name'], [self.STACK])
        return deploy['options']['parameter-overrides']

    def test_a_pipeline_account_gets_the_role_for_this_repository_and_a_budget(self):
        self.state['outputs'] = {self.STACK: {'DeployRoleArn': f'arn:aws:iam::{ACCOUNT}:role/github-actions-deploy'}}
        code, out = self.run_script('bootstrap-aws.sh', 'Dev', BUDGET_USD='25', BUDGET_EMAIL='me@example.com')
        self.assertEqual(code, 0, out)
        self.assertEqual(sorted(self.overrides()), sorted([
            'Environment=Dev', 'CreateGitHubDeploy=true', 'GitHubOwner=ExampleOwner', 'GitHubRepoName=cloud-agentic-iot',
            'GitHubOwnerId=1001', 'GitHubRepoId=2002', 'MonthlyBudgetUsd=25', 'BudgetEmail=me@example.com']))
        self.assertIn('role/github-actions-deploy', out)
        self.assertEqual(self.value(LABEL), 'Dev')

    def test_a_spend_limited_project_gets_only_the_budget(self):
        code, out = self.run_script('bootstrap-aws.sh', 'Dev', GITHUB_OIDC='no', BUDGET_USD='20')
        self.assertEqual(code, 0, out)
        self.assertEqual(sorted(self.overrides()), ['CreateGitHubDeploy=false', 'Environment=Dev', 'MonthlyBudgetUsd=20'])
        self.assertEqual(self.lines('gh.jsonl'), [])
        self.assertEqual(self.calls('iam list-open-id-connect-providers'), [])

    def test_a_provider_this_stack_did_not_create_must_be_named(self):
        provider = f'arn:aws:iam::{ACCOUNT}:oidc-provider/token.actions.githubusercontent.com'
        self.state['oidc_provider'] = provider
        code, out = self.run_script('bootstrap-aws.sh', 'Dev', BUDGET_USD='20')
        self.assertNotEqual(code, 0)
        self.assertIn(f'EXISTING_OIDC_PROVIDER_ARN={provider}', out)
        self.assertEqual(self.calls('cloudformation deploy'), [])

        self.state['outputs'] = {self.STACK: {'DeployRoleArn': f'arn:aws:iam::{ACCOUNT}:role/github-actions-deploy'}}
        code, out = self.run_script('bootstrap-aws.sh', 'Dev', EXISTING_OIDC_PROVIDER_ARN=provider)
        self.assertEqual(code, 0, out)
        self.assertIn(f'ExistingProviderArn={provider}', self.overrides())

    def test_a_placeholder_budget_email_is_refused_before_the_stack_deploys(self):
        for email in ('<your email>', 'you', 'you@example', 'a b@example.com'):
            code, out = self.run_script('bootstrap-aws.sh', 'Dev', BUDGET_USD='20', BUDGET_EMAIL=email)
            self.assertNotEqual(code, 0, email)
            self.assertIn('BUDGET_EMAIL must be your email address', out)
        self.assertEqual(self.calls('cloudformation deploy'), [])

    def test_a_budget_the_install_already_made_is_left_alone(self):
        self.state['budgets'] = ['cloud-agentic-iot-monthly']
        self.state['outputs'] = {self.STACK: {'DeployRoleArn': f'arn:aws:iam::{ACCOUNT}:role/github-actions-deploy'}}
        code, out = self.run_script('bootstrap-aws.sh', 'Dev', BUDGET_USD='20', BUDGET_EMAIL='me@example.com')
        self.assertEqual(code, 0, out)
        self.assertIn('already has the budget cloud-agentic-iot-monthly', out)
        self.assertFalse([o for o in self.overrides() if o.startswith('MonthlyBudgetUsd=')])

    def test_the_wrong_account_is_refused_before_the_stack_deploys(self):
        self.param(LABEL, 'Prod')
        code, out = self.run_script('bootstrap-aws.sh', 'Dev', BUDGET_USD='20')
        self.assertNotEqual(code, 0)
        self.assertIn('labelled Prod, not Dev', out)
        self.assertEqual(self.calls('cloudformation deploy'), [])


if __name__ == '__main__':
    unittest.main()
