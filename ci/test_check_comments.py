import sys
from pathlib import Path
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent))

import check_comments


class CheckCommentsTests(unittest.TestCase):
    def test_finds_comments_and_leaves_strings_and_regexes(self):
        source = (
            "/// Doc.\n"
            "let url = \"https://example.com\" // trailing\n"
            "/* block\n"
            "   two */\n"
            "let text = \"\"\"\n"
            "// inside a string\n"
            "\"\"\"\n"
            "let quote = #\"\"\"#\n"
            "// after a one-line raw string\n"
            "let link = #/https?://example\\.com\\\\\\/#x//y/#\n"
            "let path = /a\"b\\/\\/c/ // after a regex\n"
            "let half = total / 2 // after a division\n"
            "let next = /* before a regex */ /a\\/\\// // after it\n"
            "if /a\"b/.wholeMatch(in: value) != nil {} // after a condition\n"
        )
        self.assertEqual(check_comments.comment_lines(source), [1, 2, 3, 9, 11, 12, 13, 13, 14])

    def test_a_wait_annotation_is_allowed_only_beside_a_wait_in_tests(self):
        source = (
            "// test-wait: hangs until cancelled\n"
            "try await Task.sleep(for: .seconds(60))\n"
            "// test-wait: beside no wait\n"
            "let ready = true\n"
        )
        self.assertEqual(check_comments.comment_lines(source, waits=True), [3])
        self.assertEqual(check_comments.comment_lines(source), [1, 3])


if __name__ == "__main__":
    unittest.main()
