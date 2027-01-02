"""
Tests for scripts/uninstall.sh, scripts/uninstall-aws.sh and
scripts/uninstall-salesforce.sh, against fake `aws` and `sf` CLIs that answer
from a small JSON state and change it the way the real services would.
Nothing touches a real account or org.

What they hold the scripts to: nothing is deleted before the plan and the
typed phrase (or --yes from the parent), never Prod, never CI, never a name
outside the project, things deleted in the order AWS needs, and a rerun on a
half-removed environment finishes the job.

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
SCRIPTS = os.path.join(REPO, 'scripts')

FAKE_AWS = textwrap.dedent(r'''
    #!/usr/bin/env python3
    import json, os, sys
    d = os.environ['FAKE_STATE']
    path = os.path.join(d, 'aws.json')
    s = json.load(open(path))
    a = sys.argv[1:]
    open(os.path.join(d, 'calls.log'), 'a').write('aws ' + ' '.join(a) + '\n')
    def opt(n): return a[a.index(n) + 1] if n in a else None
    def save(): json.dump(s, open(path, 'w'))
    def out(x): print(x); sys.exit(0)
    def tabs(xs): out('\t'.join(xs) if xs else 'None')
    cmd = ' '.join(a[:2])
    if cmd == 'sts get-caller-identity':
        out('123456789012\tarn:aws:iam::123456789012:user/me' if '[Account,Arn]' in (opt('--query') or '') else '123456789012')
    if a[:3] == ['configure', 'get', 'region']: out(s['region'])
    if cmd == 'ssm get-parameter':
        v = s['ssm'].get(opt('--name'))
        if v is None:
            sys.stderr.write('An error occurred (ParameterNotFound)\n'); sys.exit(254)
        out(v)
    if cmd == 'ssm get-parameters-by-path': tabs(sorted(k for k in s['ssm'] if k.startswith('/cloud-agentic-iot/')))
    if cmd == 'ssm delete-parameters':
        names = a[a.index('--names') + 1:]
        for n in names: s['ssm'].pop(n, None)
        save(); out('{}')
    if cmd == 'ssm delete-parameter':
        s['ssm'].pop(opt('--name')); save(); out('')
    if cmd == 'cloudformation list-stacks':
        out('\n'.join(f'{k}\t{v}' for k, v in s['stacks'].items()))
    if cmd == 'cloudformation describe-stacks': out(s.get('reader', 'None'))
    if cmd == 'cloudformation delete-stack':
        name = opt('--stack-name')
        if name in s.get('stuck', []):
            s['stacks'][name] = 'DELETE_FAILED'
        else:
            s['stacks'].pop(name, None)
            for b in s.get('stack_buckets', {}).get(name, []):
                if not s['buckets'][b]['objects']:
                    s['buckets'].pop(b)
        save(); out('')
    if cmd == 'cloudformation wait':
        sys.exit(1 if opt('--stack-name') in s['stacks'] else 0)
    if cmd == 'cloudformation describe-stack-events': out('Thing\tstill in use')
    if cmd == 'iot list-things-in-thing-group': tabs(s['groups'].get(opt('--thing-group-name'), []))
    if cmd == 'iot list-targets-for-policy':
        tabs([c for c, v in s['certs'].items() if 'cloud-agentic-iot-device' in v['policies']])
    if cmd == 'iot list-principal-things':
        tabs([t for t, cs in s['things'].items() if opt('--principal') in cs])
    if cmd == 'iot list-thing-principals': tabs(s['things'].get(opt('--thing-name'), []))
    if cmd == 'iot detach-thing-principal':
        s['things'][opt('--thing-name')].remove(opt('--principal')); save(); out('')
    if cmd == 'iot list-attached-policies': tabs(s['certs'][opt('--target')]['policies'])
    if cmd == 'iot detach-policy':
        s['certs'][opt('--target')]['policies'].remove(opt('--policy-name')); save(); out('')
    if cmd in ('iot update-certificate', 'iot delete-certificate'):
        arn = next(c for c in s['certs'] if c.endswith('/' + opt('--certificate-id')))
        if cmd.endswith('update-certificate'):
            s['certs'][arn]['status'] = opt('--new-status')
        else:
            if s['certs'][arn]['policies'] or s['certs'][arn]['status'] != 'INACTIVE' or any(arn in v for v in s['things'].values()):
                sys.stderr.write('DeleteConflictException\n'); sys.exit(254)
            del s['certs'][arn]
        save(); out('')
    if cmd == 'iot delete-thing':
        t = opt('--thing-name')
        if s['things'].get(t):
            sys.stderr.write('InvalidRequestException: principals attached\n'); sys.exit(254)
        s['things'].pop(t, None)
        for g in s['groups'].values():
            if t in g: g.remove(t)
        save(); out('')
    if cmd == 's3api list-buckets': tabs([b for b in s['buckets'] if b.startswith('cloud-agentic-iot-')])
    if cmd == 's3api get-bucket-location': out(s['buckets'][opt('--bucket')]['region'])
    if cmd == 's3api list-object-versions':
        objs = s['buckets'][opt('--bucket')]['objects']
        out(json.dumps({'Versions': [{'Key': k, 'VersionId': 'v1'} for k in objs[:500]]}))
    if cmd == 's3api delete-objects':
        gone = {o['Key'] for o in json.loads(opt('--delete'))['Objects']}
        b = s['buckets'][opt('--bucket')]
        b['objects'] = [k for k in b['objects'] if k not in gone]
        save(); out('{}')
    if cmd == 's3api head-bucket': sys.exit(0 if opt('--bucket') in s['buckets'] else 254)
    if cmd == 's3api delete-bucket':
        b = opt('--bucket')
        if s['buckets'][b]['objects']:
            sys.stderr.write('BucketNotEmpty\n'); sys.exit(254)
        s['buckets'].pop(b); save(); out('')
    if cmd == 'logs describe-log-groups':
        tabs([g for g in s['logs'] if g.startswith(opt('--log-group-name-prefix'))])
    if cmd == 'logs delete-log-group':
        s['logs'].remove(opt('--log-group-name')); save(); out('')
    if cmd == 'iam get-user': sys.exit(0 if opt('--user-name') in s['iam_users'] else 254)
    if cmd in ('iam list-access-keys', 'iam list-attached-user-policies', 'iam list-user-policies', 'iam list-groups-for-user'):
        tabs([])
    if cmd == 'iam delete-login-profile': sys.exit(254)
    if cmd == 'iam delete-user':
        s['iam_users'].remove(opt('--user-name')); save(); out('')
    if cmd in ('budgets describe-budget', 'budgets delete-budget'):
        assert opt('--region') == 'us-east-1' and opt('--account-id') == '123456789012'
        if opt('--budget-name') not in s.get('budgets', []):
            sys.stderr.write('NotFoundException\n'); sys.exit(254)
        if cmd.endswith('delete-budget'):
            s['budgets'].remove(opt('--budget-name')); save()
        out('{}')
    if cmd == 'cloudformation describe-stack-resource':
        sys.exit(0 if (opt('--stack-name'), opt('--logical-resource-id')) == ('cloud-agentic-iot-bootstrap-Dev', 'MonthlyBudget')
                 and s.get('bootstrap_budget') else 254)
    sys.stderr.write('fake aws: unexpected call: ' + ' '.join(a) + '\n'); sys.exit(2)
    ''').lstrip()

FAKE_SF = textwrap.dedent(r'''
    #!/usr/bin/env python3
    import json, os, re, sys
    d = os.environ['FAKE_STATE']
    path = os.path.join(d, 'sf.json')
    s = json.load(open(path))
    a = sys.argv[1:]
    def opt(n): return a[a.index(n) + 1] if n in a else None
    stdin = '' if sys.stdin.isatty() else sys.stdin.read()
    code = open(opt('--file')).read() if a[:2] == ['apex', 'run'] and opt('--file') else stdin
    open(os.path.join(d, 'calls.log'), 'a').write('sf ' + ' '.join(a) + '\n' + (code + '\n' if a[:2] == ['apex', 'run'] else ''))
    def save(): json.dump(s, open(path, 'w'))
    def out(x): print(json.dumps(x)); sys.exit(0)
    if a[:3] == ['org', 'list', 'metadata']:
        names = s.get('listed', {}).get(opt('--metadata-type'), [])
        out({'status': 0, 'result': [{'fullName': n} for n in names]})
    if a[:2] == ['org', 'display']:
        out({'result': {'id': s['org_id'], 'username': 'me@example.com'}})
    if a[:2] == ['data', 'query']:
        q = opt('--query')
        # Salesforce's rule: a semi-join only at the top level, never inside OR.
        if 'IN (SELECT' in q and ' OR ' in q or q in s.get('refuse', []):
            print(json.dumps({'status': 1, 'name': 'MALFORMED_QUERY',
                              'message': 'Semi join sub-selects are only allowed at the top level WHERE expressions'}))
            sys.exit(1)
        for key, rows in s['queries'].items():
            if key in q: out({'result': {'records': rows, 'totalSize': len(rows)}})
        out({'result': {'records': [], 'totalSize': 0}})
    if a[:3] == ['project', 'generate', 'manifest']:
        open(os.path.join(opt('--output-dir'), opt('--name') + '.xml'), 'w').write(
            '<Package><types><members>Asset</members><members>Patient_Vitals__c</members><name>CustomObject</name></types>'
            '<types><members>CaseOrigin</members><name>StandardValueSet</name></types>'
            '<types><members>DeviceApi</members><name>ApexClass</name></types><version>67.0</version></Package>')
        sys.exit(0)
    if a[:2] == ['apex', 'run']:
        s['apex'] = s.get('apex', 0) + 1; save()
        # The real CLI: without --file it prompts on stdout, even with --json.
        if not opt('--file'): print('Start typing Apex code. Press the Enter key after each line, then press CTRL+D when finished.')
        # The real log echoes the source first ("Execute Anonymous: ..."), then the debug lines.
        out({'result': {'success': True, 'logs': "Execute Anonymous: System.debug('UNINSTALL ran ' + n);\n"
                                                  'USER_DEBUG|[1]|DEBUG|UNINSTALL ran block ' + str(s['apex'])}})
    if a[:2] == ['sobject', 'describe']:
        out({'result': {'fields': [{'name': f} for f in ['Id', 'Name', 'AccountId'] + (['RecordTypeId'] if s.get('record_types', True) else [])]}})
    if a[:2] == ['agent', 'deactivate']:
        s['deactivated'] = s.get('deactivated', []) + [opt('--api-name')]; save(); sys.exit(0)
    if a[:3] == ['project', 'deploy', 'start'] and opt('--metadata-dir'):
        open(os.path.join(d, 'reset.log'), 'a').write(open(os.path.join(opt('--metadata-dir'), 'package.xml')).read())
        out({'status': 0, 'result': {'details': {'componentFailures': []}}})
    if a[:3] == ['project', 'deploy', 'start']:
        destructive = open(opt('--post-destructive-changes')).read()
        # One deploy per metadata type; the pass is in the manifest's path.
        n = int(re.search(r'/pass(\d+)/', opt('--manifest')).group(1))
        open(os.path.join(d, 'destructive.log'), 'a').write('PASS %d\n' % n + destructive + '\n=====\n')
        passes = s['deploy_failures']
        # The last entry stands for every later pass too.
        fails = passes[min(n, len(passes)) - 1] if passes else []
        if fails == 'silent':
            print(json.dumps({'status': 1, 'result': {'success': False, 'errorStatusCode': 'UNKNOWN_EXCEPTION', 'details': {}}})); sys.exit(1)
        if isinstance(fails, dict):
            # One member Salesforce chokes on: any deploy naming it fails whole, blaming nobody.
            if '<members>%s</members>' % fails['fault'] in destructive:
                print(json.dumps({'status': 1, 'result': {'status': 'Failed', 'errorMessage': 'UNKNOWN_EXCEPTION: system.security.NoDataFoundException',
                                                          'details': {}}})); sys.exit(1)
            fails = []
        if fails == 'rolled back':
            # The real answer of Dec 28: components listed as deleted, a few
            # failures, and the whole deploy Failed with an error of its own.
            print(json.dumps({'status': 1, 'result': {'status': 'Failed', 'success': False, 'numberComponentsDeployed': 319,
                'errorMessage': 'UNKNOWN_EXCEPTION: An unexpected error occurred.',
                'details': {'componentSuccesses': [{'componentType': 'ApexClass', 'fullName': 'DeviceApi', 'deleted': True}],
                            'componentFailures': [{'componentType': 'Bot', 'fullName': 'Patient_Care_Agent', 'problem': 'setup object in use'}]}}})); sys.exit(1)
        if fails == 'refused':
            print(json.dumps({'status': 1, 'name': 'DeployFailed', 'message': 'rollbackOnError must be true'})); sys.exit(1)
        print(json.dumps({'status': 1 if fails else 0, 'result': {'details': {'componentFailures': fails}}}))
        sys.exit(1 if fails else 0)
    sys.stderr.write('fake sf: unexpected call: ' + ' '.join(a) + '\n'); sys.exit(2)
    ''').lstrip()

ACCOUNT = '123456789012'
REGION = 'us-east-2'
CERT = f'arn:aws:iot:{REGION}:{ACCOUNT}:cert/abc123'
ORPHAN = f'arn:aws:iot:{REGION}:{ACCOUNT}:cert/orphan9'


def aws_state(label='Dev'):
    ssm = {'/cloud-agentic-iot/salesforce/username': 'integration.x@example.com',
           '/cloud-agentic-iot/salesforce/org-id': '00D000000000001AAA',
           '/cloud-agentic-iot/deployed-commit/aws': 'abc'}
    if label:
        ssm['/cloud-agentic-iot/environment'] = label
    ssm['/other-app/setting'] = 'keep'
    return {
        'region': REGION, 'ssm': ssm,
        'stacks': {'cloud-agentic-iot-ota-Dev': 'CREATE_COMPLETE',
                   'cloud-agentic-iot-patient-vitals-Dev': 'ROLLBACK_COMPLETE',
                   'cloud-agentic-iot-bootstrap-Dev': 'CREATE_COMPLETE'},
        'stack_buckets': {'cloud-agentic-iot-knowledge-indexer-Dev': []},
        'groups': {'fleet-patient-monitor': ['TEST8'], 'internal-devices': []},
        'things': {'TEST8': [CERT], 'unrelated-thing': []},
        'certs': {CERT: {'policies': ['cloud-agentic-iot-device'], 'status': 'ACTIVE'},
                  ORPHAN: {'policies': ['cloud-agentic-iot-device'], 'status': 'ACTIVE'}},
        'buckets': {f'cloud-agentic-iot-readings-{ACCOUNT}-{REGION}': {'region': REGION, 'objects': ['a.json', 'b.json']},
                    'cloud-agentic-iot-ota-dev-firmwarebucket-x1': {'region': REGION, 'objects': ['fw.bin']},
                    'cloud-agentic-iot-elsewhere': {'region': 'eu-west-1', 'objects': ['keep']},
                    'someone-elses-bucket': {'region': REGION, 'objects': ['keep']}},
        'logs': ['/aws/lambda/cloud-agentic-iot-ota-saga', '/cloud-agentic-iot/iot-rule-errors/patient-vitals',
                 '/aws/lambda/other-app'],
        'iam_users': ['dc-reader', 'cloud-agentic-iot-salesforce-caller', 'me'], 'reader': 'dc-reader',
        'budgets': ['cloud-agentic-iot-monthly', 'someone-elses-budget'],
    }


def sf_state(org_id='00D000000000001AAA'):
    return {
        'org_id': org_id,
        'queries': {
            "CronJobDetail.Name = 'Business Value snapshot'": [{'Id': '08e1'}],
            "Status = 'Active' AND BotDefinition.DeveloperName = 'Patient_Care_Agent'": [{'Id': '0X91'}],
            "Name = 'Cloud Architect 101'": [{'Id': '001000000000001AAA', 'Name': 'Cloud Architect 101'}],
            "PersonEmail LIKE": [{'Id': '001000000000002AAA', 'Name': 'Test Monitored Person'}],
            "Id IN (SELECT AccountId FROM Asset": [{'Id': '001000000000002AAA', 'Name': 'Test Monitored Person'},
                                                    {'Id': '001000000000003AAA', 'Name': 'A Patient'}],
            "FROM User WHERE IsActive = true AND (Username LIKE 'monitored-person.": [{'Username': 'monitored-person.x@example.com'}],
            "FROM GenAiPlannerDefinition": [{'DeveloperName': 'Patient_Care_Agent_v1'}],
        },
        'deploy_failures': [
            [{'componentType': 'ApexClass', 'fullName': 'DeviceApi', 'problem': 'This class is referenced by a page'},
             {'componentType': 'Bot', 'fullName': 'Patient_Portal_Agent', 'problem': 'No Bot named Patient_Portal_Agent found'}],
            [],
        ],
    }


class UninstallBase(unittest.TestCase):

    def setUp(self):
        self.tmp = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, self.tmp)
        self.bin = os.path.join(self.tmp, 'bin')
        os.mkdir(self.bin)
        for name, body in (('aws', FAKE_AWS), ('sf', FAKE_SF)):
            p = os.path.join(self.bin, name)
            with open(p, 'w') as f:
                f.write(body)
            os.chmod(p, 0o755)
        self.write('aws.json', aws_state())
        self.write('sf.json', sf_state())

    def write(self, name, value):
        with open(os.path.join(self.tmp, name), 'w') as f:
            json.dump(value, f)

    def read(self, name):
        with open(os.path.join(self.tmp, name)) as f:
            return json.load(f)

    def calls(self):
        p = os.path.join(self.tmp, 'calls.log')
        if not os.path.exists(p):
            return ''
        with open(p) as f:
            return f.read()

    def run_script(self, script, *args, env=None):
        e = dict(os.environ, PATH=f'{self.bin}:{os.environ["PATH"]}', FAKE_STATE=self.tmp,
                 SF_TARGET_ORG='test-cloud-agentic-iot', UNINSTALL_RETRY_SECONDS='0', TMPDIR=self.tmp)
        for k in ('GITHUB_ACTIONS', 'AWS_REGION', 'AWS_DEFAULT_REGION', 'DATA_CLOUD_READER_USER'):
            e.pop(k, None)
        e.update(env or {})
        p = subprocess.run([os.path.join(SCRIPTS, script), *args], cwd=REPO, env=e,
                           capture_output=True, text=True, stdin=subprocess.DEVNULL)
        return p.returncode, p.stdout + p.stderr

    def deletes(self):
        return [l for l in self.calls().splitlines()
                if any(w in l for w in ('delete', 'detach', 'update-certificate', 'apex run', 'deploy start', 'deactivate'))]


class UninstallAwsTest(UninstallBase):

    def test_plan_lists_only_project_resources_and_deletes_nothing(self):
        code, out = self.run_script('uninstall-aws.sh', 'Dev', '--plan')
        self.assertEqual(code, 0, out)
        for name in ('TEST8', 'cloud-agentic-iot-ota-Dev', 'cloud-agentic-iot-patient-vitals-Dev',
                     f'cloud-agentic-iot-readings-{ACCOUNT}-{REGION}', '/aws/lambda/cloud-agentic-iot-ota-saga',
                     'dc-reader', 'cloud-agentic-iot-salesforce-caller', '/cloud-agentic-iot/environment'):
            self.assertIn(name, out)
        for name in ('unrelated-thing', 'someone-elses-bucket', 'cloud-agentic-iot-elsewhere',
                     '/aws/lambda/other-app', '/other-app/setting'):
            self.assertNotIn(name, out)
        self.assertNotIn('      cloud-agentic-iot-bootstrap-Dev', out, 'the bootstrap stack is kept')
        self.assertEqual(self.deletes(), [])

    def test_without_a_terminal_or_yes_it_deletes_nothing(self):
        code, out = self.run_script('uninstall-aws.sh', 'Dev')
        self.assertNotEqual(code, 0)
        self.assertIn('Nothing was deleted', out)
        self.assertEqual(self.deletes(), [])

    def test_never_prod_never_ci(self):
        code, out = self.run_script('uninstall-aws.sh', 'Prod', '--yes', env={'ALLOW_LOCAL_PROD': 'yes'})
        self.assertNotEqual(code, 0)
        self.assertIn('never removes Prod', out)
        code, out = self.run_script('uninstall-aws.sh', 'Dev', '--yes', env={'GITHUB_ACTIONS': 'true'})
        self.assertNotEqual(code, 0)
        self.assertEqual(self.calls(), '', 'stops before any call')

    def test_refuses_an_account_labelled_for_another_environment(self):
        for label in ('Prod', 'Staging'):
            self.write('aws.json', aws_state(label))
            code, out = self.run_script('uninstall-aws.sh', 'Dev', '--yes')
            self.assertNotEqual(code, 0, out)
            self.assertEqual(self.deletes(), [])

    def test_refuses_while_a_stack_is_changing(self):
        state = aws_state()
        state['stacks']['cloud-agentic-iot-ota-Dev'] = 'UPDATE_IN_PROGRESS'
        self.write('aws.json', state)
        code, out = self.run_script('uninstall-aws.sh', 'Dev', '--yes')
        self.assertNotEqual(code, 0)
        self.assertIn('still changing', out)
        self.assertEqual(self.deletes(), [])

    def test_removes_everything_in_order_and_keeps_the_rest(self):
        code, out = self.run_script('uninstall-aws.sh', 'Dev', '--yes')
        self.assertEqual(code, 0, out)
        s = self.read('aws.json')
        self.assertEqual(list(s['stacks']), ['cloud-agentic-iot-bootstrap-Dev'])
        self.assertEqual(sorted(s['buckets']), ['cloud-agentic-iot-elsewhere', 'someone-elses-bucket'])
        self.assertEqual(list(s['things']), ['unrelated-thing'])
        self.assertEqual(s['certs'], {})
        self.assertEqual(s['logs'], ['/aws/lambda/other-app'])
        self.assertEqual(s['iam_users'], ['me'])
        self.assertEqual(list(s['ssm']), ['/other-app/setting'])
        self.assertEqual(s['budgets'], ['someone-elses-budget'], 'the install\'s budget goes, by name')
        calls = self.calls()
        order = [calls.index(c) for c in ('detach-policy', 'update-certificate', 'delete-certificate --certificate-id abc123',
                                          'delete-thing --thing-name TEST8', 'delete-objects', 'delete-stack',
                                          'delete-bucket', 'delete-parameter --name /cloud-agentic-iot/environment')]
        self.assertEqual(order, sorted(order), 'identities, then buckets emptied, then stacks, then the label last')

    def test_a_budget_the_bootstrap_stack_made_is_kept_with_it(self):
        state = aws_state()
        state['bootstrap_budget'] = True
        self.write('aws.json', state)
        code, out = self.run_script('uninstall-aws.sh', 'Dev', '--yes')
        self.assertEqual(code, 0, out)
        self.assertIn('cloud-agentic-iot-monthly', self.read('aws.json')['budgets'])
        self.assertNotIn('delete-budget', self.calls())

    def test_a_failed_stack_keeps_the_label_and_a_rerun_finishes(self):
        state = aws_state()
        state['stuck'] = ['cloud-agentic-iot-ota-Dev']
        self.write('aws.json', state)
        code, out = self.run_script('uninstall-aws.sh', 'Dev', '--yes')
        self.assertNotEqual(code, 0)
        self.assertIn('partly uninstalled', out)
        s = self.read('aws.json')
        self.assertIn('/cloud-agentic-iot/environment', s['ssm'], 'the label stays until everything is gone')
        s['stuck'] = []
        self.write('aws.json', s)
        code, out = self.run_script('uninstall-aws.sh', 'Dev', '--yes')
        self.assertEqual(code, 0, out)
        self.assertEqual(list(self.read('aws.json')['stacks']), ['cloud-agentic-iot-bootstrap-Dev'])

    def test_an_empty_unlabelled_account_is_fine_to_run_again(self):
        self.run_script('uninstall-aws.sh', 'Dev', '--yes')
        code, out = self.run_script('uninstall-aws.sh', 'Dev', '--yes')
        self.assertEqual(code, 0, out)
        self.assertIn('no environment label', out)


class UninstallSalesforceTest(UninstallBase):

    def test_plan_queries_only(self):
        code, out = self.run_script('uninstall-salesforce.sh', 'Dev', '--plan')
        self.assertEqual(code, 0, out)
        self.assertNotIn('refused', out)
        self.assertRegex(out, r'Accounts +3')
        self.assertIn('Test Monitored Person', out)
        self.assertIn('A Patient', out)
        self.assertRegex(out, r'Portal logins to disable +1')
        self.assertEqual(self.deletes(), [])

    def test_the_accounts_found_in_the_plan_are_the_ones_deleted(self):
        code, out = self.run_script('uninstall-salesforce.sh', 'Dev', '--yes')
        self.assertEqual(code, 0, out)
        calls = self.calls()
        ids = "Id IN ('001000000000001AAA','001000000000002AAA','001000000000003AAA')"
        self.assertIn(f'FROM Account WHERE {ids}', calls)
        self.assertIn("Contact.AccountId IN ('001000000000001AAA'", calls)

    def test_a_query_the_org_refuses_stops_the_plan(self):
        state = sf_state()
        state['refuse'] = ["SELECT Id FROM Case WHERE Origin IN ('Agentforce','Room Temperature Rule','Vital Alert','Patient Portal','Silent Device Rule') OR Asset.RecordType.DeveloperName IN ('Internal_Device','Patient_Device') OR Owner.Name = 'Care Team Queue'"]
        self.write('sf.json', state)
        code, out = self.run_script('uninstall-salesforce.sh', 'Dev', '--yes')
        self.assertNotEqual(code, 0)
        self.assertIn("can't be trusted", out)
        self.assertEqual(self.deletes(), [])

    def test_a_rerun_after_the_record_types_were_deactivated_does_not_query_them(self):
        # Salesforce drops Asset.RecordType once no record type is active, and
        # refuses any query that names it (second real run, Dec 3).
        state = sf_state()
        state['record_types'] = False
        state['refuse'] = ["SELECT Id FROM Case WHERE Origin IN ('Agentforce','Room Temperature Rule','Vital Alert','Patient Portal','Silent Device Rule') OR Asset.RecordType.DeveloperName IN ('Internal_Device','Patient_Device') OR Owner.Name = 'Care Team Queue'",
                           "SELECT Id FROM Asset WHERE RecordType.DeveloperName IN ('Internal_Device','Patient_Device')"]
        self.write('sf.json', state)
        code, out = self.run_script('uninstall-salesforce.sh', 'Dev', '--yes')
        self.assertEqual(code, 0, out)
        self.assertIn('no active record type', out)
        self.assertNotIn("can't be trusted", out)
        self.assertIn('FROM Asset WHERE Id = null', self.calls())

    def test_refuses_an_org_the_aws_account_does_not_pair_with(self):
        self.write('sf.json', sf_state(org_id='00D999999999999AAA'))
        code, out = self.run_script('uninstall-salesforce.sh', 'Dev', '--yes')
        self.assertNotEqual(code, 0)
        self.assertIn('not the org the AWS account pairs with', out)
        self.assertEqual(self.deletes(), [])

    def test_removes_data_then_metadata_in_passes(self):
        code, out = self.run_script('uninstall-salesforce.sh', 'Dev', '--yes')
        self.assertEqual(code, 0, out)
        s = self.read('sf.json')
        self.assertEqual(s['deactivated'], ['Patient_Care_Agent'])
        self.assertEqual(s['apex'], 5)
        with open(os.path.join(self.tmp, 'destructive.log')) as f:
            destructive = f.read().split('=====')
        first = ''.join(x for x in destructive if x.lstrip().startswith('PASS 1\n'))
        second = ''.join(x for x in destructive if x.lstrip().startswith('PASS 2\n'))
        self.assertGreater(first.count('PASS 1'), 5, 'one delete deploy per metadata type')
        # Fields and objects go after everything else has stopped deleting:
        # a field deploy that fails on a class still there upset every later
        # field and object delete of the run (first GitHub run, Dec 29).
        self.assertNotIn('<members>Patient_Vitals__c</members>', first + second)
        everything = ''.join(destructive)
        self.assertIn('<members>Patient_Vitals__c</members>', everything)
        self.assertLess(everything.rindex('<name>ApexClass</name>'), everything.index('<name>CustomObject</name>'))
        self.assertNotIn('<members>Asset</members>', first, 'a standard object is never deleted')
        self.assertNotIn('CaseOrigin', first)
        self.assertIn('<members>Patient_Care_Agent</members>', first)
        # The planner a published version leaves holds the Bot (Dec 3).
        self.assertIn('<members>Patient_Care_Agent_v1</members>', first)
        self.assertIn('<name>GenAiPlannerBundle</name>', first)
        self.assertIn('<members>DeviceApi</members>', second)
        self.assertNotIn('Patient_Portal_Agent', second, 'not found counts as gone')
        calls = self.calls()
        self.assertLess(calls.index("FROM Case WHERE"), calls.index('IsPortalEnabled = false'))
        self.assertLess(calls.index('IsPortalEnabled = false'), calls.index('for (List<Account>'))
        # A deactivated portal login keeps its nickname unless renamed (Dec 28).
        self.assertIn('u.CommunityNickname = ', calls)
        self.assertIn("IsActive = false AND CommunityNickname = 'monitored-person-", calls)
        # Deleted objects and fields must not wait in the org's recycle bin (Dec 28).
        self.assertIn('--purge-on-delete', calls)
        self.assertLess(calls.index('deploy start'), calls.rindex("Username LIKE 'portal-agent."))
        # The Apex goes in a file, so its answer is read (stdin made the CLI
        # prompt first and every step read as "no answer", Dec 3).
        self.assertIn('apex run --file', calls)
        self.assertIn('ran block 5', out)
        self.assertNotIn('did not finish', out)
        self.assertNotIn("ran ' + n", out, 'only debug lines print, not the echoed source')
        # emptyRecycleBin refuses an empty list, and a SOQL for loop hands one
        # over when nothing matches: only what was deleted is emptied (Dec 3).
        self.assertNotIn('emptyRecycleBin(rows)', calls)
        self.assertEqual(calls.count('if (!gone.isEmpty()) Database.emptyRecycleBin(gone);'), 3)
        # The layout and record types are reset first, never on the delete list.
        self.assertLess(calls.index('--metadata-dir'), calls.index('--post-destructive-changes'))
        with open(os.path.join(self.tmp, 'reset.log')) as f:
            reset = f.read()
        self.assertIn('<members>Asset-Asset Layout</members>', reset)
        self.assertIn('<members>Asset.Patient_Device</members>', reset)
        self.assertIn('<members>patientPortal</members>', reset, 'the site is taken offline before the delete')
        self.assertNotIn('RecordType', first)

    def test_the_portal_sites_leftovers_are_kept_and_the_run_finishes(self):
        # No API or Setup page deletes an Experience Cloud site (Dec 3), so what
        # it holds is listed as kept, and the run still succeeds (Vitaly's call).
        state = sf_state()
        stuck = [{'componentType': 'Network', 'fullName': 'patientPortal', 'problem': 'invalid parameter value'},
                 {'componentType': 'Bot', 'fullName': 'Patient_Portal_Agent', 'problem': 'setup object in use'},
                 {'componentType': 'DigitalExperience', 'fullName': 'site/patientPortal1.sfdc_cms__site/patientPortal1',
                  'problem': 'Cannot delete content of type sfdc_cms__site.'}]
        state['deploy_failures'] = [stuck, stuck]
        self.write('sf.json', state)
        code, out = self.run_script('uninstall-salesforce.sh', 'Dev', '--yes')
        self.assertEqual(code, 0, out)
        self.assertIn('kept with the offline patient portal site: 3 component(s)', out)
        self.assertIn('Network patientPortal', out)
        self.assertNotIn('partly uninstalled', out)

    def test_a_delete_reported_done_that_did_not_happen_is_named(self):
        # The deploy called the Integration app deleted, and it stayed (Dec 3).
        state = sf_state()
        state['listed'] = {'ExternalClientApplication': ['Cloud_Agentic_IoT_Integration']}
        self.write('sf.json', state)
        code, out = self.run_script('uninstall-salesforce.sh', 'Dev', '--yes')
        self.assertNotEqual(code, 0)
        self.assertIn('ExternalClientApplication Cloud_Agentic_IoT_Integration: reported deleted, but still in the org', out)

    def test_names_anything_else_salesforce_keeps_and_fails(self):
        state = sf_state()
        stuck = [{'componentType': 'Network', 'fullName': 'patientPortal', 'problem': 'invalid parameter value'},
                 {'componentType': 'ApexClass', 'fullName': 'DeviceApi', 'problem': 'This class is referenced elsewhere'}]
        state['deploy_failures'] = [stuck, stuck]
        self.write('sf.json', state)
        code, out = self.run_script('uninstall-salesforce.sh', 'Dev', '--yes')
        self.assertNotEqual(code, 0)
        self.assertIn('ApexClass DeviceApi: This class is referenced elsewhere', out)
        self.assertIn('partly uninstalled: the 1 component(s)', out)

    def test_a_deploy_refused_whole_is_not_taken_for_done(self):
        state = sf_state()
        state['deploy_failures'] = ['refused']
        self.write('sf.json', state)
        code, out = self.run_script('uninstall-salesforce.sh', 'Dev', '--yes')
        self.assertNotEqual(code, 0)
        self.assertIn('rollbackOnError must be true', out)

    def test_a_refusal_without_a_reason_shows_what_salesforce_answered(self):
        state = sf_state()
        state['deploy_failures'] = ['silent']
        self.write('sf.json', state)
        code, out = self.run_script('uninstall-salesforce.sh', 'Dev', '--yes')
        self.assertNotEqual(code, 0)
        self.assertIn('UNKNOWN_EXCEPTION', out)
        self.assertIn("Salesforce's answer to the delete deploy", out)


    def test_a_delete_deploy_that_failed_whole_deleted_nothing(self):
        # Scratch org, Dec 28: the uninstall printed "330 deleted" and almost
        # everything was still in the org.
        state = sf_state()
        state['deploy_failures'] = ['rolled back']
        self.write('sf.json', state)
        code, out = self.run_script('uninstall-salesforce.sh', 'Dev', '--yes')
        self.assertNotEqual(code, 0)
        self.assertIn('pass 1: 0 deleted', out)
        self.assertIn('failed as a whole, so nothing in it was deleted: UNKNOWN_EXCEPTION', out)
        self.assertIn("Salesforce's answer to the delete deploy", out)
        self.assertIn('partly uninstalled', out)

    def test_one_member_salesforce_chokes_on_is_named_and_the_rest_still_goes(self):
        # Scratch org, Dec 28: 28 fields failed together on a fault of one.
        state = sf_state()
        fault = {'fault': 'Cloud_Agentic_IoT_Integration_oauth'}
        state['deploy_failures'] = [fault, fault]
        self.write('sf.json', state)
        code, out = self.run_script('uninstall-salesforce.sh', 'Dev', '--yes')
        self.assertNotEqual(code, 0)
        self.assertIn('partly uninstalled: the 1 component(s)', out)
        self.assertIn('ExtlClntAppOauthSettings Cloud_Agentic_IoT_Integration_oauth: the delete deploy failed as a whole', out)

    def test_an_org_the_install_never_reached_is_done_not_refused(self):
        # Install test, Dec 27: the install stopped early, every component was
        # "not found", the CLI exited 1, and the uninstall called that a refusal.
        state = sf_state()
        state['deploy_failures'] = [[{'componentType': 'CustomObject', 'fullName': 'Patient_Vitals__c',
                                      'problem': 'No CustomObject named: Patient_Vitals__c found'},
                                     {'componentType': 'ApexClass', 'fullName': 'DeviceApi',
                                      'problem': 'No ApexClass named: DeviceApi found'},
                                     # Dec 28: some come without a component type.
                                     {'componentType': '', 'fullName': 'destructiveChangesPost.xml',
                                      'problem': 'No Bot named: Patient_Care_Agent found'}]]
        self.write('sf.json', state)
        code, out = self.run_script('uninstall-salesforce.sh', 'Dev', '--yes')
        self.assertEqual(code, 0, out)
        self.assertNotIn('refused', out)


class UninstallBothTest(UninstallBase):

    def test_plan_shows_both_sides_and_deletes_nothing(self):
        code, out = self.run_script('uninstall.sh', 'Dev', '--plan')
        self.assertEqual(code, 0, out)
        self.assertIn('[aws]', out)
        self.assertIn('[salesforce]', out)
        self.assertEqual(self.deletes(), [])

    def test_a_failing_plan_stops_both_sides(self):
        self.write('sf.json', sf_state(org_id='00D999999999999AAA'))
        code, out = self.run_script('uninstall.sh', 'Dev', '--yes')
        self.assertNotEqual(code, 0)
        self.assertIn('nothing was deleted', out)
        self.assertEqual(self.deletes(), [])

    def test_yes_runs_both_sides_and_reports_each(self):
        code, out = self.run_script('uninstall.sh', 'Dev', '--yes')
        self.assertEqual(code, 0, out)
        self.assertIn('[aws] ', out)
        self.assertIn('[salesforce] ', out)
        self.assertEqual(list(self.read('aws.json')['stacks']), ['cloud-agentic-iot-bootstrap-Dev'])
        self.assertEqual(self.read('sf.json')['apex'], 5)

    def test_never_prod(self):
        code, out = self.run_script('uninstall.sh', 'Prod', '--yes')
        self.assertNotEqual(code, 0)
        self.assertEqual(self.calls(), '')


if __name__ == '__main__':
    unittest.main()
