module gui.theme;

/*
 * Draws the images of the active menu theme, see file.theme and
 * doc/formats/theme.txt. Every function here returns false (or null) when
 * the theme doesn't supply what's asked; the caller then draws the built-in
 * look. Thus, without a theme, no GUI element changes its drawing.
 *
 * Pixel art is scaled by whole numbers with nearest-neighbor sampling
 * (Lix creates bitmaps without linear filtering), never by fractions.
 *
 * Theme images affect menus only. The game and the editor call
 * allowMenuLook(false) while they run, so the in-game panel keeps the
 * built-in drawing; it may still follow the theme's colors.
 */

import std.algorithm;
import std.conv;
import std.math;
import std.string;

import basics.alleg5;
import file.filename;
import file.log;
import file.theme;
import graphic.color;
import gui.context;
import gui.draw3d;

static import gui.root;
static import graphic.internal;
static import hardware.sound;

enum ButtonLook { normal, on, down }

// True if a theme is active and we're in the menus, not in game or editor.
bool menuLook() nothrow @nogc @safe
{
    return activeTheme !is null && _menuLookAllowed;
}

void allowMenuLook(in bool b) nothrow @nogc @safe { _menuLookAllowed = b; }

/*
 * Re-read the chosen theme, then reload everything that depends on it:
 * GUI colors, recolored GUI images, our own images, sounds.
 * Call this after the user has chosen a theme in the options menu.
 */
void applyChosenTheme()
{
    deinitialize();
    activateChosenTheme();
    graphic.color.initialize();
    graphic.internal.deinitialize(); // They reload lazily with new colors.
    hardware.sound.reloadThemeSounds();
    gui.root.requireCompleteRedraw();
}

// Free all VRAM. Call before the display changes. Images reload lazily.
void deinitialize()
{
    foreach (ref img; _img.tupleof) {
        static if (is (typeof(img) == Albit)) {
            if (img) {
                al_destroy_bitmap(img);
                img = null;
            }
        }
    }
    _img = Images.init;
}

// The scale for theme pixel art: How many screen pixels per image pixel.
int pixelScale() nothrow @nogc
{
    return max(1, cast (int) gui.context.stretchFactor.floor);
}

/*
 * Draw the theme's background to the entire screen.
 * Returns false if the theme has no background, then draw the built-in one.
 */
bool drawMenuBackground()
{
    if (! menuLook || ! ensureLoaded || ! _img.background) {
        return false;
    }
    const th = activeTheme;
    immutable int sxl = gui.context.screenXls.to!int;
    immutable int syl = gui.context.screenYls.to!int;
    immutable int ixl = al_get_bitmap_width(_img.background);
    immutable int iyl = al_get_bitmap_height(_img.background);
    immutable int scale = th.backgroundScale > 0
        ? th.backgroundScale : pixelScale;
    final switch (th.backgroundMode) {
    case BackgroundMode.tile:
        drawTiled(_img.background, scale, 0, 0, sxl, syl);
        break;
    case BackgroundMode.center:
    case BackgroundMode.cover:
        int s = th.backgroundScale;
        if (s <= 0) {
            // center: largest whole scale that fits, at least 1.
            // cover: smallest whole scale that covers the screen.
            s = th.backgroundMode == BackgroundMode.center
                ? max(1, min(sxl / ixl, syl / iyl))
                : max(1, max((sxl + ixl - 1) / ixl, (syl + iyl - 1) / iyl));
        }
        immutable border = th.backgroundBorder.isSet
            ? al_map_rgb(th.backgroundBorder.r, th.backgroundBorder.g,
                th.backgroundBorder.b)
            : al_map_rgb(0, 0, 0);
        al_draw_filled_rectangle(0, 0, sxl, syl, border);
        al_draw_scaled_bitmap(_img.background, 0, 0, ixl, iyl,
            (sxl - ixl * s) / 2, (syl - iyl * s) / 2, ixl * s, iyl * s, 0);
        break;
    }
    return true;
}

/*
 * The logo for the main menu, or null. Draw it with logoScale(), which
 * keeps the logo within (maxXls) screen pixels wide.
 */
Albit logo()
{
    return menuLook && ensureLoaded ? _img.logo : null;
}

/*
 * The image to draw around each main-menu button, or null. The button
 * covers signBoard (in image pixels) of the image.
 */
Albit sign()
{
    return menuLook && ensureLoaded ? _img.sign : null;
}

struct SignBoard { int x, y, xl, yl; }
SignBoard signBoard()
{
    const th = activeTheme;
    return th ? SignBoard(th.signBoardX, th.signBoardY,
        th.signBoardXl, th.signBoardYl) : SignBoard();
}

int logoScale(in float maxXls, in float maxYls)
{
    if (! logo) {
        return 1;
    }
    int s = pixelScale + 1; // A bit larger than the other theme art
    while (s > 1 && (al_get_bitmap_width(_img.logo) * s > maxXls
                  || al_get_bitmap_height(_img.logo) * s > maxYls)) {
        --s;
    }
    return s;
}

// Fill a rectangle with the window texture. False if the theme has none.
bool fillWindowBody(in float xs, in float ys, in float xls, in float yls)
{
    if (! menuLook || ! ensureLoaded || ! _img.windowFill) {
        return false;
    }
    drawTiled(_img.windowFill, pixelScale, xs.lround.to!int,
        ys.lround.to!int, (xs + xls).lround.to!int, (ys + yls).lround.to!int);
    return true;
}

/*
 * Undraw a GUI element: Fill with the window texture if the element would
 * otherwise undraw with the plain window color, else fill with (col).
 */
void undrawRect(in float xs, in float ys, in float xls, in float yls,
    in Alcol col)
{
    if (col == color.gui.m && fillWindowBody(xs, ys, xls, yls)) {
        return;
    }
    al_draw_filled_rectangle(xs, ys, xs + xls, ys + yls, col);
}

/*
 * Draw an entire window: body, title bar, frame. Returns false if the theme
 * has no window images, then draw the built-in window instead.
 */
bool drawWindow(in float xs, in float ys, in float xls, in float yls,
    in float titleYls)
{
    if (! menuLook || ! ensureLoaded
        || ! (_img.windowFill || _img.windowFrame || _img.titleBar)
    ) {
        return false;
    }
    if (! fillWindowBody(xs, ys, xls, yls)) {
        draw3DButton(xs, ys, xls, yls, color.gui);
    }
    if (! drawNineSlice(_img.titleBar, xs, ys, xls, titleYls, true)) {
        draw3DButton(xs, ys, xls, titleYls, color.guiOn);
    }
    drawNineSlice(_img.windowFrame, xs, ys, xls, yls, false);
    return true;
}

// Returns false if the theme has no button images, then draw the built-in.
bool drawButton(in float xs, in float ys, in float xls, in float yls,
    in ButtonLook look)
{
    if (! menuLook || ! ensureLoaded || ! _img.button) {
        return false;
    }
    Albit img = look == ButtonLook.down && _img.buttonDown ? _img.buttonDown
        : look == ButtonLook.on && _img.buttonOn ? _img.buttonOn
        : look == ButtonLook.down && _img.buttonOn ? _img.buttonOn
        : _img.button;
    return drawNineSlice(img, xs, ys, xls, yls, true);
}

/*
 * Draw a window title with the theme's bitmap font, horizontally centered
 * in the given rectangle. Returns false if there is no font, if the text
 * has characters that the font lacks, or if the text doesn't fit; then
 * draw the title with the normal font.
 */
bool drawTitleText(in string text, in float xs, in float ys,
    in float xls, in float yls)
{
    if (! menuLook || ! ensureLoaded || ! _img.titleFont || text.length == 0) {
        return false;
    }
    int textXl = 0;
    foreach (dchar c; text) {
        if (c < firstFontChar || c >= firstFontChar + _fontAdvance.length) {
            return false;
        }
        textXl += _fontAdvance[c - firstFontChar];
    }
    // Fill the title bar if possible, but not much larger than other art.
    int s = min(pixelScale + 1, max(1, cast (int) (yls / _fontCellYl)));
    while (s > 1 && (textXl * s > xls - 4 * thicks || _fontCellYl * s > yls)) {
        --s;
    }
    if (textXl * s > xls - 4 * thicks || _fontCellYl > yls) {
        return false;
    }
    float x = (xs + (xls - textXl * s) / 2).floor;
    immutable float y = (ys + (yls - _fontCellYl * s) / 2).floor;
    foreach (dchar c; text) {
        immutable int i = c - firstFontChar;
        if (_fontAdvance[i] > 0 && c != ' ') {
            al_draw_scaled_bitmap(_img.titleFont,
                (i % 16) * _fontCellXl + _fontLeft[i], (i / 16) * _fontCellYl,
                _fontAdvance[i] - 1, _fontCellYl,
                x, y, (_fontAdvance[i] - 1) * s, _fontCellYl * s, 0);
        }
        x += _fontAdvance[i] * s;
    }
    return true;
}

///////////////////////////////////////////////////////////////////////////////
private: //////////////////////////////////////////////////////////////////////
///////////////////////////////////////////////////////////////////////////////

enum dchar firstFontChar = ' ';

bool _menuLookAllowed = true;

struct Images {
    int generation = -1; // Of file.theme, when we loaded these
    Albit background;
    Albit logo;
    Albit sign;
    Albit windowFill;
    Albit windowFrame;
    Albit titleBar;
    Albit button;
    Albit buttonOn;
    Albit buttonDown;
    Albit titleFont;
}

Images _img;

// Font metrics, computed from the font image after loading
int _fontCellXl, _fontCellYl;
int[] _fontLeft; // First opaque column in each cell
int[] _fontAdvance; // Pixels from this glyph's start to the next glyph's

// Returns false if no theme is active. Loads images if necessary.
bool ensureLoaded()
{
    const th = activeTheme;
    if (th is null) {
        return false;
    }
    if (_img.generation == themeGeneration) {
        return true;
    }
    deinitialize();
    _img.generation = themeGeneration;
    _img.background = loadOrLog(th.background, "BACKGROUND");
    _img.logo = loadOrLog(th.logo, "LOGO");
    _img.sign = loadOrLog(th.sign, "SIGN");
    if (_img.sign && (th.signBoardXl < 8 || th.signBoardYl < 8
        || th.signBoardX < 0 || th.signBoardY < 0
        || th.signBoardX + th.signBoardXl > al_get_bitmap_width(_img.sign)
        || th.signBoardY + th.signBoardYl > al_get_bitmap_height(_img.sign))
    ) {
        logf("Theme `%s': #SIGN_BOARD_X/Y/XL/YL don't describe a rectangle"
            ~ " of at least 8x8 within SIGN, ignoring SIGN.", th.name);
        al_destroy_bitmap(_img.sign);
        _img.sign = null;
    }
    _img.windowFill = loadOrLog(th.windowFill, "WINDOW_FILL");
    _img.windowFrame = loadNineSlice(th.windowFrame, "WINDOW_FRAME");
    _img.titleBar = loadNineSlice(th.titleBar, "TITLE_BAR");
    _img.button = loadNineSlice(th.button, "BUTTON");
    _img.buttonOn = loadNineSlice(th.buttonOn, "BUTTON_ON");
    _img.buttonDown = loadNineSlice(th.buttonDown, "BUTTON_DOWN");
    _img.titleFont = loadOrLog(th.titleFont, "TITLE_FONT");
    if (_img.titleFont && ! measureFont()) {
        al_destroy_bitmap(_img.titleFont);
        _img.titleFont = null;
    }
    return true;
}

Albit loadOrLog(Filename fn, in string key)
{
    if (fn is null) {
        return null;
    }
    Albit ret = al_load_bitmap(fn.stringForReading.toStringz);
    if (! ret) {
        logf("Theme `%s': Can't load %s image %s, using the built-in look.",
            activeTheme.name, key, fn.rootless);
    }
    return ret;
}

Albit loadNineSlice(Filename fn, in string key)
{
    Albit ret = loadOrLog(fn, key);
    if (ret && (al_get_bitmap_width(ret) <= 2 * activeTheme.frameBorder
            || al_get_bitmap_height(ret) <= 2 * activeTheme.frameBorder)
    ) {
        logf("Theme `%s': %s image %s is too small for #FRAME_BORDER %d,"
            ~ " using the built-in look.", activeTheme.name, key,
            fn.rootless, activeTheme.frameBorder);
        al_destroy_bitmap(ret);
        return null;
    }
    return ret;
}

// The font image has 16 columns of equal cells, starting with ' '.
bool measureFont()
{
    immutable int xl = al_get_bitmap_width(_img.titleFont);
    immutable int yl = al_get_bitmap_height(_img.titleFont);
    if (xl < 16 || xl % 16 != 0) {
        logf("Theme `%s': TITLE_FONT width %d isn't a multiple of 16,"
            ~ " using the normal font.", activeTheme.name, xl);
        return false;
    }
    _fontCellXl = xl / 16;
    // Square cells unless the image says otherwise: rows = yl / cellYl.
    _fontCellYl = _fontCellXl;
    if (yl < _fontCellYl || yl % _fontCellYl != 0) {
        logf("Theme `%s': TITLE_FONT height %d isn't a multiple of %d,"
            ~ " using the normal font.", activeTheme.name, yl, _fontCellYl);
        return false;
    }
    immutable int cells = 16 * (yl / _fontCellYl);
    _fontLeft = new int[cells];
    _fontAdvance = new int[cells];
    auto lock = LockReadOnly(_img.titleFont);
    foreach (int i; 0 .. cells) {
        int left = _fontCellXl, right = -1;
        foreach (int x; 0 .. _fontCellXl) {
            foreach (int y; 0 .. _fontCellYl) {
                Alcol c = al_get_pixel(_img.titleFont,
                    (i % 16) * _fontCellXl + x, (i / 16) * _fontCellYl + y);
                if (c.a > 0.5f) {
                    left = min(left, x);
                    right = max(right, x);
                }
            }
        }
        // +1 for the glyph's last column, +1 for spacing between glyphs.
        _fontLeft[i] = right < 0 ? 0 : left;
        _fontAdvance[i] = right < 0 ? _fontCellXl / 2 : right - left + 2;
    }
    return true;
}

// Tile (img) at whole (scale), anchored at the screen's top-left corner,
// clipped to the rectangle from (x0, y0) inclusive to (x1, y1) exclusive.
void drawTiled(Albit img, in int scale, in int x0, in int y0,
    in int x1, in int y1)
{
    if (x1 <= x0 || y1 <= y0) {
        return;
    }
    immutable int txl = al_get_bitmap_width(img) * scale;
    immutable int tyl = al_get_bitmap_height(img) * scale;
    int cx, cy, cxl, cyl;
    al_get_clipping_rectangle(&cx, &cy, &cxl, &cyl);
    scope (exit) {
        al_set_clipping_rectangle(cx, cy, cxl, cyl);
    }
    immutable int nx0 = max(x0, cx);
    immutable int ny0 = max(y0, cy);
    immutable int nx1 = min(x1, cx + cxl);
    immutable int ny1 = min(y1, cy + cyl);
    if (nx1 <= nx0 || ny1 <= ny0) {
        return;
    }
    al_set_clipping_rectangle(nx0, ny0, nx1 - nx0, ny1 - ny0);
    al_hold_bitmap_drawing(true);
    for (int y = ny0 / tyl * tyl; y < ny1; y += tyl) {
        for (int x = nx0 / txl * txl; x < nx1; x += txl) {
            al_draw_scaled_bitmap(img, 0, 0, txl / scale, tyl / scale,
                x, y, txl, tyl, 0);
        }
    }
    al_hold_bitmap_drawing(false);
}

/*
 * Nine-slice: The image's corners keep their size (times our pixel scale),
 * the edges stretch along, the center stretches both ways.
 * Returns false if (img) is null or the corners don't fit at scale 1.
 */
bool drawNineSlice(Albit img, in float xs, in float ys,
    in float xls, in float yls, in bool drawCenter)
{
    if (! img) {
        return false;
    }
    immutable int b = activeTheme.frameBorder;
    immutable int x0 = xs.lround.to!int;
    immutable int y0 = ys.lround.to!int;
    immutable int x3 = (xs + xls).lround.to!int;
    immutable int y3 = (ys + yls).lround.to!int;
    int s = pixelScale;
    while (s > 1 && (2 * b * s > x3 - x0 || 2 * b * s > y3 - y0)) {
        --s;
    }
    if (2 * b > x3 - x0 || 2 * b > y3 - y0) {
        return false;
    }
    immutable int ixl = al_get_bitmap_width(img);
    immutable int iyl = al_get_bitmap_height(img);
    immutable int[4] sx = [0, b, ixl - b, ixl]; // source x
    immutable int[4] sy = [0, b, iyl - b, iyl];
    immutable int[4] dx = [x0, x0 + b * s, x3 - b * s, x3]; // destination
    immutable int[4] dy = [y0, y0 + b * s, y3 - b * s, y3];
    al_hold_bitmap_drawing(true);
    foreach (int j; 0 .. 3) {
        foreach (int i; 0 .. 3) {
            if ((i == 1 && j == 1 && ! drawCenter)
                || dx[i + 1] <= dx[i] || dy[j + 1] <= dy[j]
            ) {
                continue;
            }
            al_draw_scaled_bitmap(img,
                sx[i], sy[j], sx[i + 1] - sx[i], sy[j + 1] - sy[j],
                dx[i], dy[j], dx[i + 1] - dx[i], dy[j + 1] - dy[j], 0);
        }
    }
    al_hold_bitmap_drawing(false);
    return true;
}
