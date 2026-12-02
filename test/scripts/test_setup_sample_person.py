"""
Tests for scripts/setup-sample-person.sh: your role, the sample Person
Account, its Customer Community login and that login's permission sets.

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
SCRIPT = os.path.join(REPO, 'scripts', 'setup-sample-person.sh')
ORG_ID = '00DAB000001xYzAEAU'
USER = 'monitored-person.00dab000001xyza@example.com'
EMAIL = 'me+monitored-person@example.com'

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
    def save():
        json.dump(state, open(path, 'w'))
    def answer(records):
        print(json.dumps({'result': {'totalSize': len(records), 'records': records}})); sys.exit(0)
    def values():
        return dict(re.findall(r"(\w+)='([^']*)'", opt('--values')))
    if args[:2] == ['org', 'display']:
        print(json.dumps({'result': {'username': 'me@example.com', 'id': state['org_id']}})); sys.exit(0)
    if args[:2] == ['data', 'query']:
        q = opt('--query')
        if q.startswith('SELECT Id, UserRoleId'):
            role = state['my_role']
            answer([{'Id': '005ME', 'UserRoleId': role, 'UserRole': {'Name': role} if role else None,
                     'Email': state.get('my_email', 'me@example.com'), 'TimeZoneSidKey': 'America/Vancouver', 'LocaleSidKey': 'en_CA',
                     'EmailEncodingKey': 'UTF-8', 'LanguageLocaleKey': 'en_US'}])
        if q.startswith('SELECT Id FROM UserRole'):
            assert "DeveloperName = 'Care_Team_Administrator'" in q
            answer([{'Id': '00EROLE'}] if state['role_deployed'] else [])
        if q.startswith('SELECT Id FROM RecordType') and 'IsPersonType = false' in q:
            answer([{'Id': '012BUSINESS'}] if state.get('business_type', True) else [])
        if q.startswith('SELECT Id FROM Account WHERE Name'):
            name = re.search(r"Name = '([^']+)'", q).group(1)
            answer([{'Id': a['Id']} for a in state.get('business', []) if a['Name'] == name])
        if q.startswith('SELECT Id FROM RecordType'):
            assert 'IsPersonType = true' in q
            if state.get('person_query_fails'):
                sys.exit(1)
            answer([{'Id': '012PERSON'}] if state['person_accounts'] else [])
        if q.startswith('SELECT Id, PersonContactId FROM Account'):
            email = re.search(r"PersonEmail = '([^']+)'", q).group(1)
            answer([{'Id': a['Id'], 'PersonContactId': a['ContactId']} for a in state['accounts'] if a['PersonEmail'] == email])
        if q.startswith('SELECT Id, Username FROM User WHERE ContactId'):
            cid = re.search(r"ContactId = '([^']+)'", q).group(1)
            answer([{'Id': u['Id'], 'Username': u['Username']} for u in state['users'] if u['ContactId'] == cid])
        if q.startswith('SELECT Id FROM User WHERE Username'):
            name = re.search(r"Username = '([^']+)'", q).group(1)
            answer([{'Id': u['Id']} for u in state['users'] if u['Username'] == name])
        if q.startswith('SELECT Id FROM Profile'):
            answer([{'Id': '00eCOMMUNITY'}] if state['community_profile'] else [])
        if q.startswith('SELECT Id FROM PermissionSet WHERE'):
            name = re.search(r"Name = '([^']+)'", q).group(1)
            answer([{'Id': 'x'}] if name in state['permsets'] else [])
        if q.startswith('SELECT Id FROM PermissionSetAssignment'):
            name = re.search(r"PermissionSet.Name = '([^']+)'", q).group(1)
            who = re.search(r"AssigneeId = '([^']+)'", q).group(1)
            answer([{'Id': 'x'}] if who in state['assigned'].get(name, []) else [])
        sys.stderr.write('fake sf: unexpected query ' + q + '\n'); sys.exit(2)
    if args[:3] == ['data', 'update', 'record']:
        assert opt('--sobject') == 'User' and opt('--record-id') == '005ME'
        state['my_role'] = values()['UserRoleId']; save(); sys.exit(0)
    if args[:3] == ['data', 'create', 'record']:
        v = values()
        if opt('--sobject') == 'Account' and 'Name' in v:
            state.setdefault('business', []).append({'Id': '001BIZ', 'Name': v['Name'], 'values': v})
        elif opt('--sobject') == 'Account':
            assert v['RecordTypeId'] == '012PERSON'
            state['accounts'].append({'Id': '001NEW', 'ContactId': '003NEW', 'PersonEmail': v['PersonEmail'], 'values': v})
        else:
            assert opt('--sobject') == 'User'
            if not state['my_role']:
                print('portal account owner must have a role'); sys.exit(1)
            if not state.get('ootb_profiles'):
                print('Error (1): To create or update users for this profile, go to Setup > Digital Experiences > Settings and '
                      'select Allow using standard external profiles for self-registration, user creation, and login.: Profile ID')
                sys.exit(1)
            state['users'].append({'Id': '005NEW', 'Username': v['Username'], 'ContactId': v['ContactId'], 'values': v})
        save(); sys.exit(0)
    if args[:3] == ['project', 'deploy', 'start']:
        src = opt('--metadata-dir')
        state.setdefault('deploys', []).append({
            'package': open(os.path.join(src, 'package.xml')).read(),
            'settings': open(os.path.join(src, 'settings', 'Communities.settings')).read()})
        if not state.get('settings_deploy_fails'):
            state['ootb_profiles'] = True
        save(); sys.exit(1 if state.get('settings_deploy_fails') else 0)
    if args[:3] == ['org', 'assign', 'permset']:
        user = next(u for u in state['users'] if u['Username'] == opt('--on-behalf-of'))
        state['assigned'].setdefault(opt('--name'), []).append(user['Id']); save(); sys.exit(0)
    if args[:2] == ['apex', 'run']:
        state.setdefault('apex', []).append(sys.stdin.read()); save(); sys.exit(0)
    sys.stderr.write('fake sf: unexpected call\n'); sys.exit(2)
    ''').lstrip()


class SetupSamplePersonTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp()
        self.bin = os.path.join(self.tmp, 'bin')
        self.state_dir = os.path.join(self.tmp, 'state')
        os.makedirs(self.bin)
        os.makedirs(self.state_dir)
        path = os.path.join(self.bin, 'sf')
        with open(path, 'w') as f:
            f.write(FAKE_SF)
        os.chmod(path, 0o755)
        self.state = {
            'org_id': ORG_ID, 'my_role': None, 'role_deployed': True, 'person_accounts': True,
            'community_profile': True, 'accounts': [], 'users': [],
            'permsets': ['Patient_Portal_User', 'AWS_IoT_Relay_Callers'], 'assigned': {},
        }

    def tearDown(self):
        shutil.rmtree(self.tmp)

    def run_script(self, *args, save=True, **extra):
        if save:
            with open(os.path.join(self.state_dir, 'state.json'), 'w') as f:
                json.dump(self.state, f)
        open(os.path.join(self.state_dir, 'calls.log'), 'w').close()
        environ = {k: v for k, v in os.environ.items() if not k.startswith(('SF_', 'SAMPLE_', 'GITHUB_'))}
        environ.update({'PATH': self.bin + os.pathsep + environ['PATH'], 'FAKE_STATE': self.state_dir})
        environ.update(extra)
        result = subprocess.run(['bash', SCRIPT, *(args or ('test-me',))], env=environ,
                                capture_output=True, text=True, stdin=subprocess.DEVNULL)
        with open(os.path.join(self.state_dir, 'calls.log')) as f:
            calls = f.read().splitlines()
        with open(os.path.join(self.state_dir, 'state.json')) as f:
            state = json.load(f)
        return result, calls, state

    def test_needs_an_org(self):
        result, _, _ = self.run_script('')
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('Name the org', result.stderr)

    def test_a_new_org_gets_the_role_the_account_its_login_and_both_sets(self):
        result, calls, state = self.run_script()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(state['my_role'], '00EROLE')
        [account] = state['accounts']
        self.assertEqual(account['PersonEmail'], EMAIL)
        self.assertEqual((account['values']['FirstName'], account['values']['LastName']), ('Test', 'Monitored Person'))
        [user] = state['users']
        self.assertEqual(user['Username'], USER)
        self.assertEqual(user['ContactId'], '003NEW')
        self.assertEqual(user['values']['ProfileId'], '00eCOMMUNITY')
        self.assertEqual(user['values']['Email'], EMAIL)
        self.assertEqual(state['assigned'], {'Patient_Portal_User': ['005NEW'], 'AWS_IoT_Relay_Callers': ['005NEW']})
        # The role comes before the login: Salesforce refuses a portal user otherwise.
        role = next(i for i, c in enumerate(calls) if c.startswith('sf data update record'))
        login = next(i for i, c in enumerate(calls) if c.startswith('sf data create record') and '--sobject User' in c)
        self.assertLess(role, login)
        # No password email and no password: scenario 7 sets it at first sign-in.
        self.assertNotIn('apex', state)
        self.assertNotIn('Password', ' '.join(calls))
        self.assertIn('its portal username is ' + USER, result.stdout)
        self.assertIn('scenario 7', result.stdout)

    def test_makes_the_business_account_for_the_internal_device_once(self):
        # Dec 2: the Internal Device's Account is the business account
        # Cloud Architect 101 (the Asset lookup filter lists no Person Account for it).
        result, calls, state = self.run_script()
        self.assertEqual(result.returncode, 0, result.stderr)
        [business] = state['business']
        self.assertEqual(business['values'], {'RecordTypeId': '012BUSINESS', 'Name': 'Cloud Architect 101'})
        self.assertIn('created the business account Cloud Architect 101', result.stdout)
        result, calls, state = self.run_script(save=False)
        self.assertEqual(len(state['business']), 1)
        self.assertIn('the business account Cloud Architect 101 exists', result.stdout)

    def test_the_business_account_needs_neither_the_role_nor_person_accounts(self):
        self.state.update(role_deployed=False, person_accounts=False, business_type=False)
        result, _, state = self.run_script()
        self.assertEqual(result.returncode, 0, result.stderr)
        # No business record type (an org without Person Accounts): Name alone.
        self.assertEqual([b['values'] for b in state['business']], [{'Name': 'Cloud Architect 101'}])

    def test_a_second_run_changes_nothing(self):
        self.run_script()
        result, calls, state = self.run_script(save=False)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(len(state['accounts']), 1)
        self.assertEqual(len(state['users']), 1)
        self.assertEqual(state['assigned'], {'Patient_Portal_User': ['005NEW'], 'AWS_IoT_Relay_Callers': ['005NEW']})
        for c in calls:
            self.assertFalse(c.startswith(('sf data create', 'sf data update', 'sf org assign', 'sf apex')), c)
        self.assertIn('already have the role', result.stdout)
        self.assertIn('already holds Patient_Portal_User', result.stdout)

    def test_a_role_you_already_have_is_kept(self):
        self.state['my_role'] = '00EOTHER'
        result, calls, state = self.run_script()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(state['my_role'], '00EOTHER')
        self.assertFalse(any(c.startswith('sf data update') for c in calls))
        self.assertEqual(len(state['users']), 1)

    def test_without_person_accounts_it_says_what_to_turn_on(self):
        self.state['person_accounts'] = False
        result, _, state = self.run_script()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(state['accounts'], [])
        self.assertIn('Person Accounts are not on', result.stdout)
        self.assertIn('scripts/setup-sample-person.sh test-me', result.stdout)
        # A query the org refuses reads the same way, not as a crash.
        self.state['person_query_fails'] = True
        result, _, _ = self.run_script()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('Person Accounts are not on', result.stdout)

    def test_without_the_role_deployed_it_makes_nothing(self):
        self.state['role_deployed'] = False
        result, _, state = self.run_script()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIsNone(state['my_role'])
        self.assertEqual(state['accounts'], [])
        self.assertIn('no role Care_Team_Administrator', result.stderr)

    def test_without_a_community_licence_the_account_waits_for_its_login(self):
        self.state['community_profile'] = False
        result, _, state = self.run_script()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(len(state['accounts']), 1)
        self.assertEqual(state['users'], [])
        self.assertIn('Digital Experiences', result.stdout)
        self.state = state
        self.state['community_profile'] = True
        result, _, state = self.run_script()
        self.assertEqual(len(state['accounts']), 1)
        self.assertEqual(len(state['users']), 1)

    def test_a_missing_permission_set_is_named_and_the_other_assigned(self):
        self.state['permsets'] = ['Patient_Portal_User']
        result, _, state = self.run_script()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(state['assigned'], {'Patient_Portal_User': ['005NEW']})
        self.assertIn('no AWS_IoT_Relay_Callers yet', result.stderr)

    def test_an_email_of_your_choice_and_a_plus_address_of_yours(self):
        result, _, state = self.run_script(SAMPLE_PERSON_EMAIL='me+other@example.com')
        self.assertEqual(state['accounts'][0]['PersonEmail'], 'me+other@example.com')
        # Your own plus address is not stacked: me+admin@ gives me+monitored-person@.
        self.state['my_email'] = 'me+admin@example.com'
        _, _, state = self.run_script()
        self.assertEqual(state['accounts'][0]['PersonEmail'], EMAIL)

    def test_labels_stay_generic(self):
        with open(SCRIPT) as f:
            text = f.read()
        self.assertNotRegex(text, r"(FIRST|LAST)=.*[Pp]atient")

    def test_allows_standard_external_profiles_before_the_first_login(self):
        # Dec 2, first real run: a new org refused the Customer Community user
        # until Digital Experiences > Settings allowed standard external profiles.
        result, calls, state = self.run_script()
        self.assertEqual(result.returncode, 0, result.stderr)
        [deploy] = state['deploys']
        self.assertIn('<members>Communities</members><name>Settings</name>', deploy['package'])
        self.assertIn('<enableOotbProfExtUserOpsEnable>true</enableOotbProfExtUserOpsEnable>', deploy['settings'])
        settings = next(i for i, c in enumerate(calls) if c.startswith('sf project deploy start'))
        login = next(i for i, c in enumerate(calls) if c.startswith('sf data create record') and '--sobject User' in c)
        self.assertLess(settings, login)
        self.assertIn('NoTestRun', calls[settings])
        # Once the login exists nothing is deployed again.
        _, calls, _ = self.run_script(save=False)
        self.assertFalse(any(c.startswith('sf project deploy') for c in calls))

    def test_names_the_setup_switch_when_the_setting_cannot_be_deployed(self):
        self.state['settings_deploy_fails'] = True
        result, _, state = self.run_script()
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(state['users'], [])
        self.assertEqual(len(state['accounts']), 1)
        self.assertIn('Allow using standard external profiles', result.stderr)
        self.assertIn('run: scripts/setup-sample-person.sh test-me', result.stderr)
        # The next run, with the switch on, makes the login on the same account.
        self.state = state
        self.state['settings_deploy_fails'] = False
        result, _, state = self.run_script()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(len(state['accounts']), 1)
        self.assertEqual(len(state['users']), 1)


if __name__ == '__main__':
    unittest.main()
