#!/usr/bin/env python3
"""Test books for the built-in reader's pictures and MOBI / AZW3 (tests-jvm BookImgTest).

gen_img_books.py <outdir>: writes imgtest.epub (cover page = SVG <image>, a full picture in the middle of chapter 1,
a 16 px gaiji picture that must be dropped, a picture-only illustration page, chapter 2), then converts it with
calibre's ebook-convert (if found) to imgtest-old.mobi (MOBI 6), imgtest-both.mobi (MOBI 6 + KF8) and imgtest.azw3 (KF8).
"""
import os, struct, subprocess, sys, zipfile, zlib

out = sys.argv[1] if len(sys.argv) > 1 else 'imgbooks'
os.makedirs(out, exist_ok=True)

def png(w, h, shade):
    raw = b''.join(b'\x00' + bytes([(x * 255 // w + shade) % 256 for x in range(w)]) for y in range(h))
    def chunk(t, d): return struct.pack('>I', len(d)) + t + d + struct.pack('>I', zlib.crc32(t + d) & 0xffffffff)
    return b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', struct.pack('>IIBBBBB', w, h, 8, 0, 0, 0, 0)) + chunk(b'IDAT', zlib.compress(raw)) + chunk(b'IEND', b'')

para = '这是第{n}章的正文，用来测试内置阅读器的插图显示。' * 20
def xhtml(body, title):
    return ('<?xml version="1.0" encoding="utf-8"?><html xmlns="http://www.w3.org/1999/xhtml" xmlns:xlink="http://www.w3.org/1999/xlink">'
            f'<head><title>{title}</title></head><body>{body}</body></html>')
files = {
    'cover.xhtml': xhtml('<div><svg xmlns="http://www.w3.org/2000/svg" width="100%" height="100%" viewBox="0 0 600 800"><image width="600" height="800" xlink:href="images/cover.png"/></svg></div>', '封面'),
    'c1.xhtml': xhtml('<h1>第一章 开始</h1>' + ''.join(f'<p>{para.format(n=1)}</p>' for _ in range(6)) + '<p><img src="images/pic1.png" alt="插图一"/></p>'
                      + ''.join(f'<p>{para.format(n=1)}</p>' for _ in range(3)) + '<p>生僻字<img class="gaiji" src="images/tiny.png" width="16" height="16"/>在这里。</p>', '第一章'),
    'ill.xhtml': xhtml('<div class="illus"><img src="images/pic2.png"/></div>', '插画'),
    'c2.xhtml': xhtml('<h1>第二章 继续</h1>' + ''.join(f'<p>{para.format(n=2)}</p>' for _ in range(8)), '第二章'),
}
imgs = {'cover.png': png(600, 800, 0), 'pic1.png': png(500, 700, 60), 'pic2.png': png(800, 600, 120), 'tiny.png': png(16, 16, 0)}
ep = os.path.join(out, 'imgtest.epub')
with zipfile.ZipFile(ep, 'w') as z:
    z.writestr(zipfile.ZipInfo('mimetype'), 'application/epub+zip')
    z.writestr('META-INF/container.xml', '<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>')
    man = ''.join(f'<item id="{k[:-6]}" href="{k}" media-type="application/xhtml+xml"/>' for k in files)
    man += ''.join(f'<item id="i{k[:-4]}" href="images/{k}" media-type="image/png"/>' for k in imgs)
    man += '<item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>'
    spine = ''.join(f'<itemref idref="{k[:-6]}"/>' for k in files)
    z.writestr('OEBPS/content.opf', f'<?xml version="1.0" encoding="utf-8"?><package xmlns="http://www.idpf.org/2007/opf" version="2.0" unique-identifier="id"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>插图测试</dc:title><dc:language>zh</dc:language><dc:identifier id="id">vd-imgtest</dc:identifier><meta name="cover" content="icover"/></metadata><manifest>{man}</manifest><spine toc="ncx">{spine}</spine></package>')
    z.writestr('OEBPS/toc.ncx', '<?xml version="1.0" encoding="utf-8"?><ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1"><head></head><docTitle><text>插图测试</text></docTitle><navMap><navPoint id="n1" playOrder="1"><navLabel><text>第一章 开始</text></navLabel><content src="c1.xhtml"/></navPoint><navPoint id="n2" playOrder="2"><navLabel><text>第二章 继续</text></navLabel><content src="c2.xhtml"/></navPoint></navMap></ncx>')
    for k, v in files.items(): z.writestr('OEBPS/' + k, v)
    for k, v in imgs.items(): z.writestr('OEBPS/images/' + k, v)
conv = next((c for c in ('ebook-convert', '/Applications/calibre.app/Contents/MacOS/ebook-convert') if subprocess.call(['sh', '-c', f'command -v "{c}" >/dev/null']) == 0), None)
if conv:
    for name, extra in (('imgtest-old.mobi', ['--mobi-file-type', 'old']), ('imgtest-both.mobi', ['--mobi-file-type', 'both']), ('imgtest.azw3', [])):
        subprocess.run([conv, ep, os.path.join(out, name)] + extra, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=True)
else:
    print('ebook-convert not found: only imgtest.epub written')
