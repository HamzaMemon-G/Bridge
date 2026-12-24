"""Exercise the reporting switch without credentials or network requests."""
import unittest
from unittest.mock import Mock
from reporting import configure


class ReportingTests(unittest.TestCase):
    def test_reporting(self):
        repo = 'example/Bridge'
        for visibility, admin, enabled, apply, verified, success, writes in [
            ('private', True, False, True, False, False, 0),
            ('public', False, False, True, False, False, 0),
            ('public', True, False, False, False, False, 0),
            ('public', True, True, True, True, True, 0),
            ('public', True, False, True, True, True, 1),
            ('public', True, False, True, False, False, 1),
        ]:
            with self.subTest(visibility=visibility, admin=admin, enabled=enabled, apply=apply, verified=verified):
                request = Mock(side_effect=[
                    dict(full_name=repo, visibility=visibility, permissions=dict(admin=admin)),
                    dict(enabled=enabled), {}, dict(enabled=verified)])
                if success:
                    configure(repo, apply, request)
                else:
                    with self.assertRaises(SystemExit):
                        configure(repo, apply, request)
                updates = [c.args for c in request.call_args_list if len(c.args) > 1]
                self.assertEqual(updates, [('repos/example/Bridge/private-vulnerability-reporting', 'PUT')] * writes)
                if writes:
                    self.assertEqual(request.call_args.args, ('repos/example/Bridge/private-vulnerability-reporting',))


if __name__ == '__main__':
    unittest.main()
