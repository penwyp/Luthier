"""Build a portable, offline HTML edition from the same resources used by WKWebView."""
from html.parser import HTMLParser
from pathlib import Path
import re
import sys


ROOT = Path(__file__).resolve().parents[1] / "Sources/LuthierApp/Resources/Typing"
# Only inline local classic scripts without extra attributes; other forms may
# have different execution semantics and must fail the offline check below.
SCRIPT = re.compile(r"<script\s+src\s*=\s*(['\"])([A-Za-z0-9_.-]+\.js)\1\s*>\s*</script\s*>",
                    re.IGNORECASE)


class OfflineCheck(HTMLParser):
    def handle_starttag(self, tag, attrs):
        attrs = dict(attrs)
        if tag == "script" and "src" in attrs:
            raise ValueError(f"External script remains: {attrs['src']!r}")
        if tag == "link" and "stylesheet" in (attrs.get("rel") or "").lower().split():
            raise ValueError(f"External stylesheet remains: {attrs.get('href')!r}")


def build_page(root):
    page = (root / "index.html").read_text(encoding="utf-8")
    page = page.replace("script-src 'self' file:", "script-src 'unsafe-inline'")
    page = page.replace('<link rel="stylesheet" href="studio.css">',
                        "<style>\n" + (root / "studio.css").read_text(encoding="utf-8") + "\n</style>")

    def inline(match):
        code = (root / match[2]).read_text(encoding="utf-8")
        return "<script>\n" + code.replace("</script", "<\\/script") + "\n</script>"

    page = SCRIPT.sub(inline, page)
    check = OfflineCheck()
    check.feed(page)
    check.close()
    return page


if __name__ == "__main__":
    target = Path(sys.argv[1]) if len(sys.argv) > 1 else Path("Luthier-Typing.html")
    target.write_text(build_page(ROOT), encoding="utf-8")
