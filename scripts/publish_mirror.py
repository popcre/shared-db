#!/usr/bin/env python3
"""Publish the newest `main` into one consumer's `shared-db/` folder (sync.yml, #8190).

    GH_TOKEN=... python3 source/scripts/publish_mirror.py OWNER/REPOSITORY

./source is a checkout of this repository; ./target is made here. Each attempt
takes the newest `main` and the consumer's newest commit, copies with
consumer_mirror.py, and pushes without force. A push that loses a race is rebuilt
from both newest commits, so an older copy never replaces a newer one and nobody
else's commit is overwritten. The commit names the exact source commit.

The login goes to git through a credential helper that reads the environment. It is
never part of an address, so git neither stores nor prints it.
"""
import base64
import os
import pathlib
import subprocess
import sys
import time

FOLDER = 'shared-db'
AUTHOR = 'shared-db-sync[bot]'
ATTEMPTS = 3
WITHIN_SECONDS = 300
HELPER = '!f() { test "$1" = get && echo username=x-access-token && echo "password=$GH_TOKEN"; }; f'
HELPER_KEY = 'credential.https://github.com.helper'


class PublishError(Exception):
    """This consumer did not get the copy. The message says why."""


def git_diagnostic(stderr):
    token = os.environ.get('GH_TOKEN')
    if token:
        basic = base64.b64encode(f'x-access-token:{token}'.encode()).decode()
        stderr = stderr.replace(basic, '[redacted]').replace(token, '[redacted]')
    return stderr.strip()[-600:]


def git(folder, *arguments, ok=(0,)):
    done = subprocess.run(['git', '-C', str(folder), *arguments], capture_output=True, text=True,
                          encoding='utf-8', errors='surrogateescape')
    if done.returncode not in ok:
        raise PublishError(f'git {arguments[0]} failed ({done.returncode}): {git_diagnostic(done.stderr)}')
    return done


def newest_source(source):
    git(source, 'fetch', '-q', '--depth', '1', 'origin', '+refs/heads/main:refs/remotes/origin/main')
    git(source, 'checkout', '-q', '-f', '--detach', 'refs/remotes/origin/main')
    git(source, 'clean', '-q', '-ffdx')
    return git(source, 'rev-parse', 'HEAD').stdout.strip()


def still_newest(source, commit):
    return git(source, 'ls-remote', 'origin', 'refs/heads/main').stdout.split('\t')[0] == commit


def newest_target(target, branch):
    git(target, 'fetch', '-q', '--depth', '30', 'origin', f'+refs/heads/{branch}:refs/remotes/origin/{branch}')
    git(target, 'checkout', '-q', '-f', '-B', branch, f'refs/remotes/origin/{branch}')
    git(target, 'clean', '-q', '-ffdx')


def hand_edit(target):
    """The newest commit in the copy when a person made it: the copy replaces such an edit."""
    commit, _, author = git(target, 'log', '-1', '--format=%H %an', '--', FOLDER).stdout.strip().partition(' ')
    edges = pathlib.Path(target, '.git/shallow')
    # The oldest fetched commit looks as if it made every file, so it says nothing.
    known = edges.read_text().split() if edges.is_file() else []
    return commit if commit and author != AUTHOR and commit not in known else ''


def copy(source, target):
    (source / 'apps').mkdir(exist_ok=True)
    # Keeps the exclusion tested before a real app exists here.
    (source / 'apps/.sync-exclusion-probe').touch()
    env = os.environ.copy()
    env.pop('GH_TOKEN', None)
    done = subprocess.run([sys.executable, str(source / 'scripts/consumer_mirror.py'), str(source), str(target / FOLDER)],
                          env=env)
    if done.returncode:
        raise PublishError('the checked copy refused; its message is above')
    if os.path.lexists(target / FOLDER / 'apps'):
        raise PublishError('apps/ reached the copy')
    if (source / 'AGENTS.md').read_bytes() != (target / FOLDER / 'AGENTS.md').read_bytes():
        raise PublishError('AGENTS.md differs from the source')


def commit_copy(target, commit):
    """Returns False when the consumer already has this content."""
    git(target, 'add', '-A')
    listed = git(target, 'diff', '--cached', '--name-only', '--no-renames', '-z').stdout
    changed = [name for name in listed.split('\0') if name]
    outside = [name for name in changed if not name.startswith(f'{FOLDER}/')]
    if outside:
        raise PublishError(f'{len(outside)} change(s) outside {FOLDER}/ (first: {git_diagnostic(outside[0])}); nothing was pushed')
    if not changed:
        return False
    git(target, 'commit', '-q', '-m', f'chore: sync shared-db @ popcre/shared-db@{commit}')
    return True


def publish(source, target, address, *, clock=time.monotonic, log=print):
    subprocess.run(['git', 'init', '-q', str(target)], check=True)
    git(target, 'remote', 'add', 'origin', address)
    # Reset inherited helpers so only the job's credential is offered to GitHub.
    git(target, 'config', '--add', HELPER_KEY, '')
    git(target, 'config', '--add', HELPER_KEY, HELPER)
    for name, value in (('user.name', AUTHOR),
                        ('user.email', 'shared-db-sync@users.noreply.github.com')):
        git(target, 'config', name, value)
    head = git(target, 'ls-remote', '--symref', 'origin', 'HEAD').stdout.split()
    if len(head) < 2 or not head[1].startswith('refs/heads/'):
        raise PublishError('the default branch could not be read')
    branch, started = head[1][len('refs/heads/'):], clock()
    for attempt in range(1, ATTEMPTS + 1):
        if attempt > 1 and clock() - started > WITHIN_SECONDS:
            break
        commit = newest_source(source)
        newest_target(target, branch)
        edited = hand_edit(target)
        if edited:
            log(f'::warning::{FOLDER}/ was last changed by hand in {edited[:12]}; the copy replaces it. '
                'Change popcre/shared-db instead.')
        copy(source, target)
        if not commit_copy(target, commit):
            log(f'Already up to date with {commit}.')
            return 'unchanged'
        if not still_newest(source, commit):
            log('main moved during the copy; taking the newest commit.')
            continue
        done = git(target, 'push', '-q', 'origin', f'HEAD:refs/heads/{branch}', ok=(0, 1))
        if done.returncode == 0:
            log(f'Published {commit}.')
            return 'published'
        log(f'The push was not accepted (attempt {attempt}): {git_diagnostic(done.stderr)}')
    raise PublishError(f'the copy could not be pushed in {ATTEMPTS} attempts or {WITHIN_SECONDS} seconds')


def main():
    here = pathlib.Path.cwd()
    try:
        publish(here / 'source', here / 'target', f'https://github.com/{sys.argv[1]}.git')
    except PublishError as error:
        print(f'::error::{sys.argv[1]}: {error}')
        return 1
    return 0


if __name__ == '__main__':
    sys.exit(main())
