"""Builds every ToDoz icon and logo image from the two source pictures in assets/branding.

    python tool/make_logo_assets.py

Sources (drawn from the SVG files next to them; redraw them if the logo ever changes, with Inkscape or any SVG tool):
    assets/branding/ToDoz-logo@2x.png    the full logo (check-circle, "To", "Doz"), transparent
    assets/branding/ToDoz-check@2x.png   the check-circle on its own, transparent: used where the letters would be
                                         unreadable (16 to 32 px icons)

Writes: Android launcher icons, windows/runner/resources/app_icon.ico, assets/branding/todoz_mark.png (the MSIX logo),
the website icons (landing/), the web client icons (server/web/public/) and the Google Play store pictures
(assets/branding/play/: the 512 px icon and the 1024 x 500 banner). The website and web client also use
ToDoz-logo.svg and favicon.svg directly: this script copies those too. Needs only Pillow."""
import os
import shutil

from PIL import Image, ImageDraw, ImageFont

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BRAND = os.path.join(ROOT, 'assets', 'branding')


def load(name):
    """A source picture cropped to the visible pixels, so every size is centred the same way."""
    im = Image.open(os.path.join(BRAND, name)).convert('RGBA')
    return im.crop(im.getchannel('A').getbbox())


LOGO = load('ToDoz-logo@2x.png')
CHECK = load('ToDoz-check@2x.png')


def fit(img, width_ratio, size, height_ratio=None):
    """The picture scaled to fill `width_ratio` of a `size` square (and no more than `height_ratio` of its height),
    centred on a transparent canvas."""
    height_ratio = height_ratio or width_ratio
    scale = min(size * width_ratio / img.width, size * height_ratio / img.height)
    w, h = max(1, round(img.width * scale)), max(1, round(img.height * scale))
    canvas = Image.new('RGBA', (size, size), (0, 0, 0, 0))
    canvas.alpha_composite(img.resize((w, h), Image.LANCZOS), ((size - w) // 2, (size - h) // 2))
    return canvas


def tile(img, size, ratio, radius=0.0, colour=(255, 255, 255, 255)):
    """The logo centred on a white square tile (rounded when `radius` is a fraction of the side)."""
    base = Image.new('RGBA', (size, size), (0, 0, 0, 0))
    mask = Image.new('L', (size * 4, size * 4), 0)
    ImageDraw.Draw(mask).rounded_rectangle((0, 0, size * 4 - 1, size * 4 - 1), radius=round(size * 4 * radius), fill=255)
    base.paste(Image.new('RGBA', (size, size), colour), (0, 0), mask.resize((size, size), Image.LANCZOS))
    base.alpha_composite(fit(img, ratio, size))
    return base


def silhouette(img):
    """White where the picture has anything: the themed (monochrome) Android icon."""
    white = Image.new('RGBA', img.size, (255, 255, 255, 255))
    white.putalpha(img.getchannel('A'))
    return white


def save(img, *parts, **kw):
    path = os.path.join(ROOT, *parts)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    img.save(path, **kw)
    print('wrote', os.path.relpath(path, ROOT))


def ico(path_parts, big, small):
    """A Windows/browser icon that shows the full logo from 48 px up and just the check-circle below that."""
    frames = [fit(LOGO, 0.94, s) for s in big] + [fit(CHECK, 0.94, s) for s in small]
    sizes = [(s, s) for s in list(big) + list(small)]
    frames.sort(key=lambda f: -f.width)
    save(frames[0], *path_parts, format='ICO', sizes=sizes, append_images=frames[1:])


def play_assets():
    """The two pictures the Play Console store listing asks for: a 512 px icon (full square, Google rounds the corners)
    and the 1024 x 500 feature graphic (no transparency)."""
    icon = Image.new('RGB', (512, 512), (255, 255, 255))
    icon.paste(fit(LOGO, 0.74, 512), (0, 0), fit(LOGO, 0.74, 512))
    save(icon, 'assets', 'branding', 'play', 'icon-512.png', optimize=True)

    banner = Image.new('RGB', (1024, 500), (246, 249, 255))
    d = ImageDraw.Draw(banner)
    for x in range(1024):   # a soft fade from the left (light) to the right (a touch of blue)
        t = x / 1023
        d.line([(x, 0), (x, 500)], fill=(round(246 - 14 * t), round(249 - 10 * t), 255))
    logo = LOGO.resize((round(LOGO.width * 300 / LOGO.height), 300), Image.LANCZOS)
    banner.paste(logo, (90, 100), logo)
    font = None
    for name in ('segoeuib.ttf', 'arialbd.ttf', 'DejaVuSans-Bold.ttf'):
        for folder in (os.path.join(os.environ.get('WINDIR', 'C:/Windows'), 'Fonts'), '/usr/share/fonts/truetype/dejavu'):
            path = os.path.join(folder, name)
            if os.path.exists(path):
                font = ImageFont.truetype(path, 46)
                break
        if font:
            break
    if font:
        small = ImageFont.truetype(font.path, 30)
        d.text((560, 170), 'Tasks that stay', font=font, fill=(34, 40, 49))
        d.text((560, 228), 'yours.', font=font, fill=(255, 89, 95))
        d.text((560, 310), 'Offline-first. Private sync.', font=small, fill=(85, 96, 112))
    save(banner, 'assets', 'branding', 'play', 'feature-graphic-1024x500.png', optimize=True)


def main():
    # Windows app icon (also used by the MSI installer) and the MSIX logo.
    ico(('windows', 'runner', 'resources', 'app_icon.ico'), (256, 128, 64, 48), (32, 24, 16))
    save(fit(LOGO, 0.94, 1024), 'assets', 'branding', 'todoz_mark.png')

    # Android: adaptive icon (the white background colour is in res/values/colors.xml), themed icon, and the
    # square-ish icon older phones use. The adaptive picture must sit inside the middle 66 of 108 dp.
    res = os.path.join('android', 'app', 'src', 'main', 'res')
    for name, k in {'mdpi': 1, 'hdpi': 1.5, 'xhdpi': 2, 'xxhdpi': 3, 'xxxhdpi': 4}.items():
        folder = 'mipmap-' + name
        fg = fit(LOGO, 0.50, round(108 * k))
        save(fg, res, folder, 'ic_launcher_foreground.png')
        save(silhouette(fg), res, folder, 'ic_launcher_monochrome.png')
        save(tile(LOGO, round(48 * k), 0.74, radius=0.22), res, folder, 'ic_launcher.png')

    # Website and web client: favicon (check-circle only), the home-screen icon and two sizes of tile.
    for folder in (('landing',), ('server', 'web', 'public')):
        img_dir = folder + (('images',) if folder == ('landing',) else ())
        save(tile(LOGO, 512, 0.78, radius=0.2), *img_dir, 'icon.png')
        save(tile(LOGO, 192, 0.78, radius=0.2), *img_dir, 'icon-192.png')
        save(tile(LOGO, 180, 0.80), *img_dir, 'apple-touch-icon.png')   # iPhones round the corners themselves
        ico(folder + ('favicon.ico',), (), (48, 32, 16))
        shutil.copyfile(os.path.join(BRAND, 'ToDoz-check.svg'), os.path.join(ROOT, *folder, 'favicon.svg'))
    shutil.copyfile(os.path.join(BRAND, 'ToDoz-logo.svg'), os.path.join(ROOT, 'landing', 'images', 'ToDoz-logo.svg'))
    shutil.copyfile(os.path.join(BRAND, 'ToDoz-logo.svg'), os.path.join(ROOT, 'server', 'web', 'src', 'assets', 'ToDoz-logo.svg'))
    print('copied the SVG files')
    play_assets()


if __name__ == '__main__':
    main()
