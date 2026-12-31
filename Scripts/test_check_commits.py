"""python3 -m unittest discover Scripts"""

import importlib.util
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

SCRIPT = Path(__file__).resolve().parent / "check-commits.py"
spec = importlib.util.spec_from_file_location("check_commits", SCRIPT)
check = importlib.util.module_from_spec(spec)
spec.loader.exec_module(check)

HIDDEN = "1+someone@users.noreply.github.com"


class CheckCommitsTests(unittest.TestCase):
    def test_only_made_up_people_and_places_pass(self):
        for text in ["a@example.com", "me@work.example", HIDDEN, "git@github.com:o/r.git", "claude@2x.png", "/Users/test/.claude", "/home/.claude"]:
            self.assertEqual(list(check.problems(text, ["acme"])), [], text)
        personal = "/Users/" + "jane/work"
        key = "sk-ant-" + "sid01-" + "A" * 80
        for text in ["jane@gmail" + ".com", personal, "C:\\\\Users\\\\" + "jane", key, "Acme 팀"]:
            self.assertEqual(len(list(check.problems(text, ["acme"]))), 1, text)

    def test_titles_are_english_and_say_the_kind(self):
        for title in ["fix: keep alerts off after import", "feat(windows): add rings"]:
            self.assertEqual(list(check.in_message(title, [])), [])
        for title in ["keep alerts off", "[fix]/ keep alerts off", "fix: 알림을 끔"]:
            self.assertEqual(len(list(check.in_message(title, []))), 1, title)

    def test_hooks_stop_a_commit_and_a_push(self):
        with tempfile.TemporaryDirectory() as folder:
            home = Path(folder)
            environment = {**os.environ, "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_SYSTEM": "/dev/null"}
            environment = {name: value for name, value in environment.items() if name not in ("GIT_DIR", "GIT_INDEX_FILE", "GIT_WORK_TREE")}

            def git(*arguments):
                return subprocess.run(["git", "-C", folder, *arguments], env=environment, capture_output=True, text=True)

            git("init", "-q", "-b", "main")
            for name, value in {"user.name": "Test", "user.email": HIDDEN, "core.hooksPath": "Scripts/hooks"}.items():
                git("config", name, value)
            (home / "Scripts").mkdir()
            (home / "Scripts/check-commits.py").symlink_to(SCRIPT)
            (home / "Scripts/hooks").symlink_to(SCRIPT.parent / "hooks")
            (home / ".local").mkdir()
            (home / ".local/private-words.txt").write_text("acme\n")
            note = home / "note.txt"

            note.write_text("hello\n")
            git("add", "note.txt")
            self.assertEqual(git("commit", "-m", "docs: add a note").returncode, 0)
            note.write_text("hello Acme\n")
            self.assertIn("note.txt: 낱말 acme", git("commit", "-am", "docs: change the note").stderr)
            self.assertIn("작성자 메일", git("-c", "user.email=jane@" + "host.test", "commit", "--allow-empty", "-m", "docs: nothing").stderr)

            git("commit", "-q", "--no-verify", "-am", "docs: change the note")

            def push(address, name="refs/heads/main", new="HEAD"):
                line = f"{name} {git('rev-parse', new).stdout.strip()} {name} {'0' * 40}\n"
                return subprocess.run(
                    [str(home / "Scripts/hooks/pre-push"), "origin", address], input=line, env=environment, cwd=folder, capture_output=True, text=True)

            self.assertEqual(push("https://github.com/o/r.git").returncode, 1)
            self.assertEqual(push("github-work:o/r.git").returncode, 1)
            self.assertEqual(push("build-machine:C:/project").returncode, 0)

            # 다른 원격에 있어도 이 원격에는 처음 올라간다.
            git("update-ref", "refs/remotes/mirror/main", "HEAD")
            self.assertEqual(push("https://github.com/o/r.git").returncode, 1)
            git("update-ref", "refs/remotes/origin/main", "HEAD")
            self.assertEqual(push("https://github.com/o/r.git").returncode, 0)

            self.assertIn("낱말 acme", push("https://github.com/o/r.git", "refs/heads/acme-login").stderr)
            git("tag", "-a", "v1", "-m", "Release for Acme")
            self.assertIn("refs/tags/v1: 낱말 acme", push("https://github.com/o/r.git", "refs/tags/v1", "v1").stderr)
            git("-c", "user.name=Acme Bot", "-c", "user.email=bot@" + "host.test", "tag", "-a", "v2", "-m", "Release")
            tagged = push("https://github.com/o/r.git", "refs/tags/v2", "v2").stderr
            self.assertIn("작성자 메일", tagged)
            self.assertIn("작성자 이름: 낱말 acme", tagged)
            git("-c", "user.name=Acme Bot", "commit", "-q", "--no-verify", "--allow-empty", "-m", "docs: nothing")
            self.assertIn("작성자 이름: 낱말 acme", push("https://github.com/o/r.git").stderr)

    def test_every_added_byte_is_read(self):
        with tempfile.TemporaryDirectory() as folder:
            def added(name, content):
                (Path(folder) / name).write_bytes(content)
                result = subprocess.run(
                    ["git", "-c", "core.quotePath=false", "diff", "--no-index", *check.DIFF, "/dev/null", name], cwd=folder, capture_output=True)
                return list(check.in_diff(result.stdout.decode(errors="replace"), ["acme"]))

            for hidden in ["++ Acme", "a\fAcme", "a\rAcme", "a\u2028Acme", "a\x85Acme"]:
                self.assertEqual(added("note.txt", hidden.encode()), ["note.txt: 낱말 acme"], repr(hidden))
            self.assertEqual(added("shot.png", b"\x89PNG\0\0Author Acme\0"), ["shot.png: 낱말 acme"])
            self.assertEqual(added("shot.png", b"\x89PNG\0\0"), [])
            self.assertEqual(added("note.txt", "Acme".encode("utf-16")), ["note.txt: 글이 아닌 파일이라 안을 볼 수 없음"])
            self.assertEqual(added("plain.txt", b"hello\n"), [])
            font = (SCRIPT.parent.parent / "DesignAssets/Fonts/PretendardVariable.ttf").read_bytes()
            self.assertEqual(added("font.ttf", font), [])
            self.assertNotEqual(added("font.ttf", font + b"\n"), [])


if __name__ == "__main__":
    unittest.main()
