"""Rebuild the static GitHub Pages site with Python 3.9+ and no dependencies."""
import json
import re
import xml.etree.ElementTree as ET
from hashlib import sha1
from html import escape
from pathlib import Path
from string import Template

SRC = Path(__file__).resolve().parent
SITE = SRC.parent
# 'soon', 'beta' or 'stable'. The last two link to the DMG in that channel's update feed.
STAGE = 'beta'
FEED = {'beta': 'v2/test/appcast.xml', 'stable': 'v2/appcast.xml'}.get(STAGE)
# Copy keys with these endings replace their namesakes in the listed stages. Later rows win.
VARIANTS = (('Live', ('beta', 'stable')), ('Beta', ('beta',)))
CNAME = SITE / 'CNAME'
# The same templates serve a GitHub project path and a custom domain.
BASE = '/' if CNAME.is_file() else '/Typeee/'
HOST = CNAME.read_text(encoding='utf-8').strip() if CNAME.is_file() else 'wozi-io.github.io'
URL = 'https://' + HOST + BASE
LANGUAGES = {
    'en': ('en', 'English', 'EN'),
    'zh': ('zh-Hans', '简体中文', '中文'),
    'hi': ('hi', 'हिन्दी', 'हिन्दी'),
    'es': ('es', 'Español', 'ES'),
    'ar': ('ar', 'العربية', 'العربية'),
    'fr': ('fr', 'Français', 'FR'),
    'ko': ('ko', '한국어', '한국어'),
    'ja': ('ja', '日本語', '日本語'),
}
PAGES = {'home': '', 'privacyPage': 'privacy.html', 'securityPage': 'security.html',
         'blog': 'blog/', 'post': 'blog/why-typeee/'}
REPO = 'https://github.com/wozi-io/Typeee'
DMG = re.compile(re.escape(REPO) + r'/releases/download/v(\d+\.\d+\.\d+(?:-beta\.\d+)?)/Typeee(?:-\1)?\.dmg')


def download_link():
    url = ET.parse(SITE / FEED).find('.//enclosure').get('url')
    if not DMG.fullmatch(url):
        raise ValueError('Unexpected download in ' + FEED + ': ' + url)
    return url


LINKS = {
    'license': REPO + '/blob/main/LICENSE', 'repo': REPO, 'releases': REPO + '/releases',
    # The DMG as of this build. download.js swaps in a newer one when the feed has it.
    'download': download_link() if FEED else REPO + '/releases',
    'apple': 'https://support.apple.com/121115',
    'issue': REPO + '/issues', 'security': 'security.html', 'contact': 'mailto:typeee@wozi.io',
    'docs': 'https://docs.github.com/en/pages/getting-started-with-github-pages/what-is-github-pages#data-collection',
}
TEMPLATES = {p.stem: Template(p.read_text(encoding='utf-8')) for p in SRC.glob('*.tpl')}


def digest(name):
    return sha1((SITE / name).read_bytes()).hexdigest()[:8]


def output(path, text):
    target = SITE / (path + 'index.html' if not path or path.endswith('/') else path)
    target.parent.mkdir(exist_ok=True, parents=True)
    target.write_text(text, encoding='utf-8')


def sample_parts(text):
    """Split a demo message into plain strings and [before, after, underlined] changes."""
    parts = re.split(r'\[([^|\[\]]*\|[^|\[\]]*)\]', text)
    if any(c in plain for plain in parts[::2] for c in '[]|~'):
        raise ValueError('Expected [before|after] changes: ' + text)
    changes = [(before.removeprefix('~'), after, before.startswith('~'))
               for before, after in (part.split('|') for part in parts[1::2])]
    if any(before == after for before, after, _ in changes):
        raise ValueError('Unchanged text in brackets: ' + text)
    misspelled = sum(underlined for *_, underlined in changes)
    if not 0 < misspelled < len(changes) - misspelled:
        raise ValueError('Show at least one misspelling and more changes a spell checker would miss: ' + text)
    parts[1::2] = changes
    return [part for part in parts if part]


def messages(lang, catalog):
    """Escape all copy. Only the small set of named tokens can emit markup."""
    result = {}
    for key, raw in catalog.items():
        if key == 'examples':
            continue
        text = escape(raw)
        for tag, target in LINKS.items():
            if key == 'securitySub' and tag == 'contact':
                target += '?subject=Typeee%20security%20report'
            text = text.replace('[' + tag + ']', f'<a href="{target}">').replace('[/' + tag + ']', '</a>')
        text = text.replace('{example}', '<code dir="ltr">Typeee*</code>')
        text = text.replace('[error]', '<span>').replace('[/error]', '</span>')
        text = text.replace('[mark]', '<span>').replace('[/mark]', TEMPLATES['marker'].template.strip() + '</span>')
        result[key] = text

    shift = '<strong>' + result['rightShift'] + '</strong>'
    if lang in ('hi', 'ko', 'ja'):
        result['keyLabel'] = shift + ' ' + result['tap']
    else:
        result['keyLabel'] = result['tap'] + ' ' + shift
    samples = [sample_parts(text) for text in catalog['examples']]
    result['sample'] = ''.join(escape(part) if isinstance(part, str) else
                               f'<span class="typo">{escape(part[0])}</span>' if part[2] else escape(part[0])
                               for part in samples[0])
    # Invisible copies of every corrected message keep the window one size throughout.
    result['sizers'] = ''.join('<span data-text="' + escape(''.join(
        part if isinstance(part, str) else part[1] for part in sample)) + '"></span>' for sample in samples)
    labels = {k: catalog[k] for k in ('tryIt', 'fixing', 'fixed', 'undo', 'replay', 'restored')}
    result['sampleData'] = json.dumps(dict(labels, examples=samples), ensure_ascii=False).replace('<', r'\u003c')
    return result


def share_card(lang):
    return 'assets/share' + ('' if lang == 'en' else '-' + lang) + '.png'


def page(name, route, lang, strings, auto=False):
    page_root = '' if auto else lang + '/'
    local = '../' * route.count('/') or './'
    root = '../' * (page_root + route).count('/') or './'
    mode = 'auto' if auto else 'explicit'
    tag, _, short = LANGUAGES[lang]
    canonical = URL + page_root + route
    if name == 'missing':
        # GitHub serves this document from arbitrary depths.
        mode, root, local = 'error', BASE, BASE + lang + '/'
        canonical = URL + '404.html'
        links = ['  <meta name="robots" content="noindex">']
    else:
        links = [f'  <link rel="canonical" href="{canonical}">']
        for code, (alt, _, _) in LANGUAGES.items():
            links.append(f'  <link rel="alternate" hreflang="{alt}" href="{URL}{code}/{route}">')
        links.append(f'  <link rel="alternate" hreflang="x-default" href="{URL}{route}">')

    choices = []
    for code, (alt, label, _) in LANGUAGES.items():
        current = ' aria-current="true"' if code == lang else ''
        dest = root + code + '/' + (route if name != 'missing' else '')
        choices.append(f'        <a lang="{alt}" dir="auto" hreflang="{alt}" data-language="{code}"'
                       f' href="{dest}"{current}>{label}</a>')
    is_home = name == 'home'
    download_attrs = (
        f' data-feed="{FEED}"'
        f' data-mobile-cta="{strings["ctaMobile"]}"'
        f' data-copied="{strings["ctaCopied"]}"'
        f' data-share-text="{strings["shareText"]}"'
    )
    scripts = [('demo.js', ''), *([('download.js', download_attrs)] if FEED else [])] if is_home else []
    data = dict(tag=tag, dir='rtl' if lang == 'ar' else 'ltr', languages=' '.join(LANGUAGES),
                backArrow='→' if lang == 'ar' else '←', root=root, linkBase=local,
                short=short, route=route, mode=mode, choices='\n'.join(choices),
                links='\n'.join(links), title=strings[name+'Title'], description=strings[name+'Description'],
                canonical=canonical, share=URL+share_card(lang),
                home='#main' if is_home else local, section='' if is_home else local,
                ctaLink=LINKS['download' if FEED else 'repo'],
                bodyClass='home' if is_home else 'interior',
                cssHash=digest('styles.css'), langHash=digest('language.js'),
                homeScripts=''.join(f'\n  <script src="{root}{file}?h={digest(file)}"{extra} defer></script>' for file, extra in scripts))
    conflicts = (data.keys() | {'content'}) & strings.keys()
    if conflicts:
        raise ValueError('Reserved template names used in catalog: ' + ', '.join(sorted(conflicts)))
    data.update(strings)
    data['content'] = TEMPLATES[name].substitute(data)
    return TEMPLATES['layout'].substitute(data)


def generate():
    catalogs = {code: json.loads((SRC / (code+'.json')).read_text(encoding='utf-8')) for code in LANGUAGES}
    tokens = re.compile(r'\[/?\w+\]|\{example\}')
    for lang, values in catalogs.items():
        if not (SITE / share_card(lang)).is_file():
            raise ValueError('Missing social image: ' + share_card(lang))
        if values.keys() != catalogs['en'].keys() or len(values['examples']) != 3:
            raise ValueError('Incomplete catalog: ' + lang)
        for key, text in values.items():
            if key == 'examples':
                continue
            if not text.strip() or sorted(tokens.findall(text)) != sorted(tokens.findall(catalogs['en'][key])):
                raise ValueError(f'Check {lang}.{key}')
    for values in catalogs.values():
        for ending, stages in VARIANTS:
            for key in [k for k in values if k.endswith(ending)]:
                text = values.pop(key)
                if STAGE in stages:
                    values[key.removesuffix(ending)] = text
    strings = {code: messages(code, values) for code, values in catalogs.items()}

    paths = []
    for code in ('', *LANGUAGES):
        lang = code or 'en'
        prefix = code + '/' if code else ''
        for name, route in PAGES.items():
            output(prefix+route, page(name, route, lang, strings[lang], auto=not code))
            paths.append(URL+prefix+route)
        # Keep the original demo link working without JavaScript, too.
        output(prefix+'textedit.html', TEMPLATES['textedit'].substitute(
            strings[lang], tag=LANGUAGES[lang][0], dir='rtl' if lang=='ar' else 'ltr', canonical=URL+prefix))

    # Render the error in place, preserving the requested URL and HTTP status.
    error = page('missing', '404.html', 'en', strings['en'])
    fragments = []
    for lang, (tag, _, _) in LANGUAGES.items():
        doc = page('missing', '404.html', lang, strings[lang])
        body = doc.split('<body class="interior">')[1].split('</body>')[0]
        fragments.append(f'<template data-error="{lang}" lang="{tag}" title="{strings[lang]["missingTitle"]}"'
                         f' data-description="{strings[lang]["missingDescription"]}">{body}</template>')
    output('404.html', error.replace('</body>', '\n'.join(fragments)+'\n</body>'))
    output('sitemap.xml', '<?xml version="1.0" encoding="UTF-8"?>\n'
           '<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">\n'
           + ''.join(f'  <url><loc>{url}</loc></url>\n' for url in paths) + '</urlset>\n')


if __name__ == '__main__':
    generate()
