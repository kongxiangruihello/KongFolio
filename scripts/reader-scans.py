"""Build deterministic, uncompressed image-only stress documents. No user documents."""
import pathlib
import sys

def make(target, pages, mb, text_layer=False):
    width = 512
    height = (mb * 1024 * 1024 + pages * width - 1) // (pages * width)
    pixels = width * height
    stripe = b'\xf8' * width * 8 + (b'\xf8'*32 + b'\x45'*448 + b'\xf8'*32) * 3
    sample = (stripe * (pixels // len(stripe) + 1))[:pixels]
    offsets = [0]
    with target.open('wb') as f:
        def obj(body, raw=None):
            offsets.append(f.tell())
            f.write(('%d 0 obj\n' % (len(offsets) - 1) + body).encode())
            if raw is not None:
                f.write(b'\nstream\n' + raw + b'\nendstream')
            f.write(b'\nendobj\n')
        f.write(b'%PDF-1.5\n%\xe2\xe3\xcf\xd3\n')
        obj('<< /Type /Catalog /Pages 2 0 R >>')
        kids = ' '.join(f'{3 + 3*i} 0 R' for i in range(pages))
        obj(f'<< /Type /Pages /Count {pages} /Kids [{kids}] >>')
        for i in range(pages):
            page = 3 + 3*i
            font = '/Font << /F1 << /Type /Font /Subtype /Type1 /BaseFont /Helvetica >> >>' if text_layer else ''
            obj(f'<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] /Resources << /XObject << /I {page+1} 0 R >> {font} >> /Contents {page+2} 0 R >>')
            obj(f'<< /Type /XObject /Subtype /Image /Width {width} /Height {height} /ColorSpace /DeviceGray /BitsPerComponent 8 /Length {pixels} >>',
                i.to_bytes(4,'big') + sample[4:])
            content = b'q 595 0 0 842 0 0 cm /I Do Q'
            if text_layer:
                content += b' BT /F1 9 Tf 30 800 Td 12 TL '
                for line in range(58):
                    content += f'(Research collection: page {i+1} line {line+1}. Archive, publication, source and commentary.) Tj T* '.encode()
                content += b'ET'
            obj(f'<< /Length {len(content)} >>',content)
        start = f.tell()
        f.write(f'xref\n0 {len(offsets)}\n0000000000 65535 f \n'.encode())
        for offset in offsets[1:]:
            f.write(f'{offset:010} 00000 n \n'.encode())
        f.write(f'trailer\n<< /Size {len(offsets)} /Root 1 0 R >>\nstartxref\n{start}\n%%EOF\n'.encode())
    print(target.name, target.stat().st_size)

if __name__ == '__main__':
    root = pathlib.Path(sys.argv[1])
    root.mkdir(exist_ok=True, parents=True)
    for size, count in ((100,487),(300,500),(500,1000)):
        make(root / f'scan-{size}.pdf', count, size)
    make(root / 'open-text.pdf', 427, 12, text_layer=True)
    make(root / 'open-image.pdf', 427, 427)
    make(root / 'open-mixed.pdf', 427, 592, text_layer=True)
