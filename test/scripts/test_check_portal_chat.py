"""
Tests for scripts/check-portal-chat.sh: the read-only check behind a missing
chat button on the patient portal.

`sf` and `curl` are fakes that answer from a small JSON state. Nothing touches
a real org, and the script never writes: the fake fails on any call that is
not a query or `org display`.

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
HOST = 'https://acme-dev-ed.develop.my.site.com'
# The site's name carries one more digit than its URL, as in a real org.
OWN = 'ESWPatientPortal1796194185724'
LEFTOVER = 'ESWPatientPortal1796193298881'

FAKE_SF = textwrap.dedent(r'''
    #!/usr/bin/env python3
    import json, os, sys
    d = os.environ['FAKE_STATE']
    state = json.load(open(os.path.join(d, 'state.json')))
    args = sys.argv[1:]
    open(os.path.join(d, 'calls.log'), 'a').write('sf ' + ' '.join(args) + '\n')
    def opt(name):
        return args[args.index(name) + 1] if name in args else None
    def answer(records):
        print(json.dumps({'result': {'totalSize': len(records), 'records': records}})); sys.exit(0)
    def fail():
        print(json.dumps({'status': 1, 'message': 'INVALID_TYPE'})); sys.exit(1)
    if args[:2] == ['org', 'display']:
        print(json.dumps({'result': {'id': '00Dg7000001AbCdEAK', 'instanceUrl': 'https://acme-dev-ed.develop.my.salesforce.com'}})); sys.exit(0)
    if args[:2] == ['data', 'query']:
        q = opt('--query')
        for key, records in state['answers'].items():
            if q.startswith(key):
                if records == 'error':
                    fail()
                answer(records)
        fail()
    sys.stderr.write('fake sf: unexpected call %s\n' % args); sys.exit(2)
    ''').lstrip()

FAKE_CURL = textwrap.dedent(r'''
    #!/usr/bin/env python3
    import json, os, sys
    d = os.environ['FAKE_STATE']
    state = json.load(open(os.path.join(d, 'state.json')))
    args = sys.argv[1:]
    open(os.path.join(d, 'calls.log'), 'a').write('curl ' + ' '.join(args) + '\n')
    if '-D' not in args:
        # The chat script itself: "<status> <content type>". With -L a
        # redirect is followed to the final answer.
        if '-sSL' in args and state.get('script_after_redirect'):
            sys.stdout.write(state['script_after_redirect']); sys.exit(0)
        sys.stdout.write(state['script']); sys.exit(0)
    headers = args[args.index('-D') + 1]
    if not any(a.startswith('Origin:') for a in args):
        # The chat site's own page: who may frame it.
        with open(headers, 'w') as f:
            f.write('HTTP/1.1 200\r\n')
            if state.get('frame_ancestors'):
                f.write("Content-Security-Policy: default-src 'self'; frame-ancestors %s; base-uri 'self'\r\n" % state['frame_ancestors'])
        sys.stdout.write('200'); sys.exit(0)
    with open(headers, 'w') as f:
        f.write('HTTP/1.1 %s\r\n' % state['config_status'])
        if state.get('allow_origin'):
            f.write('Access-Control-Allow-Origin: %s\r\n' % state['allow_origin'])
    sys.stdout.write(str(state['config_status']))
    ''').lstrip()


def healthy():
    return {
        'answers': {
            'SELECT Chat_Site_Url__c': [{'Chat_Site_Url__c': f'{HOST}/{OWN}', 'Scrt_Url__c': None,
                                         'Deployment_Name__c': 'Patient_Portal_Chat'}],
            'SELECT Site FROM EmbeddedServiceConfig': [{'Site': 'ESW_Patient_Portal_17961941857241'}],
            'SELECT Name, UrlPathPrefix FROM Site': [
                {'Name': 'ESW_Patient_Portal_17961941857241', 'UrlPathPrefix': OWN},
                {'Name': 'ESW_Patient_Portal_1796193298881', 'UrlPathPrefix': LEFTOVER}],
            'SELECT DeveloperName FROM Certificate': [{'DeveloperName': 'Patient_Portal_Chat'}],
            'SELECT Id FROM MessagingChannel': [{'Id': '0Mj000000000001'}],
            'SELECT Status FROM BotVersion': [{'Status': 'Inactive'}, {'Status': 'Active'}],
            'SELECT UrlPattern FROM CorsWhitelistEntry': [{'UrlPattern': HOST + '/'}],
        },
        'script': '200 application/javascript',
        'config_status': 200,
        'allow_origin': HOST,
        'frame_ancestors': 'acme-dev-ed.develop.my.salesforce.com acme-dev-ed.develop.my.site.com',
    }


class CheckPortalChatTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp()
        self.repo = os.path.join(self.tmp, 'repo')
        os.makedirs(os.path.join(self.repo, 'scripts', 'lib'))
        shutil.copy(os.path.join(REPO, 'scripts', 'check-portal-chat.sh'), os.path.join(self.repo, 'scripts'))
        shutil.copy(os.path.join(REPO, 'scripts', 'lib', 'common.sh'), os.path.join(self.repo, 'scripts', 'lib'))
        self.state_dir = os.path.join(self.tmp, 'state')
        self.bin = os.path.join(self.tmp, 'bin')
        os.makedirs(self.state_dir)
        os.makedirs(self.bin)
        for name, body in (('sf', FAKE_SF), ('curl', FAKE_CURL)):
            path = os.path.join(self.bin, name)
            with open(path, 'w') as f:
                f.write(body)
            os.chmod(path, 0o755)
        self.state = healthy()

    def tearDown(self):
        shutil.rmtree(self.tmp)

    def run_check(self, *args):
        with open(os.path.join(self.state_dir, 'state.json'), 'w') as f:
            json.dump(self.state, f)
        env = dict(os.environ, FAKE_STATE=self.state_dir, PATH=self.bin + os.pathsep + os.environ['PATH'])
        env.pop('GITHUB_ACTIONS', None)
        # scripts/install.sh runs the tests (via check.sh) with SF_TARGET_ORG set;
        # the script falls back to it, so the test must not inherit it.
        env.pop('SF_TARGET_ORG', None)
        return subprocess.run(['bash', os.path.join(self.repo, 'scripts', 'check-portal-chat.sh'), *args],
                              capture_output=True, text=True, env=env)

    def calls(self):
        path = os.path.join(self.state_dir, 'calls.log')
        return open(path).read().splitlines() if os.path.exists(path) else []

    def test_everything_in_place(self):
        result = self.run_check('my-org')
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertNotIn('MISSING', result.stdout)
        self.assertIn("deployment's own site", result.stdout)
        self.assertIn('published and answers', result.stdout)

    def test_only_reads(self):
        self.run_check('my-org')
        for call in self.calls():
            if call.startswith('sf '):
                self.assertTrue(call.startswith(('sf data query', 'sf org display')), call)

    def test_a_leftover_esw_site_is_caught_with_the_fix(self):
        # Dec 2: the URL named a site left over from a failed Save; the chat
        # script loaded but its frame was refused, so no button showed.
        self.state['answers']['SELECT Chat_Site_Url__c'][0]['Chat_Site_Url__c'] = f'{HOST}/{LEFTOVER}'
        result = self.run_check('my-org')
        self.assertEqual(result.returncode, 1)
        self.assertIn('MISSING', result.stdout)
        self.assertIn(f"scripts/set-portal-chat-url.sh my-org '{HOST}/{OWN}'", result.stdout)

    def test_without_the_deployment_record_more_than_one_esw_site_warns(self):
        self.state['answers']['SELECT Site FROM EmbeddedServiceConfig'] = 'error'
        result = self.run_check('my-org')
        self.assertIn('2 ESW sites exist', result.stderr)

    def test_the_visualforce_twin_of_the_esw_site_is_not_a_leftover(self):
        # Dec 4: every ESW site also lists <prefix>vforcesite; it is the same site.
        self.state['answers']['SELECT Site FROM EmbeddedServiceConfig'] = 'error'
        sites = [s for s in self.state['answers']['SELECT Name, UrlPathPrefix FROM Site'] if s['UrlPathPrefix'] == OWN]
        self.state['answers']['SELECT Name, UrlPathPrefix FROM Site'] = sites + [{'Name': 'twin', 'UrlPathPrefix': OWN + 'vforcesite'}]
        result = self.run_check('my-org')
        self.assertNotIn('ESW sites exist', result.stderr)
        self.assertIn("the org's only ESW site", result.stdout)

    def test_a_url_to_no_site_is_missing(self):
        self.state['answers']['SELECT Site FROM EmbeddedServiceConfig'] = 'error'
        self.state['answers']['SELECT Chat_Site_Url__c'][0]['Chat_Site_Url__c'] = f'{HOST}/ESWGone1'
        result = self.run_check('my-org')
        self.assertEqual(result.returncode, 1)
        self.assertIn('no such site', result.stdout)

    def test_an_unpublished_esw_site_is_caught(self):
        # Dec 2: the right site, but never published: the chat script was a 404.
        self.state['script'] = '404 text/html'
        result = self.run_check('my-org')
        self.assertEqual(result.returncode, 1)
        self.assertIn('the chat script', result.stdout)
        self.assertIn('Builder -> Publish', result.stdout)
        script_call = [c for c in self.calls() if c.startswith('curl ') and '-D' not in c][0]
        self.assertIn(f'{HOST}/{OWN}/assets/js/bootstrap.min.js', script_call)

    def test_a_redirect_to_the_chat_script_is_followed(self):
        # Dec 4: a new org's ESW site answered 307 first; the chat loaded fine.
        self.state['script'] = '307 '
        self.state['script_after_redirect'] = '200 application/javascript'
        result = self.run_check('my-org')
        self.assertIn('the chat site serves the chat script', result.stdout)
        self.assertNotIn('MISSING  the chat script', result.stdout)

    def test_a_chat_site_that_refuses_the_portal_frame_is_caught_with_the_fix(self):
        # Dec 2: the right site, published, but its Trusted Domains for Inline
        # Frames held only Salesforce's own domains, so the chat frame was refused.
        self.state['frame_ancestors'] = ('acme-dev-ed.develop.my.salesforce.com *.acme-dev-ed.develop.my.salesforce.com '
                                         'acme-dev-ed--c.develop.vf.force.com')
        result = self.run_check('my-org')
        self.assertEqual(result.returncode, 1)
        self.assertIn('Trusted Domains for Inline Frames -> Add Domain -> acme-dev-ed.develop.my.site.com', result.stdout)
        frame_call = [c for c in self.calls() if c.startswith('curl ') and '-D' in c and 'Origin:' not in c][0]
        self.assertIn(f'{HOST}/{OWN}/', frame_call)

    def test_a_chat_site_without_a_frame_list_is_fine(self):
        self.state['frame_ancestors'] = None
        result = self.run_check('my-org')
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertIn('can be framed by the portal', result.stdout)

    def test_blank_chat_url_names_the_script(self):
        self.state['answers']['SELECT Chat_Site_Url__c'][0]['Chat_Site_Url__c'] = None
        result = self.run_check('my-org')
        self.assertEqual(result.returncode, 1)
        self.assertIn('scripts/set-portal-chat-url.sh my-org', result.stdout)

    def test_missing_cors_entry(self):
        self.state['answers']['SELECT UrlPattern FROM CorsWhitelistEntry'] = [{'UrlPattern': 'https://other.example.com'}]
        result = self.run_check('my-org')
        self.assertEqual(result.returncode, 1)
        self.assertIn(f'CORS entry {HOST}', result.stdout)

    def test_unpublished_deployment(self):
        self.state['config_status'] = 404
        result = self.run_check('my-org')
        self.assertEqual(result.returncode, 1)
        self.assertIn('Publish', result.stdout)

    def test_config_answered_without_the_portal_origin(self):
        self.state['allow_origin'] = None
        result = self.run_check('my-org')
        self.assertEqual(result.returncode, 1)
        self.assertIn('(CORS)', result.stdout)

    def test_config_asked_from_the_portal_origin_with_the_15_character_org_id(self):
        self.run_check('my-org')
        curl = [c for c in self.calls() if c.startswith('curl ') and 'Origin:' in c][0]
        self.assertIn(f'Origin: {HOST}', curl)
        self.assertIn('orgId=00Dg7000001AbCd&', curl)
        self.assertIn('https://acme-dev-ed.develop.my.salesforce-scrt.com/embeddedservice/v1/embedded-service-config', curl)

    def test_inactive_agent(self):
        self.state['answers']['SELECT Status FROM BotVersion'] = [{'Status': 'Inactive'}]
        result = self.run_check('my-org')
        self.assertEqual(result.returncode, 1)
        self.assertIn('Activate', result.stdout)

    def test_a_query_salesforce_refuses_is_not_a_failure(self):
        self.state['answers']['SELECT DeveloperName FROM Certificate'] = 'error'
        result = self.run_check('my-org')
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertIn('could not check: certificate', result.stdout)

    def test_needs_an_org(self):
        result = self.run_check()
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.calls(), [])


if __name__ == '__main__':
    unittest.main()
