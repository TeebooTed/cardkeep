"""Makes photos of business cards for the desktop reader tests
(test/fixtures/desktop_cards). Run: python3 tool/make_desktop_card_photos.py test/fixtures/desktop_cards
Needs Pillow, numpy and qrcode (pip install qrcode), and the DejaVu, Carlito and Crimson Text fonts.

Each card is drawn at 300 dpi (3.5 x 2 in), then "photographed": set at a
slight angle and perspective on a textured desk, softened and saved as a JPEG,
like a phone photo dropped into a folder. Writes <name>.jpg and truth.json.
"""
import json
import math
import random
import sys

import qrcode
from PIL import Image, ImageDraw, ImageFilter, ImageFont

OUT = sys.argv[1]
random.seed(7)

F = '/usr/share/fonts/truetype/'
SANS = F + 'dejavu/DejaVuSans.ttf'
SANS_B = F + 'dejavu/DejaVuSans-Bold.ttf'
CARL = F + 'crosextra/Carlito-Regular.ttf'
CARL_B = F + 'crosextra/Carlito-Bold.ttf'
SERIF = F + 'google-fonts/ofl/crimsontext/CrimsonText-Regular.ttf'
SERIF_B = F + 'dejavu/DejaVuSerif-Bold.ttf'

W, H = 1050, 600


def font(path, size):
    return ImageFont.truetype(path, size)


def card_light():
    im = Image.new('RGB', (W, H), (250, 248, 242))
    d = ImageDraw.Draw(im)
    d.rectangle([0, 0, 22, H], fill=(196, 84, 45))
    d.text((70, 70), 'Dana Reyes', font=font(CARL_B, 74), fill=(30, 30, 30))
    d.text((70, 160), 'Director of Partnerships', font=font(CARL, 40), fill=(90, 90, 90))
    d.text((70, 215), 'Harbor & Pine Logistics', font=font(CARL_B, 44), fill=(196, 84, 45))
    y = 330
    for line in ['(602) 555-0142', 'dana.reyes@harborpine.com', 'www.harborpine.com',
                 '1201 W Washington St, Phoenix, AZ 85007']:
        d.text((70, y), line, font=font(CARL, 36), fill=(40, 40, 40))
        y += 52
    return im, {'first': 'Dana', 'last': 'Reyes', 'company': 'Harbor & Pine Logistics',
                'title': 'Director of Partnerships', 'phone': '+16025550142',
                'email': 'dana.reyes@harborpine.com', 'qr': None}


def card_dark():
    im = Image.new('RGB', (W, H), (28, 38, 66))
    d = ImageDraw.Draw(im)
    d.text((60, 60), 'BRIGHTLINE ANALYTICS', font=font(SANS_B, 40), fill=(201, 168, 92))
    d.text((60, 210), 'Marcus Chen', font=font(SANS_B, 64), fill=(245, 245, 245))
    d.text((60, 295), 'Senior Software Engineer', font=font(SANS, 34), fill=(210, 210, 210))
    d.text((60, 420), 'M  480-555-0199', font=font(SANS, 32), fill=(235, 235, 235))
    d.text((60, 470), 'marcus.chen@brightline.io', font=font(SANS, 32), fill=(235, 235, 235))
    return im, {'first': 'Marcus', 'last': 'Chen', 'company': 'Brightline Analytics',
                'title': 'Senior Software Engineer', 'phone': '+14805550199',
                'email': 'marcus.chen@brightline.io', 'qr': None}


def card_qr():
    im = Image.new('RGB', (W, H), (255, 255, 255))
    d = ImageDraw.Draw(im)
    d.text((60, 70), 'Priya Shah', font=font(SANS_B, 62), fill=(20, 20, 20))
    d.text((60, 150), 'Head of Growth', font=font(SANS, 34), fill=(80, 80, 80))
    d.text((60, 200), 'Saguaro Health Partners', font=font(SANS, 36), fill=(0, 110, 90))
    d.text((60, 380), '602.555.0177', font=font(SANS, 32), fill=(30, 30, 30))
    d.text((60, 430), 'priya@saguarohealth.org', font=font(SANS, 32), fill=(30, 30, 30))
    payload = ('BEGIN:VCARD\nVERSION:3.0\nN:Shah;Priya;;;\nFN:Priya Shah\nORG:Saguaro Health Partners\n'
               'TITLE:Head of Growth\nTEL;TYPE=WORK:+16025550177\nEMAIL:priya@saguarohealth.org\nEND:VCARD')
    q = qrcode.QRCode(border=2, box_size=6, error_correction=qrcode.constants.ERROR_CORRECT_M)
    q.add_data(payload)
    q.make()
    code = q.make_image(fill_color='black', back_color='white').convert('RGB')
    code = code.resize((300, 300), Image.NEAREST)
    im.paste(code, (W - 340, H - 360))
    return im, {'first': 'Priya', 'last': 'Shah', 'company': 'Saguaro Health Partners',
                'title': 'Head of Growth', 'phone': '+16025550177',
                'email': 'priya@saguarohealth.org', 'qr': 'vcard'}


def card_serif():
    im = Image.new('RGB', (W, H), (244, 239, 228))
    d = ImageDraw.Draw(im)

    def center(text, y, f, fill):
        w = d.textlength(text, font=f)
        d.text(((W - w) / 2, y), text, font=f, fill=fill)

    center('Elena Vasquez', 90, font(SERIF_B, 64), (40, 30, 25))
    center('Attorney at Law', 180, font(SERIF, 40), (90, 70, 60))
    d.line([(375, 250), (675, 250)], fill=(150, 120, 90), width=3)
    center('Vasquez & Ortega LLP', 280, font(SERIF, 42), (40, 30, 25))
    center('Tel 520 555 0123', 380, font(SERIF, 36), (40, 30, 25))
    center('elena@vasquezortega.law', 430, font(SERIF, 36), (40, 30, 25))
    center('220 E Congress St, Tucson, AZ 85701', 480, font(SERIF, 32), (70, 60, 50))
    return im, {'first': 'Elena', 'last': 'Vasquez', 'company': 'Vasquez & Ortega LLP',
                'title': 'Attorney at Law', 'phone': '+15205550123',
                'email': 'elena@vasquezortega.law', 'qr': None}


def desk(w, h, tone):
    """A wood-grain-ish desk: streaks of slightly different browns, blurred."""
    im = Image.new('RGB', (w, h), tone)
    d = ImageDraw.Draw(im)
    for _ in range(260):
        y = random.randint(0, h)
        c = tuple(max(0, min(255, v + random.randint(-22, 22))) for v in tone)
        d.line([(0, y), (w, y + random.randint(-40, 40))], fill=c, width=random.randint(3, 16))
    return im.filter(ImageFilter.GaussianBlur(2))


def perspective_coeffs(src, dst):
    """Coefficients for Image.transform(PERSPECTIVE) mapping dst quad -> src quad."""
    import numpy as np
    a = []
    for (x, y), (u, v) in zip(dst, src):
        a.append([x, y, 1, 0, 0, 0, -u * x, -u * y])
        a.append([0, 0, 0, x, y, 1, -v * x, -v * y])
    b = [c for p in src for c in p]
    return np.linalg.solve(np.array(a, dtype=float), np.array(b, dtype=float)).tolist()


def photograph(card, angle, skew, tone, size=(3200, 2400)):
    pw, ph = size
    bg = desk(pw, ph, tone)
    # Card about 62% of the photo width, centred with a little offset.
    cw = pw * 0.62
    ch = cw * H / W
    cx, cy = pw / 2 + random.uniform(-100, 100), ph / 2 + random.uniform(-70, 70)
    t = math.radians(angle)
    corners = []
    for sx, sy in [(-1, -1), (1, -1), (1, 1), (-1, 1)]:
        x, y = sx * cw / 2, sy * ch / 2
        # Perspective: the far (top) edge a little narrower.
        if sy < 0:
            x *= 1 - skew
        corners.append((cx + x * math.cos(t) - y * math.sin(t), cy + x * math.sin(t) + y * math.cos(t)))
    coeffs = perspective_coeffs([(0, 0), (W, 0), (W, H), (0, H)], corners)
    warped = card.transform((pw, ph), Image.PERSPECTIVE, coeffs, Image.BICUBIC)
    mask = Image.new('L', (W, H), 255).transform((pw, ph), Image.PERSPECTIVE, coeffs, Image.BICUBIC)
    # A soft shadow under the card.
    shadow = mask.filter(ImageFilter.GaussianBlur(30)).point(lambda v: v * 0.45)
    bg.paste((0, 0, 0), (20, 28), shadow)
    bg.paste(warped, (0, 0), mask)
    # Gentle lighting falloff and camera softness.
    shade = Image.radial_gradient('L').resize((pw, ph)).point(lambda v: int(v * 0.25))
    bg = Image.composite(Image.new('RGB', (pw, ph), (0, 0, 0)), bg, shade)
    return bg.filter(ImageFilter.GaussianBlur(1.3))


def photograph_many(placed, tone, size=(4032, 3024)):
    """Several cards on one desk, each at its own spot and angle: (card, cx, cy, angle)."""
    pw, ph = size
    bg = desk(pw, ph, tone)
    for card, fx, fy, angle in placed:
        cw = pw * 0.36
        ch = cw * H / W
        cx, cy = pw * fx, ph * fy
        t = math.radians(angle)
        corners = []
        for sx, sy in [(-1, -1), (1, -1), (1, 1), (-1, 1)]:
            x, y = sx * cw / 2, sy * ch / 2
            corners.append((cx + x * math.cos(t) - y * math.sin(t), cy + x * math.sin(t) + y * math.cos(t)))
        coeffs = perspective_coeffs([(0, 0), (W, 0), (W, H), (0, H)], corners)
        warped = card.transform((pw, ph), Image.PERSPECTIVE, coeffs, Image.BICUBIC)
        mask = Image.new('L', (W, H), 255).transform((pw, ph), Image.PERSPECTIVE, coeffs, Image.BICUBIC)
        shadow = mask.filter(ImageFilter.GaussianBlur(30)).point(lambda v: v * 0.45)
        bg.paste((0, 0, 0), (20, 28), shadow)
        bg.paste(warped, (0, 0), mask)
    return bg.filter(ImageFilter.GaussianBlur(1.3))


cards = [
    ('dana_light', card_light, 4.0, 0.05, (120, 84, 52)),
    ('marcus_dark', card_dark, -6.0, 0.04, (168, 140, 104)),
    ('priya_qr', card_qr, 2.5, 0.06, (92, 64, 44)),
    ('elena_serif', card_serif, -3.0, 0.03, (70, 74, 80)),
]
truth = {}
for name, make, angle, skew, tone in cards:
    card, t = make()
    photograph(card, angle, skew, tone).save(f'{OUT}/{name}.jpg', quality=72, optimize=True)
    truth[name] = t
json.dump(truth, open(f'{OUT}/truth.json', 'w'), indent=2)

# Three cards in one photo (a pile on the desk), and what each says.
pile = [(card_light()[0], 0.27, 0.30, 3.0), (card_dark()[0], 0.73, 0.33, -4.0), (card_serif()[0], 0.50, 0.74, 2.0)]
photograph_many(pile, (120, 84, 52)).save(f'{OUT}/pile/three_cards.jpg', quality=72, optimize=True)
json.dump({'three_cards': [truth['dana_light'], truth['marcus_dark'], truth['elena_serif']]},
          open(f'{OUT}/pile/truth.json', 'w'), indent=2)
print('wrote', len(cards), 'photos')
