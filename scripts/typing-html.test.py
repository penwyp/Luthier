"""Dependency-free regression tests for the standalone HTML builder."""
from html.parser import HTMLParser
import importlib.util
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

BUILDER = Path(__file__).with_name("typing-html.py")
sys.dont_write_bytecode = True
spec = importlib.util.spec_from_file_location("typing_html", BUILDER)
builder = importlib.util.module_from_spec(spec)
spec.loader.exec_module(builder)


class Scripts(HTMLParser):
    def __init__(self, page):
        super().__init__()
        self.sources, self.bodies = [], []
        self.body = None
        self.feed(page)
        self.close()

    def handle_starttag(self, tag, attrs):
        if tag == "script":
            self.sources.append(dict(attrs).get("src"))
            self.body = []

    def handle_data(self, data):
        if self.body is not None:
            self.body.append(data)

    def handle_endtag(self, tag):
        if tag == "script" and self.body is not None:
            self.bodies.append("".join(self.body))
            self.body = None


class TypingHTMLTests(unittest.TestCase):
    def test_real_index_cli_inlines_every_resource_in_original_order(self):
        sources = Scripts((builder.ROOT / "index.html").read_text(encoding="utf-8")).sources
        self.assertLess(sources.index("key-sound.js"), sources.index("studio.js"))
        with tempfile.TemporaryDirectory() as tmp:
            target = Path(tmp) / "Luthier-Typing.html"
            subprocess.run([sys.executable, str(BUILDER), str(target)], check=True)
            page = target.read_text(encoding="utf-8")
            scripts = Scripts(page)
            self.assertEqual(scripts.sources, [None] * len(sources))
            self.assertEqual(scripts.bodies, [
                "\n" + (builder.ROOT / name).read_text(encoding="utf-8").replace("</script", "<\\/script") + "\n"
                for name in sources
            ])
            self.assertIn("<style>\n" + (builder.ROOT / "studio.css").read_text(encoding="utf-8") + "\n</style>", page)
            self.assertIn("script-src 'unsafe-inline'", page)
            self.assertIn("connect-src 'none'", page)

    def test_local_script_names_and_markup(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "studio.css").write_text("body {}", encoding="utf-8")
            (root / "index.html").write_text(
                """<script src="key-sound.js"></script>
                <SCRIPT SRC = 'key_sound.V2.js' ></SCRIPT>""", encoding="utf-8")
            for name in ("key-sound.js", "key_sound.V2.js"):
                (root / name).write_text(f"// {name}", encoding="utf-8")
            page = Scripts(builder.build_page(root))
            self.assertEqual(page.sources, [None, None])
            self.assertEqual(page.bodies, ["\n// key-sound.js\n", "\n// key_sound.V2.js\n"])

    def test_unsupported_external_dependencies_fail_even_with_python_optimized(self):
        with tempfile.TemporaryDirectory() as tmp:
            repo = Path(tmp)
            root = repo / "Sources/LuthierApp/Resources/Typing"
            root.mkdir(parents=True)
            (root / "studio.css").write_text("body {}", encoding="utf-8")
            script = repo / "scripts/typing-html.py"
            script.parent.mkdir()
            script.write_bytes(BUILDER.read_bytes())
            target = repo / "output.html"
            for markup in ('<SCRIPT defer SRC = "key-sound.js"></SCRIPT>',
                           '<script src="https://example.org/key-sound.js"></script>',
                           '<link href="other.css" rel="stylesheet">'):
                with self.subTest(markup=markup):
                    (root / "index.html").write_text(markup, encoding="utf-8")
                    result = subprocess.run([sys.executable, "-O", str(script), str(target)],
                                            capture_output=True, text=True)
                    self.assertNotEqual(result.returncode, 0)
                    self.assertIn("External", result.stderr)
                    self.assertFalse(target.exists())

    def test_missing_script_does_not_produce_a_bundle(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "studio.css").write_text("body {}", encoding="utf-8")
            (root / "index.html").write_text('<script src="missing-file.js"></script>', encoding="utf-8")
            with self.assertRaises(FileNotFoundError):
                builder.build_page(root)


if __name__ == "__main__":
    unittest.main()
