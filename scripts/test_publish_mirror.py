"""Run the real publish step against small local git repositories (#8190)."""
import base64
import importlib.util
import os
import pathlib
import subprocess
import tempfile
import unittest
from unittest import mock

ROOT = pathlib.Path(__file__).resolve().parents[1]
_SPEC = importlib.util.spec_from_file_location('publish_mirror', ROOT / 'scripts/publish_mirror.py')
pm = importlib.util.module_from_spec(_SPEC)
_SPEC.loader.exec_module(pm)

# The copy itself is tested in test_consumer_mirror.py; this stand-in needs no rsync.
COPY = '''import pathlib, shutil, sys
source, target = map(pathlib.Path, sys.argv[1:])
shutil.rmtree(target, ignore_errors=True)
shutil.copytree(source, target, ignore=shutil.ignore_patterns('.git', 'apps'))
'''


def git(folder, *arguments):
    return subprocess.run(['git', '-C', str(folder), *arguments], check=True, capture_output=True, text=True).stdout.strip()


class Publish(unittest.TestCase):
    def setUp(self):
        scratch = tempfile.TemporaryDirectory(ignore_cleanup_errors=True)
        self.addCleanup(scratch.cleanup)
        self.root = pathlib.Path(scratch.name).resolve()
        self.app = self.repository('app', {'src/a.js': 'app'})
        self.main = self.repository('main', {'AGENTS.md': 'guide 1', 'scripts/consumer_mirror.py': COPY})
        self.source = self.root / 'source'
        subprocess.run(['git', 'clone', '-q', str(self.root / 'main.git'), str(self.source)], check=True, capture_output=True)
        self.lines, self.runs = [], 0

    def repository(self, name, files):
        """A bare repository and a working copy that a person pushes from."""
        subprocess.run(['git', 'init', '-q', '--bare', '-b', 'main', str(self.root / f'{name}.git')], check=True)
        work = self.root / f'{name}-work'
        subprocess.run(['git', 'init', '-q', '-b', 'main', str(work)], check=True)
        git(work, 'remote', 'add', 'origin', str(self.root / f'{name}.git'))
        for key, value in (('user.name', 'A Person'), ('user.email', 'person@example.invalid'), ('core.autocrlf', 'false')):
            git(work, 'config', key, value)
        self.person(work, files)
        return work

    def person(self, work, files):
        if git(work, 'ls-remote', 'origin', 'main'):
            git(work, 'pull', '-q', '--rebase', 'origin', 'main')
        for name, text in files.items():
            (work / name).parent.mkdir(parents=True, exist_ok=True)
            (work / name).write_text(text, encoding='utf-8')
        git(work, 'add', '-A')
        git(work, 'commit', '-q', '-m', 'work')
        git(work, 'push', '-q', 'origin', 'HEAD:main')
        return git(work, 'rev-parse', 'HEAD')

    def publish(self, **options):
        self.runs += 1
        self.target = self.root / f'target{self.runs}'
        return pm.publish(self.source, self.target, str(self.root / 'app.git'), log=self.lines.append, **options)

    def show(self, name):
        return git(self.root / 'app.git', 'show', f'main:{name}')

    def label(self):
        return git(self.root / 'app.git', 'log', '-1', '--format=%an %s', 'main')

    def before_push(self, action, times):
        """Do something the moment before a push, the first `times` times."""
        real, done = pm.still_newest, []

        def checked(source, commit):
            answer = real(source, commit)
            if len(done) < times:
                done.append(1)
                action(len(done))
            return answer
        return mock.patch.object(pm, 'still_newest', checked)

    def test_names_the_exact_source_and_makes_no_empty_commit(self):
        self.assertEqual(self.publish(), 'published')
        newest = git(self.main, 'rev-parse', 'HEAD')
        self.assertEqual(self.label(), f'shared-db-sync[bot] chore: sync shared-db @ popcre/shared-db@{newest}')
        self.assertEqual((self.show('shared-db/AGENTS.md'), self.show('src/a.js')), ('guide 1', 'app'))
        self.assertEqual(self.publish(), 'unchanged')

    def test_never_overwrites_newer_copy(self):
        self.publish()
        old = git(self.source, 'rev-parse', 'HEAD')
        self.person(self.main, {'AGENTS.md': 'guide 2'})
        self.publish()
        self.person(self.app, {'src/a.js': 'app 2'})
        git(self.source, 'checkout', '-q', '-f', '--detach', old)
        self.assertEqual(self.publish(), 'unchanged')
        self.assertEqual((self.show('shared-db/AGENTS.md'), self.show('src/a.js')), ('guide 2', 'app 2'))

    def test_one_move_is_rebuilt_and_keeps_the_other_commit(self):
        with self.before_push(lambda n: self.person(self.app, {'src/b.js': 'colleague'}), 1):
            self.assertEqual(self.publish(), 'published')
        self.assertEqual((self.show('src/b.js'), self.show('shared-db/AGENTS.md')), ('colleague', 'guide 1'))

    def test_newer_main_during_the_copy_is_taken(self):
        real, moved = pm.copy, []

        def copy(source, target):
            real(source, target)
            if not moved:
                moved.append(self.person(self.main, {'AGENTS.md': 'guide 2'}))
        with mock.patch.object(pm, 'copy', copy):
            self.publish()
        self.assertEqual(self.show('shared-db/AGENTS.md'), 'guide 2')
        self.assertIn(moved[0], self.label())

    def test_retries_then_fails_loudly(self):
        with self.before_push(lambda n: self.person(self.app, {'src/b.js': f'{n}'}), 99):
            with self.assertRaisesRegex(pm.PublishError, '3 attempts'):
                self.publish()
            times = iter([0, 301])
            with self.assertRaises(pm.PublishError):
                self.publish(clock=lambda: next(times))
        self.assertEqual(self.show('src/b.js'), '4')
        self.assertNotIn('shared-db', git(self.root / 'app.git', 'ls-tree', '--name-only', 'main').split())

    def test_refuses_paths_outside_mirror(self):
        real = pm.copy

        def copy(source, target):
            real(source, target)
            (target / 'src/a.js').write_text('changed')
        with mock.patch.object(pm, 'copy', copy):
            with self.assertRaisesRegex(pm.PublishError, r'outside shared-db/ \(first: src/a\.js'):
                self.publish()
        self.assertEqual(self.show('src/a.js'), 'app')

    def test_reports_local_edits(self):
        self.publish()
        self.assertNotIn('::warning::', ''.join(self.lines))
        self.person(self.app, {'shared-db/AGENTS.md': 'edited by hand'})
        self.publish()
        self.assertIn('was last changed by hand', ''.join(self.lines))
        self.assertEqual(self.show('shared-db/AGENTS.md'), 'guide 1')

    def test_no_credential_in_output(self):
        with mock.patch.dict(os.environ, {'GH_TOKEN': 'synthetic-login', 'GIT_TERMINAL_PROMPT': '0'}):
            self.publish()
            answer = subprocess.run(['git', '-C', str(self.target), 'credential', 'fill'],
                                    input='protocol=https\nhost=github.com\n\n',
                                    capture_output=True, text=True, check=True).stdout
            basic = base64.b64encode(b'x-access-token:synthetic-login').decode()
            stderr = f'remote reported synthetic-login and {basic}'
            real = subprocess.run

            def git_failure(args, **options):
                if args[0] == 'git' and args[3] == 'push':
                    return subprocess.CompletedProcess(args, 1, '', stderr)
                return real(args, **options)

            self.person(self.main, {'AGENTS.md': 'guide 2'})
            with mock.patch.object(pm.subprocess, 'run', git_failure):
                with self.assertRaisesRegex(pm.PublishError, '3 attempts'):
                    self.publish()
                with self.assertRaises(pm.PublishError) as failure:
                    pm.git(self.target, 'push', 'origin')
                messages = str(failure.exception) + ''.join(self.lines)
            self.assertIn('remote reported [redacted] and [redacted]', messages)
            self.assertNotIn('synthetic-login', messages)
            self.assertNotIn(basic, messages)
        self.assertIn('password=synthetic-login', answer)
        self.assertNotIn('synthetic-login', (self.target / '.git/config').read_text() + ''.join(self.lines))


class SyncWorkflow(unittest.TestCase):
    text = (ROOT / '.github/workflows/sync.yml').read_text(encoding='utf-8')
    job = text.split('\n  sync:\n', 1)[1].split('\n  # Run once after the whole matrix.', 1)[0]

    def test_the_job_publishes_with_the_tested_script_only(self):
        self.assertIn('run: python3 source/scripts/publish_mirror.py "$TARGET"\n', self.job)
        for old in ('x-access-token:', 'git push', 'git clone', 'GITHUB_SHA'):
            self.assertNotIn(old, self.job)

    def test_configured_app_is_scoped_to_one_target_without_pat_fallback(self):
        self.assertIn('owner: ${{ steps.target.outputs.owner }}', self.job)
        self.assertIn('repositories: ${{ steps.target.outputs.repository }}', self.job)
        self.assertIn('permission-contents: write', self.job)
        switch = "contains(fromJSON(vars.MIRROR_APP_TARGETS || '[]'), matrix.target)"
        self.assertEqual(self.job.count('if: ' + switch), 2)
        # A listed target whose token cannot be made fails; it never falls back to the old key.
        self.assertIn(f"steps.mirror-token.outputs.token || (!{switch} && secrets.SYNC_TOKEN) || ''", self.job)
        self.assertEqual(self.job.count('secrets.SYNC_TOKEN'), 1)
        for owner in ('U2GIANTS', 'POPCRE'):
            self.assertIn(f'vars.MIRROR_APP_ID_{owner}', self.job)
            self.assertIn(f'secrets.MIRROR_APP_PRIVATE_KEY_{owner}', self.job)


if __name__ == '__main__':
    unittest.main()
