#!/usr/bin/env bash
# Builds the book into book/.
#
#   bash scripts/build.sh                                   # manual from DECIMO_REF below
#   DECIMO_REF=main bash scripts/build.sh                   # from another tag or branch
#   DECIMO_MANUAL=../decimo/docs/user_manual.md bash scripts/build.sh   # a local copy
#
# It splits the manual into src/ (scripts/split_manual.py), then runs
# `mdbook build`. It uses the mdbook on PATH when that is the pinned version.
# Otherwise, as on the Cloudflare build image, it downloads the pinned release
# once into .cache/. Any warning from mdbook fails the build, so a broken page
# cannot reach the site.
set -euo pipefail

# The decimo release tag that the site shows. Change it at each release.
: "${DECIMO_REF:=v0.17.0}"

# The release that theme/index.hbs was copied from. The template has to
# match the mdbook that renders it, so change both together (see README.md).
MDBOOK_VERSION=v0.5.4

# A relative DECIMO_MANUAL is read from where you are, not from the book.
if [[ -n ${DECIMO_MANUAL:-} ]]; then
    DECIMO_MANUAL=$(cd "$(dirname "$DECIMO_MANUAL")" && pwd)/$(basename "$DECIMO_MANUAL")
fi
cd "$(dirname "$0")/.."

if [[ -n ${DECIMO_MANUAL:-} ]]; then
    python3 scripts/split_manual.py --manual "$DECIMO_MANUAL" --ref "$DECIMO_REF"
else
    python3 scripts/split_manual.py --ref "$DECIMO_REF"
fi

if command -v mdbook > /dev/null && [[ $(mdbook --version) == "mdbook $MDBOOK_VERSION" ]]; then
    MDBOOK=mdbook
else
    case "$(uname -s)-$(uname -m)" in
        Linux-x86_64) target=x86_64-unknown-linux-gnu ;;
        Linux-aarch64) target=aarch64-unknown-linux-musl ;;
        Darwin-arm64) target=aarch64-apple-darwin ;;
        Darwin-x86_64) target=x86_64-apple-darwin ;;
        *)
            echo "build.sh: no mdbook release for this machine; install mdbook $MDBOOK_VERSION" >&2
            exit 1
            ;;
    esac
    MDBOOK=.cache/mdbook-$MDBOOK_VERSION/mdbook
    if [[ ! -x $MDBOOK ]]; then
        mkdir -p "$(dirname "$MDBOOK")"
        url=https://github.com/rust-lang/mdBook/releases/download/$MDBOOK_VERSION/mdbook-$MDBOOK_VERSION-$target.tar.gz
        echo "build.sh: downloading $url"
        curl -sSfL "$url" | tar -xz -C "$(dirname "$MDBOOK")"
    fi
fi

mkdir -p .cache
"$MDBOOK" build 2>&1 | tee .cache/build.log
if grep -E 'WARN|ERROR' .cache/build.log > /dev/null; then
    echo "build.sh: mdbook printed a warning; see above" >&2
    exit 1
fi
# The search finds a method by its own name: `bit_length` finds
# `x.bit_length()` (see scripts/patch_search.js). Node is on the Cloudflare
# build image, which needs it for wrangler.
if ! command -v node > /dev/null; then
    echo "build.sh: node is needed to patch the search index; install Node.js" >&2
    exit 1
fi
node scripts/patch_search.js book

# A page at each old path in redirects.txt that sends the reader on, once
# the old page is gone.
python3 - <<'PY'
import html, os
for line in open("redirects.txt", encoding="utf-8"):
    line = line.strip()
    if not line or line.startswith("#"):
        continue
    old, new = line.split()
    path = os.path.join("book", old)
    if os.path.exists(path):
        continue
    url = "/" + new
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8") as out:
        out.write(
            '<!DOCTYPE html>\n<meta charset="utf-8">\n<title>Moved</title>\n'
            '<meta http-equiv="refresh" content="0; url=%s">\n'
            '<link rel="canonical" href="%s">\n'
            '<p>This page has moved to <a href="%s">%s</a>.</p>\n'
            % ((html.escape(url),) * 4)
        )
PY

# A sitemap and a robots.txt for search engines, from the pages SUMMARY.md
# lists. A page `a/index.md` is served at `a/`, any other `a/b.md` at `a/b`.
python3 - <<'PY'
import re
site = "https://decimo.mojo-lang.com/"
files = re.findall(r"\]\(([^)]+\.md)\)", open("src/SUMMARY.md", encoding="utf-8").read())
urls = [site]
for f in files[1:]:
    urls.append(site + (f[: -len("index.md")] if f.endswith("index.md") else f[:-3]))
with open("book/sitemap.xml", "w", encoding="utf-8") as out:
    out.write('<?xml version="1.0" encoding="UTF-8"?>\n')
    out.write('<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">\n')
    out.writelines("  <url><loc>%s</loc></url>\n" % u for u in urls)
    out.write("</urlset>\n")
with open("book/robots.txt", "w", encoding="utf-8") as out:
    out.write("User-agent: *\nAllow: /\nSitemap: %ssitemap.xml\n" % site)
PY
# The front page is the first chapter, so mdBook titles it "Introduction -
# Decimo". Searches and link previews show that title; give it the library's
# old name too, which older pages still use.
python3 - <<'PY'
title = "Decimo (formerly DeciMojo): arbitrary-precision numbers for Mojo"
path = "book/index.html"
page = open(path, encoding="utf-8").read()
for old in ("<title>Introduction - Decimo</title>",
            '<meta property="og:title" content="Introduction - Decimo">'):
    if old not in page:
        raise SystemExit("build.sh: the front page has no " + old)
page = page.replace("<title>Introduction - Decimo</title>", "<title>%s</title>" % title)
page = page.replace('content="Introduction - Decimo"', 'content="%s"' % title)
open(path, "w", encoding="utf-8").write(page)
PY

# /llms.txt (llmstxt.org): what the library is, how to install it, and every
# page of the book, for tools that read a site on behalf of a language model.
DECIMO_REF=$DECIMO_REF python3 - <<'PY'
import os, re
site = "https://decimo.mojo-lang.com/"
ref = os.environ["DECIMO_REF"]
lines = [
    "# Decimo",
    "",
    "> Decimo (formerly DeciMojo) is an arbitrary-precision numerics library for Mojo, written in pure Mojo, with a Pythonic interface. "
    "It provides big integer (BigInt, BInt), decimal (BigDecimal, BDec), binary floating-point (BigFloat, BFlt), "
    "rational (Rational, Frac), and complex (BigComplex, BComplex) number types, "
    "plus a 128-bit fixed-point decimal type (Decimal128, Dec128). "
    "The same library is a Python package, a near drop-in for the standard library's `decimal`.",
    "",
    "This site documents Decimo %s." % ref,
    "",
    "- Mojo: `pixi add decimo`",
    "- Python: `pip install decimo`",
    "- Calculator: `brew install forfudan/tap/decimo`",
    "",
]
summary = open("src/SUMMARY.md", encoding="utf-8").read().splitlines()
lines += ["## User manual", ""]
for line in summary[1:]:
    if line.startswith("# "):
        lines += ["", "## " + line[2:], ""]
        continue
    m = re.match(r"\s*-?\s*\[([^\]]+)\]\(([^)]+)\.md\)", line)
    if not m:
        continue
    name, f = m.groups()
    url = site if f == "introduction" else site + (f[: -len("index")] if f.endswith("index") else f)
    lines.append("- [%s](%s)" % (name, url))
lines += [
    "",
    "## Optional",
    "",
    "- [The whole manual as one Markdown file](https://raw.githubusercontent.com/forfudan/decimo/%s/docs/user_manual.md)" % ref,
    "- [Changelog](https://github.com/forfudan/decimo/blob/%s/docs/changelog.md)" % ref,
    "- [Source code](https://github.com/forfudan/decimo)",
]
open("book/llms.txt", "w", encoding="utf-8").write("\n".join(lines) + "\n")
PY

echo "build.sh: the book is in book/"
