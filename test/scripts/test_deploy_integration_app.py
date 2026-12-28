"""
scripts/deploy-integration-app.sh: the Integration External Client App from
salesforce-templates/integration-app/, deployed once, its policy once
Device_Integration exists. `sf` is a fake; nothing touches a real org.
"""
import json
import os
import shutil
import subprocess
import tempfile
import textwrap
import unittest

REPO = os.path.abspath(os.path.join(os.path.dirname(__file__), '..', '..'))
APP = 'Cloud_Agentic_IoT_Integration'
SRC = os.path.join(REPO, 'salesforce-templates', 'integration-app')

FAKE_SF = textwrap.dedent(r'''
    #!/usr/bin/env python3
    import json, os, shutil, sys
    d = os.environ['FAKE_STATE']
    state = json.load(open(os.path.join(d, 'state.json')))
    args = sys.argv[1:]
    open(os.path.join(d, 'calls.log'), 'a').write(' '.join(args) + '\n')
    def opt(name):
        return args[args.index(name) + 1] if name in args else None
    if args[:3] == ['org', 'list', 'metadata']:
        if state.get('org_down'):
            sys.exit(1)
        apps = [{'fullName': a} for a in state['apps']]
        # The CLI answers one object, not a list, when there is only one.
        print(json.dumps({'result': apps[0] if len(apps) == 1 else apps})); sys.exit(0)
    if args[:3] == ['org', 'display', 'user']:
        # Some CLI versions (2.145.6 on Dec 3) leave the email out, so it must not be relied on.
        print(json.dumps({'result': {'username': 'admin@example.com'}})); sys.exit(0)
    if args[:2] == ['org', 'display']:
        print(json.dumps({'result': {'username': 'admin@example.com', 'id': '00D000000000001'}})); sys.exit(0)
    if args[:2] == ['data', 'query'] and 'FROM User' in opt('--query'):
        assert "Username = 'admin@example.com'" in opt('--query'), opt('--query')
        email = state.get('email')
        records = [{'Email': email}] if email is not None else []
        print(json.dumps({'result': {'totalSize': len(records), 'records': records}})); sys.exit(0)
    if args[:2] == ['data', 'query']:
        print(json.dumps({'result': {'totalSize': 1 if state['has_set'] else 0}})); sys.exit(0)
    if args[:3] == ['project', 'deploy', 'start']:
        package = open(os.path.join(opt('--metadata-dir'), 'package.xml')).read()
        if state.get('oauth_off') and 'Policies' in package:
            # A new org, before the app's OAuth is on in Setup (scratch org, Dec 28).
            sys.stderr.write('The OAuth settings are missing for this external client app.\n'); sys.exit(1)
        shutil.copytree(opt('--metadata-dir'), os.path.join(d, 'deployed'), dirs_exist_ok=True)
        sys.exit(0)
    sys.stderr.write('fake sf: unexpected call\n'); sys.exit(2)
    ''').lstrip()


class DeployIntegrationAppTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, self.tmp)
        self.state_dir = os.path.join(self.tmp, 'state')
        self.bin = os.path.join(self.tmp, 'bin')
        os.makedirs(self.state_dir)
        os.makedirs(self.bin)
        sf = os.path.join(self.bin, 'sf')
        with open(sf, 'w') as f:
            f.write(FAKE_SF)
        os.chmod(sf, 0o755)
        self.state = {'apps': [], 'has_set': False, 'email': 'admin@example.com'}

    def run_script(self, *extra):
        with open(os.path.join(self.state_dir, 'state.json'), 'w') as f:
            json.dump(self.state, f)
        env = dict(os.environ, PATH=self.bin + os.pathsep + os.environ['PATH'], FAKE_STATE=self.state_dir)
        return subprocess.run(['bash', os.path.join(REPO, 'scripts', 'deploy-integration-app.sh'), 'my-org', *extra],
                              env=env, capture_output=True, text=True, stdin=subprocess.DEVNULL)

    def deployed(self):
        root = os.path.join(self.state_dir, 'deployed')
        if not os.path.isdir(root):
            return None
        return sorted(os.path.relpath(os.path.join(p, f), root) for p, _, fs in os.walk(root) for f in fs)

    def calls(self):
        return open(os.path.join(self.state_dir, 'calls.log')).read().splitlines()

    def test_a_new_org_gets_the_app_and_oauth_and_the_policy_waits(self):
        result = self.run_script()
        self.assertEqual(result.returncode, 0, result.stderr)
        # Only the app: a new org refuses OAuth settings without the global
        # OAuth settings file ("Enter an OAuth link ..."), so OAuth is set in Setup.
        self.assertEqual(self.deployed(), ['externalClientApps/%s.eca' % APP, 'package.xml'])
        package = open(os.path.join(self.state_dir, 'deployed', 'package.xml')).read()
        self.assertIn('<members>%s</members><name>ExternalClientApplication</name>' % APP, package)
        self.assertNotIn('Policies', package)
        self.assertNotIn('ExtlClntAppOauthSettings', package)
        self.assertIn('waits for Device_Integration', result.stdout)

    def test_the_app_gets_the_deploying_users_email_as_its_contact(self):
        # A new org refuses the app without one: "Enter a valid contact email address."
        self.state['email'] = 'owner.name+iot@example.co.uk'
        result = self.run_script()
        self.assertEqual(result.returncode, 0, result.stderr)
        eca = open(os.path.join(self.state_dir, 'deployed', 'externalClientApps', '%s.eca' % APP)).read()
        self.assertIn('<contactEmail>owner.name+iot@example.co.uk</contactEmail>', eca)
        self.assertLess(eca.index('<contactEmail>'), eca.index('<description>'))
        self.assertEqual(eca.count('<description>'), 1)
        self.assertNotIn('<contactEmail>', self.read_template())

    def test_no_usable_email_stops_before_anything_deploys(self):
        for bad in (None, '', 'not-an-email', 'a@b', 'x<y>@example.com'):
            self.state['email'] = bad
            result = self.run_script()
            self.assertNotEqual(result.returncode, 0, bad)
            self.assertIn('contact email', result.stderr + result.stdout, bad)
            self.assertIsNone(self.deployed(), bad)

    def test_an_existing_app_needs_no_email(self):
        self.state.update(apps=[APP], has_set=True, email=None)
        result = self.run_script()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertFalse([c for c in self.calls() if 'FROM User' in c])

    def read_template(self):
        with open(os.path.join(SRC, 'externalClientApps', '%s.eca' % APP)) as f:
            return f.read()

    def test_after_the_deploy_the_policy_goes_in_and_the_existing_app_is_left_alone(self):
        self.state.update(apps=[APP], has_set=True)
        result = self.run_script()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.deployed(), ['extlClntAppOauthPolicies/%s_oauthPlcy.ecaOauthPlcy' % APP, 'package.xml'])

    def test_an_app_made_in_setup_among_others_is_found(self):
        self.state.update(apps=['Other_App', APP], has_set=False)
        result = self.run_script()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIsNone(self.deployed())
        self.assertFalse([c for c in self.calls() if c.startswith('project deploy')])

    def test_a_new_org_with_the_set_gets_the_app_then_the_policy_each_in_its_own_deploy(self):
        self.state['has_set'] = True
        result = self.run_script()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(len([c for c in self.calls() if c.startswith('project deploy')]), 2)
        self.assertEqual(self.deployed(), ['externalClientApps/%s.eca' % APP,
                                           'extlClntAppOauthPolicies/%s_oauthPlcy.ecaOauthPlcy' % APP, 'package.xml'])

    def test_a_refused_policy_does_not_take_the_app_with_it(self):
        # Sent together, Salesforce made neither (scratch org, Dec 28).
        self.state.update(has_set=True, oauth_off=True)
        result = self.run_script()
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.deployed(), ['externalClientApps/%s.eca' % APP, 'package.xml'])
        self.assertIn('turn the app\'s OAuth on in Setup', result.stderr + result.stdout)

    def test_dry_run_and_an_org_that_does_not_answer(self):
        self.run_script('--dry-run')
        self.assertIn('--dry-run', [c for c in self.calls() if c.startswith('project deploy')][0])
        shutil.rmtree(os.path.join(self.state_dir, 'deployed'))
        self.state['org_down'] = True
        result = self.run_script()
        self.assertNotEqual(result.returncode, 0)
        self.assertIsNone(self.deployed())


class TemplatesTest(unittest.TestCase):
    def read(self, path):
        with open(os.path.join(SRC, path)) as f:
            return f.read()

    def test_no_secret_certificate_or_global_oauth_settings_in_the_repo(self):
        # Consumer key, secret and JWT certificate stay in Setup (see README there).
        for root, _, files in os.walk(SRC):
            for name in files:
                with open(os.path.join(root, name)) as f:
                    text = f.read()
                self.assertNotIn('<consumerKey>', text, name)
                self.assertNotIn('<consumerSecret>', text, name)
                self.assertNotIn('<certificate>', text, name)
                self.assertFalse(name.endswith('.ecaGlblOauth'), name)

    def test_the_policy_admits_only_device_integration(self):
        policy = self.read('extlClntAppOauthPolicies/%s_oauthPlcy.ecaOauthPlcy' % APP)
        self.assertIn('<permittedUsersPolicyType>AdminApprovedPreAuthorized</permittedUsersPolicyType>', policy)
        self.assertIn('<commaSeparatedPermissionSet>Device_Integration</commaSeparatedPermissionSet>', policy)
        self.assertTrue(os.path.exists(os.path.join(REPO, 'force-app/main/default/permissionsets/Device_Integration.permissionset-meta.xml')))

    def test_no_oauth_settings_file_to_deploy(self):
        self.assertFalse(os.path.exists(os.path.join(SRC, 'extlClntAppOauthSettings')))

    def test_the_setup_step_turns_oauth_on_with_api_and_refresh_token_scopes(self):
        for path in ('scripts/install.sh', 'docs/INSTALL.md'):
            with open(os.path.join(REPO, path)) as f:
                text = f.read()
            for words in ('Enable OAuth', 'Manage user data via APIs (api)',
                          'Perform requests at any time (refresh_token, offline_access)',
                          'Enable JWT Bearer Flow', 'http://localhost:1717/OauthRedirect'):
                self.assertIn(words, text, path)


if __name__ == '__main__':
    unittest.main()
