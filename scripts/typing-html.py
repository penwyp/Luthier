"""Build a portable, offline HTML edition from the same resources used by WKWebView."""
from pathlib import Path
import re
import sys

root = Path(__file__).resolve().parents[1] / "Sources/LuthierApp/Resources/Typing"
page = (root / "index.html").read_text(encoding="utf-8")
page = page.replace("script-src 'self' file:", "script-src 'unsafe-inline'")
page = page.replace('<link rel="stylesheet" href="studio.css">',
                    "<style>\n" + (root / "studio.css").read_text(encoding="utf-8") + "\n</style>")


def inline(match):
    code = (root / match[1]).read_text(encoding="utf-8")
    return "<script>\n" + code.replace("</script", "<\\/script") + "\n</script>"


page = re.sub(r'<script src="([a-z]+\.js)"></script>', inline, page)
assert "script src=" not in page
target = Path(sys.argv[1]) if len(sys.argv) > 1 else Path("Luthier-Typing.html")
target.write_text(page, encoding="utf-8")
