"""python3 -m unittest discover -s server/tests — чи бачить сервер, що він уже найновіший (hub.py)."""
import asyncio
import json
import os
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

os.environ.setdefault('DATA_DIR', tempfile.mkdtemp())
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'hub'))
try:
    import hub                   # noqa: E402
except ImportError as e:         # aiohttp, paho… є лише в образі сервера
    raise unittest.SkipTest(str(e))

MERGE = '956313ce5d44a2351690d037b9d8ce18b7aa41d9'


def run(sha=MERGE, status='completed', conclusion='success',
        message='Merge pull request #97 from x/y\n\nv7.31: тема для гостей'):
    return {'head_sha': sha, 'status': status, 'conclusion': conclusion,
            'head_commit': {'timestamp': '2026-12-27T08:18:43Z', 'message': message}}


class Version(unittest.TestCase):
    def ask(self, own, r):
        async def gh(session, url):
            self.assertIn('/actions/workflows/server_images.yml/runs', url)
            return {'workflow_runs': [r]}
        with mock.patch.object(hub, 'HUB_SHA', own), mock.patch.object(hub, '_gh_json', gh):
            resp = asyncio.run(hub.hub_version(mock.Mock(query={'force': '1'})))
        return json.loads(resp.text)

    def test_merge_commit_is_up_to_date(self):
        v = self.ask(MERGE, run())
        self.assertEqual((v['available'], v['building']), (False, False))
        self.assertEqual(v['latest']['msg'], 'v7.31: тема для гостей')

    def test_newer_build(self):
        self.assertTrue(self.ask('bed7a65', run())['available'])

    def test_still_building(self):
        v = self.ask('bed7a65', run(status='in_progress', conclusion=None))
        self.assertEqual((v['available'], v['building']), (False, True))

    def test_failed_build_is_not_offered(self):
        v = self.ask('bed7a65', run(conclusion='failure'))
        self.assertEqual((v['available'], v['building']), (False, False))


if __name__ == '__main__':
    unittest.main()
