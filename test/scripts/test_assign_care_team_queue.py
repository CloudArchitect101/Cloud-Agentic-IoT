"""
Tests for scripts/assign-care-team-queue.sh: the user the install deploys as
(or another user, by username) becomes a member of Care_Team_Queue, once.

`sf` is a fake that answers from a small JSON state. Nothing touches a real org.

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
QUEUE_ID = '00G000000000001AAA'
ME = '005000000000001AAA'
NURSE = '005000000000002AAA'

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
    def answer(records):
        print(json.dumps({'result': {'totalSize': len(records), 'records': records}})); sys.exit(0)
    if args[:2] == ['org', 'display']:
        print(json.dumps({'result': {'username': 'admin@example.com'}})); sys.exit(0)
    if args[:2] == ['data', 'query']:
        q = opt('--query')
        if q.startswith('SELECT Id FROM Group WHERE'):
            assert "Type = 'Queue'" in q and "DeveloperName = 'Care_Team_Queue'" in q
            answer([{'Id': state['queue_id']}] if state.get('queue_id') else [])
        if q.startswith('SELECT Id FROM User WHERE'):
            assert 'IsActive = true' in q
            name = re.search(r"Username = '([^']+)'", q).group(1)
            answer([{'Id': state['users'][name]}] if name in state['users'] else [])
        if q.startswith('SELECT Id FROM GroupMember WHERE'):
            assert "GroupId = '%s'" % state['queue_id'] in q
            who = re.search(r"UserOrGroupId = '([^']+)'", q).group(1)
            answer([{'Id': 'x'}] if who in state['members'] else [])
    if args[:3] == ['data', 'create', 'record']:
        assert opt('--sobject') == 'GroupMember'
        values = dict(v.split('=', 1) for v in opt('--values').split())
        assert values['GroupId'] == state['queue_id']
        if state.get('create_fails'):
            print('Error: INSUFFICIENT_ACCESS'); sys.exit(1)
        state['members'].append(values['UserOrGroupId']); json.dump(state, open(path, 'w'))
        print('created'); sys.exit(0)
    sys.stderr.write('fake sf: unexpected call %s\n' % args); sys.exit(2)
    ''').lstrip()


class AssignCareTeamQueueTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp()
        self.repo = os.path.join(self.tmp, 'repo')
        os.makedirs(os.path.join(self.repo, 'scripts', 'lib'))
        shutil.copy(os.path.join(REPO, 'scripts', 'assign-care-team-queue.sh'), os.path.join(self.repo, 'scripts'))
        shutil.copy(os.path.join(REPO, 'scripts', 'lib', 'common.sh'), os.path.join(self.repo, 'scripts', 'lib'))
        self.state_dir = os.path.join(self.tmp, 'state')
        self.bin = os.path.join(self.tmp, 'bin')
        os.makedirs(self.state_dir)
        os.makedirs(self.bin)
        path = os.path.join(self.bin, 'sf')
        with open(path, 'w') as f:
            f.write(FAKE_SF)
        os.chmod(path, 0o755)
        self.state = {'queue_id': QUEUE_ID, 'users': {'admin@example.com': ME, 'nurse@example.com': NURSE}, 'members': []}

    def tearDown(self):
        shutil.rmtree(self.tmp)

    def run_script(self, *args):
        with open(os.path.join(self.state_dir, 'state.json'), 'w') as f:
            json.dump(self.state, f)
        open(os.path.join(self.state_dir, 'calls.log'), 'w').close()
        environ = {k: v for k, v in os.environ.items() if not k.startswith(('SF_', 'GITHUB_'))}
        environ.update({'PATH': self.bin + os.pathsep + environ['PATH'], 'FAKE_STATE': self.state_dir})
        result = subprocess.run(['bash', 'scripts/assign-care-team-queue.sh', *args], cwd=self.repo, env=environ,
                                capture_output=True, text=True, stdin=subprocess.DEVNULL)
        with open(os.path.join(self.state_dir, 'calls.log')) as f:
            calls = f.read().splitlines()
        with open(os.path.join(self.state_dir, 'state.json')) as f:
            state = json.load(f)
        return result, calls, state

    def creates(self, calls):
        return [c for c in calls if c.startswith('sf data create')]

    def test_needs_an_org(self):
        result, calls, _ = self.run_script()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('Name the org', result.stderr)
        self.assertEqual(calls, [])

    def test_puts_the_deploying_user_on_the_queue_once(self):
        result, _, state = self.run_script('test-org')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(state['members'], [ME])
        self.assertIn('admin@example.com is now on Care_Team_Queue', result.stdout)
        self.state = state
        result, calls, state = self.run_script('test-org')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(state['members'], [ME])
        self.assertIn('already on Care_Team_Queue', result.stdout)
        self.assertEqual(self.creates(calls), [])

    def test_another_user_by_username(self):
        result, calls, state = self.run_script('test-org', 'nurse@example.com')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(state['members'], [NURSE])
        self.assertFalse(any(c.startswith('sf org display') for c in calls))

    def test_refuses_a_username_that_could_change_the_query(self):
        result, calls, _ = self.run_script('test-org', "x' OR Username != '")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('is not a Salesforce username', result.stderr)
        self.assertEqual(calls, [])

    def test_no_queue_yet_is_a_note_with_the_rerun_not_a_failure(self):
        self.state['queue_id'] = None
        result, calls, _ = self.run_script('test-org')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('has no Care_Team_Queue yet', result.stdout)
        self.assertIn('run: scripts/assign-care-team-queue.sh test-org', result.stdout)
        self.assertEqual(self.creates(calls), [])

    def test_an_unknown_user_changes_nothing_and_fails(self):
        result, calls, _ = self.run_script('test-org', 'nobody@example.com')
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('no active user nobody@example.com', result.stderr)
        self.assertEqual(self.creates(calls), [])

    def test_a_refused_insert_says_how_to_do_it_by_hand(self):
        self.state['create_fails'] = True
        result, _, state = self.run_script('test-org')
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('Setup -> Queues -> Care Team Queue', result.stderr)
        self.assertEqual(state['members'], [])

    def test_the_queue_metadata_names_no_members_so_a_deploy_keeps_them(self):
        with open(os.path.join(REPO, 'force-app', 'main', 'default', 'queues', 'Care_Team_Queue.queue-meta.xml')) as f:
            xml = re.sub(r'<!--.*?-->', '', f.read(), flags=re.S)
        self.assertNotIn('<queueMembers>', xml)


if __name__ == '__main__':
    unittest.main()
